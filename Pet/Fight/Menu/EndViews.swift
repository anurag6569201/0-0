import SwiftUI

/// The fight stands still.
struct PauseView: View {
    @Bindable var game: FightGame
    @State private var showsKeys = false

    var body: some View {
        VStack(spacing: 12) {
            Text(game.setup.mode == .online ? "Dock Fight" : "Paused").font(FightLook.title(34)).padding(.bottom, game.setup.mode == .online ? 0 : 4)
            if game.setup.mode == .online { Text("Your friend does not wait.").font(.system(size: 13)).foregroundStyle(.white.opacity(0.72)).padding(.bottom, 4) }
            Button("Go On") { game.resume() }.buttonStyle(FightButton(isMain: true, isWide: true)).keyboardShortcut(.defaultAction)
            if game.setup.mode == .training {
                Choices(all: FightSetup.Dummy.allCases.map { ($0, $0.name) }, chosen: Binding(get: { game.setup.dummy }, set: { game.changeDummy($0) })).padding(.vertical, 4)
            }
            Button("Keys") { showsKeys = true }.buttonStyle(FightButton(isWide: true)).popover(isPresented: $showsKeys, arrowEdge: .trailing) { KeysView(controls: game.controls) }
            SoundButton(isWide: true)
            Button("End This Fight") { game.backToLobby() }.buttonStyle(FightButton(isWide: true))
            Button("Close Dock Fight") { game.close() }.buttonStyle(FightButton(isWide: true))
        }
        .frame(width: 270).padding(24).fightPanel(26)
        .padding(.bottom, 120)
    }
}

/// Who has won, the end once more, and what to do next.
struct ResultView: View {
    let game: FightGame
    let winner: Int
    @State private var clip: ClipMaker.State = .idle
    @State private var shape = ClipMaker.Shape.wide
    @State private var hasSound = true

    /// As large as it can be without hiding the winner, who stands below.
    private var replayHeight: CGFloat {
        let size = game.screen.frame.size
        return min(max(size.height - CGFloat(FightGame.scale(for: size)) * 158 - 318, 230), 360)
    }

    var body: some View {
        let corner = game.corners[winner], other = game.corners[1 - winner], tally = game.records.between(corner.figure, other.figure)
        VStack(spacing: 12) {
            VStack(spacing: 1) {
                Text("\(name(winner)) Wins").font(FightLook.title(40)).foregroundStyle(FightLook.sides[winner])
                HStack(spacing: 14) {
                    if corner.figure != other.figure, tally.played > 1 { Text("\(tally.won)–\(tally.lost) against \(name(1 - winner))") }
                    if let run = game.run { Text(run.stage >= run.count ? "Arcade cleared" : "\(run.stage) of \(run.count) beaten") }
                    if game.records.streak > 1, winner == game.side, game.run == nil { Text("\(game.records.streak) in a row") }
                }
                .font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.76))
            }
            if let memory = game.memory {
                ReplayView(memory: memory).frame(width: (replayHeight * 16 / 9).rounded(), height: replayHeight).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.16)))
                HStack(spacing: 12) {
                    Choices(all: ClipMaker.Shape.allCases.map { ($0, $0.name) }, chosen: $shape).disabled(clip.isBusy)
                    Toggle("Sound", isOn: $hasSound).toggleStyle(.checkbox).font(.system(size: 13, weight: .medium)).disabled(clip.isBusy)
                    Button(clip.label) { clip.isBusy ? () : save(memory) }.buttonStyle(FightButton()).disabled(clip.isBusy)
                    if case .saved(let url) = clip { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(FightButton()) }
                }
                if case .failed(let reason) = clip { Text(reason).font(.system(size: 12)).foregroundStyle(FightLook.sides[0]) }
            }
            HStack(spacing: 12) {
                Button("Lobby") { game.backToLobby() }.buttonStyle(FightButton())
                Button(next) { game.again() }.buttonStyle(FightButton(isMain: true)).keyboardShortcut(.defaultAction)
                Button("Close") { game.close() }.buttonStyle(FightButton())
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 24).padding(.vertical, 18).fightPanel(28)
        .padding(.top, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Bosses go by their own names.
    private func name(_ side: Int) -> String {
        // The stage counts up with a win, so the one just fought is the one before.
        if side == 1, let run = game.run, run.stage - (winner == 0 ? 1 : 0) >= run.opponents.count { return run.boss.name }
        return game.corners[side].chosenFigure.name
    }

    private var next: String {
        guard let run = game.run else { return "Again" }
        if winner != 0 { return "Try Again" }
        return run.stage >= run.count ? "Start Over" : run.isAtBoss ? "Face the Boss" : "Next One"
    }

    private func save(_ memory: FightMemory) {
        clip = .making(0)
        Task { clip = await ClipMaker.save(memory, title: "\(name(winner)) wins", shape: shape, hasSound: hasSound) { clip = .making($0) } }
    }
}

