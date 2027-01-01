import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// Native, in-process access to macOS Spaces and window metadata.
///
/// The small SkyLight bridge below is derived from the implementation strategy used by
/// Hammerspoon's `hs.spaces` module at commit
/// `23e387e2805a9890066366e0ac96c71b27f0cfd5`. Hammerspoon is MIT licensed; its
/// license notice is bundled with Mac Pet under `ThirdPartyNotices`.
///
/// Uses thread-safe CoreGraphics (`CGGetActiveDisplayList` + `CGDisplayCreateUUIDFromDisplayID`)
/// and CoreFoundation preferences instead of AppKit `NSScreen`, making topology queries and
/// `moveWindow` safe to invoke off the main thread / MainActor.
///
/// SkyLight is a private macOS framework. Calls therefore report failure so callers can
/// fall back gracefully if Apple changes these symbols.
final class NativeSpacesController: @unchecked Sendable {
    nonisolated static let shared = NativeSpacesController()

    private nonisolated let symbols = SkyLightSymbols.load()

    private nonisolated init() {}

    nonisolated var isAvailable: Bool {
        symbols != nil
    }

    func getAllSpaces() -> [MacPetSpace]? {
        guard let rawSnap = rawSpacesSnapshot(includeWindowIDs: true) else { return nil }
        return rawSnap.spaceRecords.map { rec in
            MacPetSpace(
                id: rec.id,
                uuid: rec.uuid,
                index: rec.index,
                label: "",
                type: rec.isNativeFullscreen ? "fullscreen" : "user",
                display: rec.display,
                windows: rec.windows,
                hasFocus: rec.hasFocus,
                isVisible: rec.isVisible,
                isNativeFullscreen: rec.isNativeFullscreen
            )
        }
    }

    nonisolated func getDesktopCount() -> Int? {
        guard let snap = rawSpacesSnapshot(includeWindowIDs: false), !snap.spaceRecords.isEmpty else { return nil }
        return snap.spaceRecords.count
    }

    /// Display indices are 1-based and values are local, 0-based Space indices.
    /// Returns display IDs mapped to their currently visible local Space indexes.
    nonisolated func getVisibleSpacesMap() -> [Int: Int]? {
        rawSpacesSnapshot(includeWindowIDs: false)?.visibleSpacesByDisplay
    }

    /// Lightweight, in-process topology snapshot (does not enumerate per-Space window lists).
    nonisolated func getSpaceTopologySnapshot() -> (
        hardwareIDs: [CGDirectDisplayID],
        visibleSpacesByDisplay: [Int: Int],
        spaceIDsByDisplay: [Int: [Int]],
        focusedDisplayID: Int
    )? {
        guard let snap = rawSpacesSnapshot(includeWindowIDs: false) else { return nil }
        return (
            hardwareIDs: snap.hardwareIDs,
            visibleSpacesByDisplay: snap.visibleSpacesByDisplay,
            spaceIDsByDisplay: snap.spaceIDsByDisplay,
            focusedDisplayID: snap.focusedDisplayID
        )
    }

    /// Pin an overlay by identity. A Space can change index during a Mission Control animation.
    nonisolated func pinOverlay(_ windowID: Int, to spaceID: Int) -> Bool {
        guard windowID > 0, spaceID > 0, let symbols,
              symbols.moveWindow(windowID, toSpace: spaceID) else { return false }
        return symbols.spaceIDs(forWindow: windowID) == [spaceID]
    }

    /// Returns the global 1-based Space index and 1-based display index.
    nonisolated func getFocusedSpaceInfo() -> (spaceIndex: Int, displayID: Int)? {
        guard let snapshot = rawSpacesSnapshot(includeWindowIDs: false) else { return nil }
        return (snapshot.focusedSpaceIndex, snapshot.focusedDisplayID)
    }

    /// Moves one window to a user Space in-process. The caller passes the same local,
    /// zero-based Space index used by `getVisibleSpacesMap()`.
    nonisolated func moveWindow(_ windowID: Int, toLocalSpaceIndex spaceIndex: Int, displayID: Int) -> Bool {
        guard windowID > 0,
              spaceIndex >= 0,
              displayID > 0,
              let symbols,
              let snapshot = rawSpacesSnapshot(includeWindowIDs: false),
              let displaySpaces = snapshot.spaceIDsByDisplay[displayID],
              displaySpaces.indices.contains(spaceIndex) else {
            return false
        }
        return symbols.moveWindow(windowID, toSpace: displaySpaces[spaceIndex])
    }

