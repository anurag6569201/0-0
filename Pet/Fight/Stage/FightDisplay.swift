import Observation
import SwiftUI

/// What the display above the fight shows. The fight writes it about thirty times a second.
@Observable
final class FightDisplay {
    struct Side: Equatable {
        var name = ""
        var style = ""
        var health: Double = 1
        /// What was there before the last blows. It follows a little later, so that one can see what they took.
        var trail: Double = 1
        var energy: Double = 0
        var wins = 0
        var combo = 0
        var comboDamage = 0
        var note: String?
        /// What is the matter right now, in a word or two each.
        var conditions: [String] = []
        var apps: [App] = []
        var power = MacPower.undo
        var isHolding = false
        var canForceQuit = false
    }

    struct App: Equatable {
        var slot: AppSlot
        /// 1 is ready.
        var ready: Double = 1
    }

    var sides = [Side(), Side()]
    var winsNeeded = 2
    var seconds: Int?
    var call: String?
    var callID = 0
    var isTraining = false
    /// Goes up with every flash of a camera.
    var flashes = 0
    /// Somebody's program has been ended, and whose.
    var quit: String?

    @ObservationIgnored private var trailWait = [0.0, 0.0]
    @ObservationIgnored private var noteLeft = [0.0, 0.0]

    /// `elapsed` is the time since the last call.
    func update(health: [Double], energy: [Double], wins: [Int], combo: [Int], comboDamage: [Int], seconds: Int?, elapsed: Double) {
        for i in 0..<2 {
            var side = sides[i]
            if health[i] < side.health - 0.001 { trailWait[i] = 0.45 }
            if health[i] > side.trail { side.trail = health[i] }
            trailWait[i] -= elapsed
            if trailWait[i] <= 0 { side.trail = max(health[i], side.trail - elapsed * 0.55) }
            side.health = health[i]
            side.energy = energy[i]
            side.wins = wins[i]
            // The number stays for a moment after the last blow.
            if combo[i] > 0 { side.combo = combo[i]; side.comboDamage = comboDamage[i]; noteLeft[i] = max(noteLeft[i], 0.9) }
            noteLeft[i] -= elapsed
            if noteLeft[i] <= 0 { side.combo = 0; side.note = nil }
            if side != sides[i] { sides[i] = side }
        }
        if self.seconds != seconds { self.seconds = seconds }
    }

    func showForceQuit(of name: String) {
        withAnimation(.easeOut(duration: 0.14)) { quit = name }
        Task {
            try? await Task.sleep(for: .seconds(2.1))
            withAnimation(.easeIn(duration: 0.25)) { quit = nil }
        }
    }

    /// A word about the last blow, next to whoever landed it.
    func note(_ text: String, for side: Int) {
        sides[side].note = text
        noteLeft[side] = 1.3
    }

    func say(_ text: String, for time: Double) {
        callID += 1
        let id = callID
        withAnimation(.easeOut(duration: 0.16)) { call = text }
        Task {
            try? await Task.sleep(for: .seconds(time))
            guard callID == id else { return }
            withAnimation(.easeIn(duration: 0.28)) { call = nil }
        }
    }
}

/// Health, time and rounds, in the style of the system rather than of an arcade.
struct FightHUD: View {
    let display: FightDisplay
    /// Room taken by the menu bar.
    let top: CGFloat

