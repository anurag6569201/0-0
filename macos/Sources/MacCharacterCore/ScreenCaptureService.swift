import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import simd

/// A captured macOS desktop or window frame encoded cleanly for Holo-3.1-4B vision grounding.
public struct CapturedScreenFrame: Sendable, Equatable {
    public let imageData: Data
    public let mimeType: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Global display or window frame in top-left CoreGraphics screen points.
    public let displayBoundsPoints: CGRect
    public let capturedAt: Date

    public init(
        imageData: Data,
        mimeType: String = "image/jpeg",
        pixelWidth: Int,
        pixelHeight: Int,
        displayBoundsPoints: CGRect,
        capturedAt: Date = Date()
    ) {
        self.imageData = imageData
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.displayBoundsPoints = displayBoundsPoints
        self.capturedAt = capturedAt
    }

    /// RFC 2397 `data:` URL ready for OpenAI-compatible `/v1/chat/completions` and `/v1/ground`.
    public var dataURL: String {
        "data:\(mimeType);base64,\(imageData.base64EncodedString())"
    }
}

public enum ScreenCaptureError: Error, LocalizedError, Sendable {
    case permissionDenied
    case displayNotFound
    case windowNotFound(CGWindowID)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "macOS Screen Recording permission is required to capture the desktop."
        case .displayNotFound:
            return "No active macOS display was found for screen capture."
        case .windowNotFound(let wid):
            return "Window ID \(wid) was not found among shareable macOS windows."
        case .encodingFailed:
            return "Failed to encode captured CGImage into JPEG/PNG data."
        }
    }
}

/// Abstraction over live desktop capture so `ConsciousnessCoordinator` can be tested deterministically.
public protocol ScreenCapturing: Sendable {
    func captureDesktop() async throws -> CapturedScreenFrame
}

/// Deterministic provider returning a prebuilt `CapturedScreenFrame` (useful for tests & replays).
public struct StaticScreenCaptureProvider: ScreenCapturing, Sendable {
    public let frame: CapturedScreenFrame

    public init(frame: CapturedScreenFrame) {
        self.frame = frame
    }

    public func captureDesktop() async throws -> CapturedScreenFrame {
        frame
    }
}

/// Modern macOS 15 `ScreenCaptureKit` screenshot service tuned for fast Holo-3.1-4B visual grounding
/// within a 16 GB Apple Silicon RAM budget (downscales Retina captures to a bounded max edge).
public final class ScreenCaptureService: ScreenCapturing, Sendable {
    public struct Config: Sendable, Equatable {
        /// Longest pixel edge sent to Holo-3.1-4B (1280 keeps UI text crisp while keeping VLM prefill fast).
        public var maxDimension: Int
        /// JPEG compression quality in `0.1...1.0` when `usePNG == false`.
        public var jpegQuality: CGFloat
        /// Emit lossless PNG instead of JPEG.
        public var usePNG: Bool
        /// Exclude our own overlay process windows from the desktop screenshot so Mushroom doesn't occlude UI.
        public var excludesCurrentProcess: Bool
        /// Include cursor in screenshots.
        public var showsCursor: Bool

        public init(
            maxDimension: Int = 1280,
            jpegQuality: CGFloat = 0.72,
            usePNG: Bool = false,
            excludesCurrentProcess: Bool = true,
            showsCursor: Bool = false
        ) {
            self.maxDimension = max(64, maxDimension)
            self.jpegQuality = min(1.0, max(0.1, jpegQuality))
            self.usePNG = usePNG
            self.excludesCurrentProcess = excludesCurrentProcess
            self.showsCursor = showsCursor
        }
    }

    public let config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Returns `true` if macOS Screen Recording permission is currently granted without prompting.
    public static func hasScreenCapturePermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Prompts the user for macOS Screen Recording permission if not yet granted.
    @discardableResult
    public static func requestScreenCapturePermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Captures the main (or specified) macOS display via `ScreenCaptureKit`.
    public func captureDesktop() async throws -> CapturedScreenFrame {
        try await captureDisplay(displayID: nil)
    }