    func getAllWindows() -> [MacPetWindow]? {
        guard let symbols, let snapshot = rawSpacesSnapshot(includeWindowIDs: false) else { return nil }
        guard let rawWindows = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        return rawWindows.compactMap {
            makeWindow(from: $0, symbols: symbols, snapshot: snapshot)
        }
    }

    func getWindow(id: Int) -> MacPetWindow? {
        guard id > 0,
              let symbols,
              let snapshot = rawSpacesSnapshot(includeWindowIDs: false) else {
            return nil
        }
        guard let rawWindows = CGWindowListCopyWindowInfo(
            [.optionIncludingWindow, .excludeDesktopElements],
            CGWindowID(id)
        ) as? [[String: Any]] else {
            return nil
        }

        guard let rawWindow = rawWindows.first(where: {
            integer($0[kCGWindowNumber as String]) == id
        }) else {
            return nil
        }
        return makeWindow(from: rawWindow, symbols: symbols, snapshot: snapshot)
    }

    // MARK: - Spaces snapshot (100% Thread-Safe CoreGraphics + SkyLight)

    private nonisolated func rawSpacesSnapshot(includeWindowIDs: Bool) -> RawSpacesSnapshot? {
        guard let symbols, let managedDisplays = symbols.managedDisplaySpaces() else {
            return nil
        }

        let displayIDs = activeDisplayIDs()
        let orderedDisplays = orderManagedDisplays(managedDisplays, displayIDs: displayIDs)
        guard !orderedDisplays.isEmpty else { return nil }

        let focusedSpaceID = symbols.focusedSpaceID()
        var spaceRecords: [RawSpaceRecord] = []
        var visibleSpacesByDisplay: [Int: Int] = [:]
        var locationsBySpaceID: [Int: SpaceLocation] = [:]
        var spaceIDsByDisplay: [Int: [Int]] = [:]

        for (displayOffset, managedDisplay) in orderedDisplays.enumerated() {
            let displayIndex = displayOffset + 1
            let currentSpace = dictionary(managedDisplay["Current Space"])
            let currentSpaceID = integer(currentSpace?["ManagedSpaceID"])
            let rawSpaces = dictionaryArray(managedDisplay["Spaces"])

            for (localOffset, rawSpace) in rawSpaces.enumerated() {
                guard let spaceID = integer(rawSpace["ManagedSpaceID"]) else { continue }
                spaceIDsByDisplay[displayIndex, default: []].append(spaceID)

                let globalIndex = spaceRecords.count + 1
                let rawType = integer(rawSpace["type"]) ?? 0
                let nativeFullscreen = rawType == 4
                let windowIDs = includeWindowIDs ? (symbols.windowIDs(forSpace: spaceID) ?? []) : []
                let isVisible = currentSpaceID == spaceID

                if isVisible {
                    visibleSpacesByDisplay[displayIndex] = localOffset
                }

                locationsBySpaceID[spaceID] = SpaceLocation(
                    globalIndex: globalIndex,
                    displayIndex: displayIndex
                )

                spaceRecords.append(
                    RawSpaceRecord(
                        id: spaceID,
                        uuid: (rawSpace["uuid"] as? String) ?? String(spaceID),
                        index: globalIndex,
                        display: displayIndex,
                        windows: windowIDs,
                        hasFocus: focusedSpaceID == spaceID,
                        isVisible: isVisible,
                        isNativeFullscreen: nativeFullscreen
                    )
                )
            }
        }

        guard !spaceRecords.isEmpty else { return nil }

        if !screensHaveSeparateSpaces(managedDisplays: managedDisplays, activeDisplayCount: displayIDs.count) {
            let sharedVisibleSpace = visibleSpacesByDisplay.values.first ?? 0
            let sharedSpaceIDs = spaceIDsByDisplay.values.first ?? []
            // Without separate Spaces, every physical display shows the same logical
            // Space even though SkyLight reports a single managed display named "Main".
            for displayIndex in 1...max(displayIDs.count, 1) {
                visibleSpacesByDisplay[displayIndex] = sharedVisibleSpace
                if !sharedSpaceIDs.isEmpty {
                    spaceIDsByDisplay[displayIndex] = sharedSpaceIDs
                }
            }
        }

        let focused = spaceRecords.first(where: { $0.hasFocus })
            ?? spaceRecords.first(where: { $0.isVisible })
            ?? spaceRecords[0]

        return RawSpacesSnapshot(
            hardwareIDs: displayIDs,
            spaceRecords: spaceRecords,
            visibleSpacesByDisplay: visibleSpacesByDisplay,
            focusedSpaceIndex: focused.index,
            focusedDisplayID: focused.display,
            locationsBySpaceID: locationsBySpaceID,
            spaceIDsByDisplay: spaceIDsByDisplay
        )
    }