    var body: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 18) {
                bar(0)
                clock
                bar(1)
            }
            .padding(.horizontal, 36)
            .padding(.top, top + 14)
            FlashView(count: display.flashes)
            if let name = display.quit { ForceQuitPanel(name: name).frame(maxHeight: .infinity).padding(.bottom, 120).transition(.scale(scale: 0.96).combined(with: .opacity)) }
            if let call = display.call, display.quit == nil {
                Text(call)
                    .font(.system(size: 92, weight: .heavy).width(.condensed))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 18, y: 5)
                    .frame(maxHeight: .infinity)
                    .padding(.bottom, 190)
                    .transition(.asymmetric(insertion: .scale(scale: 1.12).combined(with: .opacity), removal: .opacity))
                    .id(display.callID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private var clock: some View {
        Group {
            if display.isTraining { Image(systemName: "infinity") } else if let seconds = display.seconds { Text("\(seconds)").contentTransition(.numericText(countsDown: true)) } else { Image(systemName: "infinity") }
        }
        .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
        .foregroundStyle((display.seconds ?? 99) <= 10 && !display.isTraining ? Color(red: 1, green: 0.45, blue: 0.4) : .white)
        .frame(width: 74, height: 52)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.black.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.16)))
    }

    private func bar(_ index: Int) -> some View {
        let side = display.sides[index], isLeft = index == 0
        return VStack(alignment: isLeft ? .leading : .trailing, spacing: 6) {
            HealthBar(health: side.health, trail: side.trail, isLeft: isLeft).frame(height: 20)
            HStack(spacing: 10) {
                if isLeft { name(side, isLeft); Spacer(); pips(side.wins) } else { pips(side.wins); Spacer(); name(side, isLeft) }
            }
            HStack(spacing: 9) {
                if isLeft { energy(side, isLeft); apps(side, isLeft) } else { apps(side, isLeft); energy(side, isLeft) }
            }
            .padding(.top, 1)
            strings(index)
        }
        .frame(maxWidth: 520)
    }

    private func energy(_ side: FightDisplay.Side, _ isLeft: Bool) -> some View {
        let isFull = side.energy >= 1
        return HStack(spacing: 7) {
            let badge = Image(systemName: side.canForceQuit && isFull ? "xmark.octagon.fill" : side.power.symbol).font(.system(size: 13, weight: .bold))
                .foregroundStyle(isFull ? (side.canForceQuit ? Color(red: 1, green: 0.45, blue: 0.4) : Color(red: 0.55, green: 0.88, blue: 1)) : .white.opacity(0.55)).frame(width: 18)
            if isLeft { badge; EnergyBar(energy: side.energy, isLeft: isLeft).frame(width: 150, height: 6) } else { EnergyBar(energy: side.energy, isLeft: isLeft).frame(width: 150, height: 6); badge }
        }
        .shadow(color: .black.opacity(0.6), radius: 2)
    }

    /// The five apps. The brightest one comes out next.
    private func apps(_ side: FightDisplay.Side, _ isLeft: Bool) -> some View {
        let next = side.apps.firstIndex { $0.ready >= 1 }
        return HStack(spacing: 5) {
            ForEach(Array((isLeft ? Array(side.apps.enumerated()) : side.apps.enumerated().reversed())), id: \.offset) { index, app in
                Image(nsImage: NSImage(cgImage: AppIcons.picture(of: app.slot), size: CGSize(width: 24, height: 24)))
                    .resizable().frame(width: 24, height: 24)
                    .saturation(app.ready < 1 ? 0.15 : 1)
                    .overlay(alignment: .bottom) { Rectangle().fill(.black.opacity(0.58)).frame(height: 24 * (1 - app.ready)) }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(index == next && !side.isHolding ? 0.95 : 0.22), lineWidth: index == next && !side.isHolding ? 2 : 0.5))
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
    }

    private func name(_ side: FightDisplay.Side, _ isLeft: Bool) -> some View {
        HStack(spacing: 7) {
            if isLeft {
                Text(side.name).fontWeight(.bold)
                Text(side.style).opacity(0.72)
            } else {
                Text(side.style).opacity(0.72)
                Text(side.name).fontWeight(.bold)
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.8), radius: 3, y: 1)
    }

    private func pips(_ wins: Int) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<display.winsNeeded, id: \.self) { index in
                Circle().fill(index < wins ? Color(red: 1, green: 0.8, blue: 0.36) : .black.opacity(0.4)).overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 1)).frame(width: 11, height: 11)
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 2)
    }

    /// Blows in a row, shown on the side of whoever lands them.
    private func strings(_ index: Int) -> some View {
        let side = display.sides[index], hits = display.sides[1 - index]
        return VStack(alignment: index == 0 ? .leading : .trailing, spacing: 2) {
            if hits.combo > 1 {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(hits.combo)").font(.system(size: 34, weight: .heavy).width(.condensed).monospacedDigit())
                    Text("hits").font(.system(size: 15, weight: .semibold))
                    Text("−\(hits.comboDamage)").font(.system(size: 15, weight: .semibold).monospacedDigit()).opacity(0.75)
                }
            }
            if !side.conditions.isEmpty {
                HStack(spacing: 5) {
                    ForEach(side.conditions, id: \.self) { Text($0).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(.black.opacity(0.55))) }
                }
            }
            if let note = side.note { Text(note).font(.system(size: 15, weight: .bold)).foregroundStyle(Color(red: 1, green: 0.86, blue: 0.5)) }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.75), radius: 4, y: 1)
        .padding(.top, 8)
        .frame(height: 96, alignment: .top)
    }
}

/// One flash, as a camera makes it.
private struct FlashView: View {
    let count: Int
    @State private var strength = 0.0

    var body: some View {
        Color.white.opacity(strength).onChange(of: count) {
            strength = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.25 : 0.8
            withAnimation(.easeOut(duration: 0.55)) { strength = 0 }
        }
    }
}

/// The window everybody knows, with a fighter in it.
private struct ForceQuitPanel: View {
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Force Quit Applications").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity)
            Text("If an app doesn’t respond for a while, select its name and click Force Quit.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Image(systemName: "figure.martial.arts").frame(width: 20)
                Text("\(name) (not responding)")
                Spacer()
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor))
            Spacer(minLength: 20)
            HStack {
                Spacer()
                Text("Force Quit").font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 26).background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.75)))
            }
        }
        .padding(16)
        .frame(width: 330, height: 230)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.2)))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 14)
    }
}

/// Drains from the outside in, and turns from white to red near the end.
private struct HealthBar: View {
    let health: Double, trail: Double, isLeft: Bool

    var body: some View {
        GeometryReader { space in
            let wide = space.size.width, alignment: Alignment = isLeft ? .trailing : .leading
            ZStack(alignment: alignment) {
                Rectangle().fill(.black.opacity(0.5))
                Rectangle().fill(Color(red: 0.93, green: 0.36, blue: 0.27)).frame(width: wide * max(trail, 0))
                Rectangle().fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)).frame(width: wide * max(health, 0))
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.3), lineWidth: 1))
        }
    }

    private var colors: [Color] {
        health < 0.25 ? [Color(red: 1, green: 0.62, blue: 0.5), Color(red: 0.9, green: 0.36, blue: 0.27)] : [.white, Color(white: 0.8)]
    }
}

private struct EnergyBar: View {
    let energy: Double, isLeft: Bool

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: isLeft ? .leading : .trailing) {
                Capsule().fill(.black.opacity(0.5))
                Capsule().fill(energy >= 1 ? Color(red: 0.45, green: 0.85, blue: 1) : Color(red: 0.36, green: 0.62, blue: 0.95)).frame(width: max(space.size.width * energy, 0))
            }
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
        }
    }
}
