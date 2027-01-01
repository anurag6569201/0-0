import AppKit
import SceneKit

/// Draws the paper, cards and metal that powers are made of.
enum ArenaArtwork {
    static func draw(_ size: CGSize, scale: CGFloat = 1, _ body: (CGRect) -> Void) -> CGImage {
        let context = CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        body(CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    private static func write(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, at point: CGPoint) {
        (text as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    /// Paper, card or plastic: lit like everything else, and seen from both sides.
    static func material(_ picture: CGImage?, color: NSColor = .white, roughness: Double = 0.8, metalness: Double = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = picture.flatMap { Glass.texture(KickArtwork.standardColors($0)) } ?? color
        material.diffuse.mipFilter = .linear
        material.roughness.contents = NSNumber(value: roughness)
        material.metalness.contents = NSNumber(value: metalness)
        material.isDoubleSided = true
        return material
    }

    private static let meetings = [
        ["Weekly Sync", "Sync About the Sync", "Alignment"], ["Quick Call (60 min)", "Planning the Planning", "Retro"], ["All Hands", "Follow-Up", "Could Have Been an Email"],
    ]

    /// One page of a calendar, full from top to bottom.
    static func calendarPage(_ index: Int) -> CGImage {
        draw(CGSize(width: 330, height: 560)) { page in
            NSColor(white: 0.985, alpha: 1).setFill()
            page.fill()
            let head = CGRect(x: 0, y: page.maxY - 92, width: page.width, height: 92)
            NSColor(srgbRed: 0.9, green: 0.23, blue: 0.2, alpha: 1).setFill()
            head.fill()
            write(["MON", "WED", "FRI"][index % 3], 25, .semibold, NSColor.white.withAlphaComponent(0.85), at: CGPoint(x: 20, y: head.minY + 52))
            write(["4", "13", "28"][index % 3], 47, .bold, .white, at: CGPoint(x: 18, y: head.minY + 2))
            for hour in 0..<9 {
                let y = head.minY - 34 - CGFloat(hour) * 50
                NSColor(white: 0.86, alpha: 1).setFill()
                CGRect(x: 54, y: y, width: page.width - 66, height: 1.5).fill()
                write("\(9 + hour)", 15, .medium, NSColor(white: 0.55, alpha: 1), at: CGPoint(x: 20, y: y - 10))
            }
            let colors = [NSColor(srgbRed: 0.2, green: 0.5, blue: 0.95, alpha: 1), NSColor(srgbRed: 0.6, green: 0.35, blue: 0.85, alpha: 1), NSColor(srgbRed: 0.95, green: 0.55, blue: 0.1, alpha: 1)]
            for (n, title) in meetings[index % 3].enumerated() {
                let tall = CGFloat([92, 138, 88][(n + index) % 3]), box = CGRect(x: 58, y: head.minY - 46 - CGFloat(n) * 142 - tall, width: page.width - 74, height: tall)
                colors[(n + index) % 3].withAlphaComponent(0.2).setFill()
                NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
                colors[(n + index) % 3].setFill()
                NSBezierPath(roundedRect: CGRect(x: box.minX, y: box.minY, width: 6, height: box.height), xRadius: 3, yRadius: 3).fill()
                (title as NSString).draw(in: box.insetBy(dx: 15, dy: 7), withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: colors[(n + index) % 3].blended(withFraction: 0.45, of: .black) ?? .black])
            }
        }
    }

    private static let messages = [
        ("Quick question", "Do you have a second?"), ("@here", "Anyone around?"), ("Design", "Just one tiny change"), ("Mum", "Did you eat?"), ("Ping", "Sorry, wrong channel"),
    ]

    static func banner(_ index: Int, icon: CGImage?) -> CGImage {
        draw(CGSize(width: 352, height: 78), scale: 1.5) { card in
            NSColor(white: 0.95, alpha: 1).setFill()
            NSBezierPath(roundedRect: card, xRadius: 20, yRadius: 20).fill()
            if let icon {
                let box = CGRect(x: 13, y: 15, width: 48, height: 48)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: box, xRadius: 11, yRadius: 11).addClip()
                NSImage(cgImage: icon, size: box.size).draw(in: box)
                NSGraphicsContext.restoreGraphicsState()
            }
            let (title, text) = messages[index % messages.count]
            write(title, 17, .bold, NSColor(white: 0.1, alpha: 1), at: CGPoint(x: 74, y: 39))
            write(text, 16, .regular, NSColor(white: 0.25, alpha: 1), at: CGPoint(x: 74, y: 16))
            write("now", 13, .regular, NSColor(white: 0.5, alpha: 1), at: CGPoint(x: 310, y: 42))
        }
    }

    static func envelope() -> CGImage {
        draw(CGSize(width: 220, height: 150)) { box in
            NSColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
            box.fill()
            NSColor(white: 0.72, alpha: 1).setStroke()
            let flap = NSBezierPath()
            flap.move(to: CGPoint(x: 0, y: 150))
            flap.line(to: CGPoint(x: 110, y: 62))
            flap.line(to: CGPoint(x: 220, y: 150))
            flap.lineWidth = 3
            flap.stroke()
            NSColor(white: 0.84, alpha: 1).setStroke()
            let folds = NSBezierPath()
            folds.move(to: .zero)
            folds.line(to: CGPoint(x: 84, y: 82))
            folds.move(to: CGPoint(x: 220, y: 0))
            folds.line(to: CGPoint(x: 136, y: 82))
            folds.lineWidth = 2
            folds.stroke()
            NSColor(srgbRed: 0.85, green: 0.2, blue: 0.2, alpha: 1).setFill()
            NSBezierPath(ovalIn: CGRect(x: 178, y: 112, width: 30, height: 30)).fill()
            write("1", 20, .bold, .white, at: CGPoint(x: 187, y: 114))
        }
    }

    static func note(_ index: Int) -> CGImage {
        draw(CGSize(width: 128, height: 128)) { box in
            [NSColor(srgbRed: 1, green: 0.89, blue: 0.42, alpha: 1), NSColor(srgbRed: 1, green: 0.78, blue: 0.5, alpha: 1), NSColor(srgbRed: 0.76, green: 0.92, blue: 0.6, alpha: 1)][index % 3].setFill()
            box.fill()
            NSColor.black.withAlphaComponent(0.05).setFill()
            CGRect(x: 0, y: 100, width: 128, height: 28).fill()
            (["don’t\nforget!", "call\nback", "buy\nmilk", "TODO"][index % 4] as NSString).draw(in: box.insetBy(dx: 14, dy: 16), withAttributes: [
                .font: NSFont(name: "Noteworthy-Bold", size: 29) ?? NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor(white: 0.2, alpha: 1),
            ])
        }
    }

    static func tab(_ index: Int) -> CGImage {
        draw(CGSize(width: 260, height: 58)) { box in
            NSColor(white: index % 2 == 0 ? 0.93 : 0.86, alpha: 1).setFill()
            box.fill()
            NSColor(hue: CGFloat(index) * 0.17, saturation: 0.6, brightness: 0.85, alpha: 1).setFill()
            NSBezierPath(ovalIn: CGRect(x: 14, y: 18, width: 22, height: 22)).fill()
            write(["17 open tabs", "New Tab", "How to close tabs", "Recipe (1)", "Recipe (2)", "Still loading…"][index % 6], 21, .medium, NSColor(white: 0.25, alpha: 1), at: CGPoint(x: 46, y: 15))
            write("×", 26, .regular, NSColor(white: 0.45, alpha: 1), at: CGPoint(x: 230, y: 12))
        }
    }

    /// The wheel everybody has looked at for too long.
    static func beachBall() -> CGImage {
        draw(CGSize(width: 256, height: 256)) { box in
            let middle = CGPoint(x: 128, y: 128)
            for n in 0..<6 {
                let from = CGFloat(n) * 60
                let wedge = NSBezierPath()
                wedge.move(to: middle)
                // Every blade is bent the same way.
                for step in 0...24 {
                    let r = 126 * CGFloat(step) / 24, angle = (from + 46 * r / 126) * .pi / 180
                    wedge.line(to: CGPoint(x: middle.x + cos(angle) * r, y: middle.y + sin(angle) * r))
                }
                wedge.appendArc(withCenter: middle, radius: 126, startAngle: from + 46, endAngle: from + 106)
                for step in (0...24).reversed() {
                    let r = 126 * CGFloat(step) / 24, angle = (from + 60 + 46 * r / 126) * .pi / 180
                    wedge.line(to: CGPoint(x: middle.x + cos(angle) * r, y: middle.y + sin(angle) * r))
                }
                NSColor(hue: [0.0, 0.1, 0.16, 0.35, 0.58, 0.8][n], saturation: 0.82, brightness: 0.96, alpha: 1).setFill()
                wedge.fill()
            }
        }
    }

    /// Crossed wires with nothing in between.
    static func mesh() -> CGImage {
        draw(CGSize(width: 256, height: 128)) { box in
            NSColor(white: 0.72, alpha: 1).setStroke()
            let wires = NSBezierPath()
            for x in stride(from: CGFloat(-128), through: 256, by: 16) {
                wires.move(to: CGPoint(x: x, y: 0))
                wires.line(to: CGPoint(x: x + 128, y: 128))
                wires.move(to: CGPoint(x: x + 128, y: 0))
                wires.line(to: CGPoint(x: x, y: 128))
            }
            wires.lineWidth = 3
            wires.stroke()
            NSColor(white: 0.8, alpha: 1).setFill()
            CGRect(x: 0, y: 118, width: 256, height: 10).fill()
            CGRect(x: 0, y: 0, width: 256, height: 8).fill()
        }
    }
}