/// Which key does what. Click one to change it.
struct KeysView: View {
    let controls: FightControls?
    @State private var maps = FightKeyStore.maps
    @State private var waiting: (set: Int, path: WritableKeyPath<KeyMap, UInt16>)?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Keys").font(.system(size: 15, weight: .bold))
            HStack(alignment: .top, spacing: 26) { ForEach(0..<2, id: \.self) { set($0) } }
            Text("Alone, both sets and any controller are yours. With two people, the left set belongs to Player 1.").font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                ForEach([
                    ("Forward twice", "dash in"), ("Back twice", "hop away"), ("Hold back", "guard, high and middle"), ("Down and back", "guard low"), ("Direction + Punch or Kick", "a different blow each"),
                    ("App", "take one from the Dock, or pick up what lies there"), ("App, with something in hand", "tap to throw, hold to use its power"), ("Power, with a full bar", "your Mac power"),
                ], id: \.0) { what, does in
                    HStack(alignment: .firstTextBaseline, spacing: 6) { Text(what).fontWeight(.semibold); Text(does).foregroundStyle(.secondary) }.font(.system(size: 11.5))
                }
            }
            Button("Back to the Usual Keys") { maps = [.first, .second]; keep() }.font(.system(size: 12))
        }
        .padding(18).frame(width: 430)
        .onDisappear { stop() }
    }

    private func set(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(index == 0 ? "Left hand" : "Right hand").font(.system(size: 12, weight: .semibold)).foregroundStyle(FightLook.sides[index])
            ForEach(Array(maps[index].all.enumerated()), id: \.offset) { _, one in
                let isWaiting = waiting?.set == index && waiting?.path == one.0
                HStack {
                    Text(one.2).font(.system(size: 12.5))
                    Spacer()
                    Button { listen(index, one.0) } label: {
                        Text(isWaiting ? "Press a key" : KeyMap.name(of: maps[index][keyPath: one.0])).font(.system(size: 12, weight: .semibold)).frame(minWidth: 56).padding(.vertical, 3).padding(.horizontal, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(isWaiting ? FightLook.gold.opacity(0.45) : Color.primary.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(width: 178)
    }

    private func listen(_ index: Int, _ path: WritableKeyPath<KeyMap, UInt16>) {
        stop()
        controls?.isAsking = true
        waiting = (index, path)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode != 53 {
                // Whatever had this key before gets the one that is free now.
                let old = maps[index][keyPath: path]
                for n in maps.indices { for one in maps[n].all where maps[n][keyPath: one.0] == event.keyCode { maps[n][keyPath: one.0] = old } }
                maps[index][keyPath: path] = event.keyCode
                keep()
            }
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        waiting = nil
        controls?.isAsking = false
    }

    private func keep() {
        FightKeyStore.maps = maps
        controls?.maps = maps
    }
}
