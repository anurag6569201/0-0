import SwiftUI

/// Both line-ups face to face. Everyone takes one app away from the other.
struct RevealView: View {
    let game: FightGame
    @State private var bans: [Int?] = [nil, nil]
    @State private var isOut = false

    private var hasTwoPeople: Bool { game.setup.mode.hasTwoPeople }
    private var isOnline: Bool { game.setup.mode == .online }
    @State private var hasChosen = false
    /// Who chooses right now. In a fight that is only watched nobody has to.
    private var turn: Int? {
        if isOnline { return hasChosen ? nil : game.side }
        return bans[1] == nil ? 0 : bans[0] == nil && hasTwoPeople ? 1 : nil
    }

    var body: some View {
        VStack(spacing: 15) {
            Text(title).font(FightLook.title(32)).contentTransition(.opacity)
            HStack(alignment: .top, spacing: 34) { line(0); Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 300); line(1) }
            Button("Ban Nothing") { if isOnline { hasChosen = true; game.banOnline(nil) } else { finish() } }.buttonStyle(FightButton()).opacity(turn == nil ? 0 : 1)
        }
        .padding(.horizontal, 28).padding(.vertical, 20).fightPanel(28)
        .padding(.top, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { withAnimation(.spring(duration: 0.55, bounce: 0.2)) { isOut = true }; if game.setup.mode == .watch { for side in 0..<2 { bans[side] = game.computerBan(from: side) }; finish(after: 1.8) } }
    }

    private var title: String {
        if isOnline { return hasChosen ? (game.friendBan == nil ? "Your friend is choosing" : "Ready") : "Take one away from them" }
        return switch turn {
        case 0 where hasTwoPeople: "Player 1, take one away"
        case 0: "Take one away from them"
        case 1: "Player 2, take one away"
        default: "Ready"
        }
    }

    private func line(_ side: Int) -> some View {
        let corner = game.corners[side], canBan = turn == 1 - side && game.setup.mode != .watch
        return VStack(alignment: side == 0 ? .leading : .trailing, spacing: 9) {
            Text(corner.chosenFigure.name).font(FightLook.title(24)).foregroundStyle(FightLook.sides[side])
            ForEach(Array(corner.apps.enumerated()), id: \.offset) { index, slot in
                let isGone = bans[side] == index || isOnline && side == game.side && game.friendBan == .some(.some(index)) && hasChosen
                Button { ban(index, of: side) } label: {
                    HStack(spacing: 12) {
                        if side == 1 { words(slot, side) }
                        AppTile(slot: slot, size: 42).saturation(isGone ? 0 : 1)
                            .overlay { if isGone { Image(systemName: "xmark").font(.system(size: 24, weight: .heavy)).foregroundStyle(.white).shadow(radius: 3) } }
                        if side == 0 { words(slot, side) }
                    }
                    .opacity(isGone ? 0.42 : 1)
                    .padding(6).background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.white.opacity(canBan ? 0.07 : 0))).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!canBan)
                .offset(x: isOut ? 0 : (side == 0 ? -60 : 60)).opacity(isOut ? 1 : 0)
                .animation(.spring(duration: 0.5, bounce: 0.22).delay(Double(index) * 0.07), value: isOut)
            }
        }
        .frame(width: 340, alignment: side == 0 ? .leading : .trailing)
    }

    private func words(_ slot: AppSlot, _ side: Int) -> some View {
        VStack(alignment: side == 0 ? .leading : .trailing, spacing: 1) {
            Text("\(slot.name) · \(slot.power.name)").font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
            Text(slot.power.summary).font(.system(size: 11)).foregroundStyle(.white.opacity(0.62)).lineLimit(2).multilineTextAlignment(side == 0 ? .leading : .trailing)
        }
        .frame(width: 270, alignment: side == 0 ? .leading : .trailing)
    }

    private func ban(_ index: Int, of side: Int) {
        guard turn == 1 - side else { return }
        withAnimation(.easeOut(duration: 0.18)) { bans[side] = index }
        FightSounds.shared.play(.wood, volume: 0.7)
        if isOnline {
            hasChosen = true
            game.banOnline(index)
        } else if !hasTwoPeople {
            Task {
                try? await Task.sleep(for: .seconds(0.7))
                withAnimation(.easeOut(duration: 0.18)) { bans[0] = game.computerBan(from: 0) }
                FightSounds.shared.play(.wood, volume: 0.7)
                finish(after: 1.1)
            }
        } else if turn == nil { finish(after: 1) }
    }

    private func finish(after time: Double = 0) {
        Task {
            try? await Task.sleep(for: .seconds(time))
            if game.step == .reveal { game.finishReveal(bans) }
        }
    }
}