    /// Captures a specific display (or the main display if `displayID == nil`).
    public func captureDisplay(displayID: CGDirectDisplayID? = nil) async throws -> CapturedScreenFrame {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let targetID = displayID ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == targetID }) ?? content.displays.first else {
            throw ScreenCaptureError.displayNotFound
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps: [SCRunningApplication] = config.excludesCurrentProcess
            ? content.applications.filter { $0.processID == selfPID }
            : []

        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )
        let bounds = CGDisplayBounds(display.displayID)
        let (targetW, targetH) = Self.scaledDimensions(
            width: Int(display.width),
            height: Int(display.height),
            maxDimension: config.maxDimension
        )

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = targetW
        streamConfig.height = targetH
        streamConfig.showsCursor = config.showsCursor
        streamConfig.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: streamConfig
        )
        return try Self.encodeCGImage(
            cgImage,
            displayBoundsPoints: bounds,
            maxDimension: config.maxDimension,
            jpegQuality: config.jpegQuality,
            usePNG: config.usePNG
        )
    }

    /// Captures a single macOS window by `CGWindowID`.
    public func captureWindow(windowID: CGWindowID) async throws -> CapturedScreenFrame {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw ScreenCaptureError.windowNotFound(windowID)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let (targetW, targetH) = Self.scaledDimensions(
            width: max(1, Int(window.frame.width.rounded())),
            height: max(1, Int(window.frame.height.rounded())),
            maxDimension: config.maxDimension
        )
        let streamConfig = SCStreamConfiguration()
        streamConfig.width = targetW
        streamConfig.height = targetH
        streamConfig.showsCursor = config.showsCursor
        streamConfig.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: streamConfig
        )
        return try Self.encodeCGImage(
            cgImage,
            displayBoundsPoints: window.frame,
            maxDimension: config.maxDimension,
            jpegQuality: config.jpegQuality,
            usePNG: config.usePNG
        )
    }

    // MARK: - Pure Image Scaling, Encoding & Coordinate Normalization

    /// Computes aspect-preserving integer pixel dimensions bounded by `maxDimension`.
    public static func scaledDimensions(width: Int, height: Int, maxDimension: Int) -> (width: Int, height: Int) {
        let safeW = max(1, width)
        let safeH = max(1, height)
        let safeMax = max(1, maxDimension)
        let longest = max(safeW, safeH)
        guard longest > safeMax else { return (safeW, safeH) }
        let ratio = Double(safeMax) / Double(longest)
        let outW = max(1, Int((Double(safeW) * ratio).rounded()))
        let outH = max(1, Int((Double(safeH) * ratio).rounded()))
        return (outW, outH)
    }

    /// Downscales a `CGImage` if either dimension exceeds `maxDimension`.
    public static func resizeCGImage(_ image: CGImage, maxDimension: Int) -> CGImage {
        let (targetW, targetH) = scaledDimensions(
            width: image.width,
            height: image.height,
            maxDimension: maxDimension
        )
        guard targetW != image.width || targetH != image.height else {
            return image
        }
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? image
    }

    /// Resizes (if needed) and encodes any `CGImage` into a `CapturedScreenFrame`.
    public static func encodeCGImage(
        _ image: CGImage,
        displayBoundsPoints: CGRect,
        maxDimension: Int = 1280,
        jpegQuality: CGFloat = 0.72,
        usePNG: Bool = false
    ) throws -> CapturedScreenFrame {
        let resized = resizeCGImage(image, maxDimension: maxDimension)
        let utType: CFString = (usePNG ? UTType.png.identifier : UTType.jpeg.identifier) as CFString
        let mime = usePNG ? "image/png" : "image/jpeg"

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, utType, 1, nil) else {
            throw ScreenCaptureError.encodingFailed
        }
        let properties: CFDictionary? = usePNG
            ? nil
            : ([kCGImageDestinationLossyCompressionQuality: min(1.0, max(0.1, jpegQuality))] as CFDictionary)
        CGImageDestinationAddImage(dest, resized, properties)
        guard CGImageDestinationFinalize(dest) else {
            throw ScreenCaptureError.encodingFailed
        }
        return CapturedScreenFrame(
            imageData: mutableData as Data,
            mimeType: mime,
            pixelWidth: resized.width,
            pixelHeight: resized.height,
            displayBoundsPoints: displayBoundsPoints,
            capturedAt: Date()
        )
    }

    /// Maps a top-left CoreGraphics screen point into Holo-3.1 normalized `[0, 1000]` coordinates.
    public static func normalizePoint(_ point: CGPoint, in bounds: CGRect) -> SIMD2<Float> {
        guard bounds.width > 0, bounds.height > 0 else { return SIMD2<Float>(500, 500) }
        let nx = Float((point.x - bounds.minX) / bounds.width) * 1000.0
        let ny = Float((point.y - bounds.minY) / bounds.height) * 1000.0
        return SIMD2<Float>(
            min(1000, max(0, nx)),
            min(1000, max(0, ny))
        )
    }

    /// Maps a Holo-3.1 normalized `[0, 1000]` coordinate back into top-left CoreGraphics screen points.
    public static func denormalizeHoloPoint(_ normXY: SIMD2<Float>, in bounds: CGRect) -> CGPoint {
        let cx = CGFloat(min(1000, max(0, normXY.x)) / 1000.0)
        let cy = CGFloat(min(1000, max(0, normXY.y)) / 1000.0)
        return CGPoint(
            x: bounds.minX + cx * bounds.width,
            y: bounds.minY + cy * bounds.height
        )
    }
}