    /// Thread-safe replacement for `NSScreen.screensHaveSeparateSpaces` using CoreFoundation preferences
    /// (`com.apple.spaces` -> `spans-displays`) with SkyLight `"Main"` fallback.
    private nonisolated func screensHaveSeparateSpaces(
        managedDisplays: [[String: Any]],
        activeDisplayCount: Int
    ) -> Bool {
        if let raw = CFPreferencesCopyAppValue("spans-displays" as CFString, "com.apple.spaces" as CFString) {
            if let spans = raw as? Bool {
                return !spans
            }
            if let num = raw as? NSNumber {
                return !num.boolValue
            }
        }
        if activeDisplayCount > 1,
           managedDisplays.count == 1,
           let ident = managedDisplays[0]["Display Identifier"] as? String,
           ident.caseInsensitiveCompare("Main") == .orderedSame {
            return false
        }
        return true
    }

    /// Thread-safe replacement for `NSScreen.screens` using CoreGraphics `CGGetActiveDisplayList`,
    /// preserving primary display (`CGMainDisplayID()`) first to match AppKit's ordering.
    private nonisolated func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        var active = Array(ids.prefix(Int(count)))
        let mainID = CGMainDisplayID()
        if let mainIdx = active.firstIndex(of: mainID), mainIdx != 0 {
            active.remove(at: mainIdx)
            active.insert(mainID, at: 0)
        }
        return active
    }

    /// Reproduces Hammerspoon's display ordering by matching each active CoreGraphics display UUID
    /// against SkyLight's managed-display entries without touching AppKit `NSScreen`.
    private nonisolated func orderManagedDisplays(
        _ displays: [[String: Any]],
        displayIDs: [CGDirectDisplayID]
    ) -> [[String: Any]] {
        var remaining = displays
        var ordered: [[String: Any]] = []

        for displayID in displayIDs {
            guard let uuid = displayUUID(for: displayID),
                  let index = remaining.firstIndex(where: {
                      ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(uuid) == .orderedSame
                  }) else {
                continue
            }
            ordered.append(remaining.remove(at: index))
        }

        // When "Displays have separate Spaces" is disabled, SkyLight commonly uses
        // the identifier "Main" instead of a display UUID. It also protects us from
        // future identifier-format changes.
        ordered.append(contentsOf: remaining)
        return ordered
    }

    private nonisolated func displayUUID(for displayID: CGDirectDisplayID) -> String? {
        guard let unmanagedUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else {
            return nil
        }
        let uuid = unmanagedUUID.takeRetainedValue()
        return CFUUIDCreateString(kCFAllocatorDefault, uuid) as String
    }

    // MARK: - Window conversion

    private func makeWindow(
        from raw: [String: Any],
        symbols: SkyLightSymbols,
        snapshot: RawSpacesSnapshot
    ) -> MacPetWindow? {
        guard let windowID = integer(raw[kCGWindowNumber as String]), windowID > 0,
              let pid = integer(raw[kCGWindowOwnerPID as String]), pid > 0,
              let ownerName = raw[kCGWindowOwnerName as String] as? String,
              !ownerName.isEmpty,
              (integer(raw[kCGWindowLayer as String]) ?? 0) == 0,
              let bounds = raw[kCGWindowBounds as String] as? [String: Any],
              let x = number(bounds["X"]),
              let y = number(bounds["Y"]),
              let width = number(bounds["Width"]),
              let height = number(bounds["Height"]),
              width > 1,
              height > 1 else {
            return nil
        }

        let spaceIDs = symbols.spaceIDs(forWindow: windowID) ?? []
        let location = spaceIDs.lazy.compactMap { snapshot.locationsBySpaceID[$0] }.first
        let fallback = SpaceLocation(
            globalIndex: snapshot.focusedSpaceIndex,
            displayIndex: snapshot.focusedDisplayID
        )
        let resolvedLocation = location ?? fallback
        let isOnScreen = boolean(raw[kCGWindowIsOnscreen as String]) ?? false

        return MacPetWindow(
            id: windowID,
            pid: pid,
            app: ownerName,
            title: (raw[kCGWindowName as String] as? String) ?? "",
            frame: MacPetFrame(x: x, y: y, w: width, h: height),
            display: resolvedLocation.displayIndex,
            space: resolvedLocation.globalIndex,
            isVisible: isOnScreen,
            isMinimized: false,
            isHidden: !isOnScreen
        )
    }
}

