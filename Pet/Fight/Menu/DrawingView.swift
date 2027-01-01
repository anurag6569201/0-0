import SwiftUI
import simd

/// Somebody draws a weapon straight on to the stage, next to their fighter and at the size it will have. One line, ten
/// seconds, and no more ink than the other side gets.
struct DrawingView: View {
    let game: FightGame
    let who: Int
    @State private var drawing = Drawing()
    @State private var left = Double(Drawing.seconds)
    @State private var hasBegun = false

    var body: some View {
        GeometryReader { space in
            let size = space.size, scale = CGFloat(FightGame.scale(for: size))
            ZStack(alignment: .top) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { draw($0.location, isFirst: $0.translation == .zero, size, scale) })
                line(size, scale).allowsHitTesting(false)
                header.padding(.top, 74)
            }
        }
        .task(id: hasBegun) {
            guard hasBegun else { return }
            let end = Date().addingTimeInterval(left)
            while left > 0, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                left = max(end.timeIntervalSinceNow, 0)
            }
            if !Task.isCancelled { done() }
        }
        .onContinuousHover { if case .active = $0 { NSCursor.crosshair.set() } }
    }

    /// From a place on screen to one on the stage.
    private func draw(_ point: CGPoint, isFirst: Bool, _ size: CGSize, _ scale: CGFloat) {
        if isFirst {
            // A new line takes the place of the old one, as long as there is time.
            drawing = Drawing(isOnStage: true)
            hasBegun = true
        }
        let place = simd_float2(Float((point.x - size.width / 2) / scale), Float((size.height - point.y - FightScene.floor) / scale))
        drawing.add(simd_float2(place.x, max(place.y, Drawing.radius)))
    }

    private func line(_ size: CGSize, _ scale: CGFloat) -> some View {
        Canvas { context, _ in
            guard drawing.points.count > 0 else { return }
            func at(_ p: simd_float2) -> CGPoint { CGPoint(x: size.width / 2 + CGFloat(p.x) * scale, y: size.height - FightScene.floor - CGFloat(p.y) * scale) }
            var path = Path()
            path.move(to: at(drawing.points[0]))
            for point in drawing.points.dropFirst() { path.addLine(to: at(point)) }
            let width = CGFloat(Drawing.radius) * 2 * scale, ink = who == 0 ? Color(red: 0.2, green: 0.32, blue: 0.6) : Color(red: 0.68, green: 0.16, blue: 0.13)
            context.addFilter(.shadow(color: .black.opacity(0.45), radius: 6, y: 4))
            context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(.white.opacity(0.28)), style: StrokeStyle(lineWidth: width * 0.22, lineCap: .round, lineJoin: .round))
            // Where the hand will be.
            let hand = at(drawing.points[0])
            context.stroke(Path(ellipseIn: CGRect(x: hand.x - width, y: hand.y - width, width: width * 2, height: width * 2)), with: .color(FightLook.gold), lineWidth: 2)
        }
    }

    private var header: some View {
        VStack(spacing: 11) {
            HStack(spacing: 14) {
                Text("\(Int(left.rounded(.up)))").font(FightLook.title(40).monospacedDigit()).foregroundStyle(left < 3.5 ? FightLook.sides[0] : .white).frame(width: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.setup.mode.hasTwoPeople ? "Player \(who + 1), draw a weapon" : "Draw a weapon").font(.system(size: 17, weight: .bold))
                    Text("One line. Your fighter holds it where it starts.").font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.72))
                }
            }
            GeometryReader { space in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14))
                    Capsule().fill(FightLook.sides[who]).frame(width: space.size.width * CGFloat(drawing.inkLeft / Drawing.ink))
                }
            }
            .frame(height: 6)
            HStack {
                Text(hint).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button("No Weapon") { drawing = Drawing(); done() }.buttonStyle(FightButton())
                Button("Done") { done() }.buttonStyle(FightButton()).keyboardShortcut(.defaultAction).disabled(!drawing.isUsable)
            }
        }
        .frame(width: 430).padding(17).fightPanel()
    }

    /// What it is going to be like to use, from nothing but its shape.
    private var hint: String {
        guard drawing.isUsable else { return hasBegun ? "A bit longer" : "Start anywhere near your fighter" }
        let shape = Drawing.shape(of: drawing.samples).shape
        if shape.cover > 1500 { return "Covers a lot" }
        let swing = shape.mass * (shape.balance * shape.balance + shape.inertia.z) / 1800
        let reach = shape.reach > 100 ? "Long reach" : shape.reach > 55 ? "Fair reach" : "Short"
        return reach + (swing > 2.2 ? ", slow and heavy" : swing > 0.6 ? ", some weight" : ", quick")
    }

    private func done() {
        NSCursor.arrow.set()
        game.finishDrawing(drawing, by: who)
    }
}