// MARK: - Snapshot models

private nonisolated struct RawSpaceRecord: Sendable {
    let id: Int
    let uuid: String
    let index: Int
    let display: Int
    let windows: [Int]
    let hasFocus: Bool
    let isVisible: Bool
    let isNativeFullscreen: Bool
}

private nonisolated struct RawSpacesSnapshot: Sendable {
    let hardwareIDs: [CGDirectDisplayID]
    let spaceRecords: [RawSpaceRecord]
    let visibleSpacesByDisplay: [Int: Int]
    let focusedSpaceIndex: Int
    let focusedDisplayID: Int
    let locationsBySpaceID: [Int: SpaceLocation]
    let spaceIDsByDisplay: [Int: [Int]]
}

private nonisolated struct SpaceLocation: Sendable {
    let globalIndex: Int
    let displayIndex: Int
}

// MARK: - Minimal SkyLight bridge

/// Only the symbols needed for Mac Pet's current Spaces/window behavior.
/// Symbols are resolved dynamically so a missing private API disables this backend instead
/// of preventing the application from launching.
private nonisolated final class SkyLightSymbols: @unchecked Sendable {
    private let moveLock = NSLock()
    private typealias MainConnectionFunction = @convention(c) () -> Int32
    private typealias CopyManagedDisplaysFunction = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias GetActiveSpaceFunction = @convention(c) (Int32) -> UInt64
    private typealias SpaceTypeFunction = @convention(c) (Int32, UInt64) -> Int32
    private typealias CopyWindowsFunction = @convention(c) (
        Int32,
        UInt32,
        CFArray,
        UInt32,
        UnsafeMutablePointer<UInt64>,
        UnsafeMutablePointer<UInt64>
    ) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFunction = @convention(c) (
        Int32,
        Int32,
        CFArray
    ) -> Unmanaged<CFArray>?
    private typealias MoveWindowsToManagedSpaceFunction = @convention(c) (
        Int32,
        CFArray,
        UInt64
    ) -> Void
    private typealias SpaceSetCompatIDFunction = @convention(c) (
        Int32,
        UInt64,
        Int32
    ) -> CGError
    private typealias SetWindowListWorkspaceFunction = @convention(c) (
        Int32,
        UnsafeMutablePointer<UInt32>,
        Int32,
        Int32
    ) -> CGError

    private let handle: UnsafeMutableRawPointer
    private let connection: Int32
    private let copyManagedDisplays: CopyManagedDisplaysFunction
    private let getActiveSpace: GetActiveSpaceFunction
    private let getSpaceType: SpaceTypeFunction
    private let copyWindows: CopyWindowsFunction
    private let copySpacesForWindows: CopySpacesForWindowsFunction
    private let moveWindowsToManagedSpace: MoveWindowsToManagedSpaceFunction?
    private let spaceSetCompatID: SpaceSetCompatIDFunction?
    private let setWindowListWorkspace: SetWindowListWorkspaceFunction?

    private init?() {
        let frameworkPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let handle = dlopen(frameworkPath, RTLD_LAZY | RTLD_LOCAL) else {
            return nil
        }

        guard let mainConnection: MainConnectionFunction = Self.symbol(
                  named: "SLSMainConnectionID",
                  in: handle
              ),
              let copyManagedDisplays: CopyManagedDisplaysFunction = Self.symbol(
                  named: "SLSCopyManagedDisplaySpaces",
                  in: handle
              ),
              let getActiveSpace: GetActiveSpaceFunction = Self.symbol(
                  named: "SLSGetActiveSpace",
                  in: handle
              ),
              let getSpaceType: SpaceTypeFunction = Self.symbol(
                  named: "SLSSpaceGetType",
                  in: handle
              ),
              let copyWindows: CopyWindowsFunction = Self.symbol(
                  named: "SLSCopyWindowsWithOptionsAndTags",
                  in: handle
              ),
              let copySpacesForWindows: CopySpacesForWindowsFunction = Self.symbol(
                  named: "SLSCopySpacesForWindows",
                  in: handle
              ) else {
            dlclose(handle)
            return nil
        }

        self.handle = handle
        self.connection = mainConnection()
        self.copyManagedDisplays = copyManagedDisplays
        self.getActiveSpace = getActiveSpace
        self.getSpaceType = getSpaceType
        self.copyWindows = copyWindows
        self.copySpacesForWindows = copySpacesForWindows
        self.moveWindowsToManagedSpace = Self.symbol(
            named: "SLSMoveWindowsToManagedSpace",
            in: handle
        )
        self.spaceSetCompatID = Self.symbol(named: "SLSSpaceSetCompatID", in: handle)
        self.setWindowListWorkspace = Self.symbol(
            named: "SLSSetWindowListWorkspace",
            in: handle
        )
    }

    static func load() -> SkyLightSymbols? {
        SkyLightSymbols()
    }

    func managedDisplaySpaces() -> [[String: Any]]? {
        guard let result = copyManagedDisplays(connection)?.takeRetainedValue() else {
            return nil
        }
        return result as? [[String: Any]]
    }

    func focusedSpaceID() -> Int {
        Int(getActiveSpace(connection))
    }

    func windowIDs(forSpace spaceID: Int) -> [Int]? {
        let type = getSpaceType(connection, UInt64(spaceID))
        guard type == 0 || type == 4 else { return [] }

        let spaces = [NSNumber(value: spaceID)] as CFArray
        var setTags: UInt64 = 0
        var clearTags: UInt64 = 0
        guard let result = copyWindows(
            connection,
            0,
            spaces,
            0x7,
            &setTags,
            &clearTags
        )?.takeRetainedValue() else {
            return nil
        }
        return (result as? [NSNumber])?.map(\.intValue)
    }

    func spaceIDs(forWindow windowID: Int) -> [Int]? {
        let windows = [NSNumber(value: windowID)] as CFArray
        guard let result = copySpacesForWindows(
            connection,
            0x7,
            windows
        )?.takeRetainedValue() else {
            return nil
        }
        return (result as? [NSNumber])?.map(\.intValue)
    }

    func moveWindow(_ windowID: Int, toSpace spaceID: Int) -> Bool {
        moveLock.lock()
        defer { moveLock.unlock() }

        let spaceType = getSpaceType(connection, UInt64(spaceID))
        guard windowID > 0,
              spaceID > 0,
              spaceType == 0 || spaceType == 4 else {
            return false
        }

        if spaceIDs(forWindow: windowID)?.contains(spaceID) == true {
            return true
        }

        // Hammerspoon/yabai use the compatibility-workspace path on macOS 14.5+.
        // Keep the older move symbol as a fallback for earlier systems or fullscreen spaces.
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let usesCompatibilityWorkspace = version.majorVersion > 14
            || (version.majorVersion == 14 && version.minorVersion >= 5)

        if usesCompatibilityWorkspace,
           let spaceSetCompatID,
           let setWindowListWorkspace,
           spaceSetCompatID(connection, UInt64(spaceID), 0x79616265) == .success {
            let workspaceID: Int32 = 0x79616265
            defer {
                _ = spaceSetCompatID(connection, UInt64(spaceID), 0)
            }
            var mutableWindowID = UInt32(windowID)
            if setWindowListWorkspace(
                connection,
                &mutableWindowID,
                1,
                workspaceID
            ) == .success {
                return true
            }
        }

        guard let moveWindowsToManagedSpace else { return false }
        let windows = [NSNumber(value: windowID)] as CFArray
        moveWindowsToManagedSpace(connection, windows, UInt64(spaceID))
        return true
    }

    private static func symbol<T>(named name: String, in handle: UnsafeMutableRawPointer) -> T? {
        guard let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    deinit {
        dlclose(handle)
    }
}

// MARK: - Foundation bridging helpers

private nonisolated func integer(_ value: Any?) -> Int? {
    if let value = value as? Int { return value }
    if let value = value as? NSNumber { return value.intValue }
    return nil
}

private nonisolated func number(_ value: Any?) -> CGFloat? {
    if let value = value as? CGFloat { return value }
    if let value = value as? NSNumber { return CGFloat(value.doubleValue) }
    return nil
}

private nonisolated func boolean(_ value: Any?) -> Bool? {
    if let value = value as? Bool { return value }
    if let value = value as? NSNumber { return value.boolValue }
    return nil
}

private nonisolated func dictionary(_ value: Any?) -> [String: Any]? {
    value as? [String: Any]
}

private nonisolated func dictionaryArray(_ value: Any?) -> [[String: Any]] {
    value as? [[String: Any]] ?? []
}
