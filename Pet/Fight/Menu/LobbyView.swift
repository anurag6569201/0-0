import SwiftUI

/// Who fights, with what, and how. The two of them stand on the Dock below while it is chosen.
struct LobbyView: View {
    @Bindable var game: FightGame
    @State private var showsKeys = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            CornerPanel(game: game, side: 0)
            Spacer(minLength: 20)
            middle
            Spacer(minLength: 20)
            switch game.setup.mode {
            case .arcade: LadderPanel(game: game)
            case .ghost: GhostPanel(game: game)
            case .online: FriendPanel(game: game)
            default: CornerPanel(game: game, side: 1)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var middle: some View {
        VStack(spacing: 14) {
            Text("Dock Fight").font(FightLook.title(46)).shadow(color: .black.opacity(0.5), radius: 10, y: 3)
            VStack(spacing: 14) {
                modes
                Text(game.setup.mode.summary).font(.system(size: 13)).foregroundStyle(.white.opacity(0.72)).multilineTextAlignment(.center).frame(height: 18)
                options
            }
            .padding(16).fightPanel()
            HStack(spacing: 12) {
                // Keeps the big button in the middle.
                SoundButton().hidden()
                Button("Keys") { showsKeys = true }.buttonStyle(FightButton()).popover(isPresented: $showsKeys, arrowEdge: .bottom) { KeysView(controls: game.controls) }
                Button(game.setup.mode == .training ? "Train" : game.setup.mode == .online ? "Open a Room" : "Fight") { game.start() }.buttonStyle(FightButton(isMain: true)).keyboardShortcut(game.setup.mode == .online ? nil : .defaultAction).disabled(game.isStaging || game.setup.mode == .ghost && game.ghost == nil || game.setup.mode == .online && game.line != .closed)
                Button("Close") { game.close() }.buttonStyle(FightButton())
                SoundButton()
            }
            if let problem = game.problem { Text(problem).font(.system(size: 13, weight: .medium)).foregroundStyle(FightLook.gold).padding(.horizontal, 14).padding(.vertical, 8).fightPanel(12) }
        }
        .frame(maxWidth: 560)
    }

    private var modes: some View {
        HStack(spacing: 6) {
            ForEach(FightSetup.Mode.allCases) { mode in
                let isOn = game.setup.mode == mode
                Button { game.setup.mode = mode } label: {
                    VStack(spacing: 5) {
                        Image(systemName: mode.symbol).font(.system(size: 17, weight: .semibold)).frame(height: 21)
                        Text(mode.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(isOn ? Color.black.opacity(0.85) : .white.opacity(0.88))
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(isOn ? .white.opacity(0.92) : .white.opacity(0.08)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var options: some View {
        let mode = game.setup.mode
        VStack(spacing: 9) {
            if [.computer, .watch, .arcade].contains(mode) || mode == .training && game.setup.dummy == .fights {
                row("Skill") { Choices(all: Brain.Skill.allCases.map { ($0, $0.name) }, chosen: $game.setup.skill) }
            }
            if mode == .training {
                row("They") { Choices(all: FightSetup.Dummy.allCases.map { ($0, $0.name) }, chosen: $game.setup.dummy) }
            } else {
                row("Rounds to win") { Choices(all: [(1, "1"), (2, "2"), (3, "3")], chosen: $game.setup.wins) }
                row("Time") { Choices(all: [(45, "45 s"), (60, "60 s"), (99, "99 s"), (nil, "No limit")] as [(Int?, String)], chosen: $game.setup.seconds) }
            }
            HStack(spacing: 18) {
                Toggle("Apps", isOn: $game.setup.hasApps)
                if mode != .training {
                    if mode != .arcade { Toggle("Bans", isOn: $game.setup.hasBans).disabled(!game.setup.hasApps) }
                    Toggle("Draw a weapon", isOn: $game.setup.hasDrawing)
                }
            }
            .toggleStyle(.checkbox).font(.system(size: 13, weight: .medium)).padding(.top, 3)
        }
    }

    private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            Spacer()
            content()
        }
    }
}

/// One side: the character, the clothes, five apps and a power.
private struct CornerPanel: View {
    @Bindable var game: FightGame
    let side: Int
    @State private var picking: Int?

    private var corner: FightSetup.Corner { game.setup.corners[side] }

    var body: some View {
        let style = Style.of(corner.figure)
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(side == 0 ? (game.setup.mode == .watch ? "Computer" : game.setup.mode == .together ? "Player 1" : "You") : game.opponentTitle).font(.system(size: 12, weight: .bold)).foregroundStyle(FightLook.sides[side])
                Spacer()
                Button { shuffle() } label: { Image(systemName: "shuffle").font(.system(size: 12, weight: .semibold)) }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.75)).help("Surprise me")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 7) { ForEach(Figure.all.filter(\.isInstalled)) { face($0) } }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(corner.chosenFigure.name).font(FightLook.title(25))
                    Text(style.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                }
                Text(style.summary).font(.system(size: 12)).foregroundStyle(.white.opacity(0.68)).fixedSize(horizontal: false, vertical: true)
            }
            outfit
            if game.setup.hasApps { appRow }
            powerRow
            record
        }
        .padding(15)
        .frame(width: 292)
        .fightPanel()
    }

    private func face(_ figure: Figure) -> some View {
        let isOn = corner.figure == figure.id
        return Button {
            guard !isOn else { return }
            var next = corner
            next.figure = figure.id
            // Two of the same wear different things, so that they can be told apart.
            let taken = game.setup.corners[1 - side]
            next.wear((figure.outfits.first { taken.figure != figure.id || taken.outfit != $0.id } ?? figure.outfits[0]).id)
            game.setup.corners[side] = next
        } label: {
            Group {
                if let picture = FightLook.face(figure.id) { Image(nsImage: picture).resizable().scaledToFill() } else { Image(systemName: "figure.martial.arts").font(.system(size: 30)) }
            }
            .frame(width: 82, height: 70).clipped()
            .background(.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(isOn ? FightLook.sides[side] : .white.opacity(0.12), lineWidth: isOn ? 2.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(figure.name).accessibilityLabel(figure.name).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var outfit: some View {
        let all = corner.wardrobe, index = all.firstIndex { $0.id == corner.outfit } ?? 0
        func move(_ step: Int) { game.setup.corners[side].wear(all[(index + step + all.count) % all.count].id) }
        return HStack {
            Text("Outfit").foregroundStyle(.white.opacity(0.7))
            Spacer()
            Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 20, height: 22).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Previous outfit")
            Text(all[index].name).fontWeight(.semibold).lineLimit(1).frame(minWidth: 96)
            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 20, height: 22).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Next outfit")
        }
        .font(.system(size: 13))
    }

    private var appRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Five apps from your Dock").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
            HStack(spacing: 8) {
                ForEach(Array(corner.apps.enumerated()), id: \.offset) { index, slot in
                    Button { picking = index } label: { AppTile(slot: slot, size: 45) }.buttonStyle(.plain).help("\(slot.name): \(slot.power.name). \(slot.power.summary)")
                        .popover(isPresented: Binding(get: { picking == index }, set: { if !$0 { picking = nil } }), arrowEdge: side == 0 ? .trailing : .leading) { picker(index) }
                }
            }
        }
    }

    private func picker(_ index: Int) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(game.apps.filter { app in !corner.apps.enumerated().contains { $0.offset != index && $0.element.bundleID == app.bundleID } }, id: \.bundleID) { app in
                    Button {
                        game.setup.corners[side].apps[index] = app
                        picking = nil
                    } label: {
                        HStack(spacing: 11) {
                            AppTile(slot: app, size: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) { Text(app.name).fontWeight(.semibold); Text(app.power.name).foregroundStyle(FightLook.gold) }.font(.system(size: 13))
                                Text(app.power.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(7).background(RoundedRectangle(cornerRadius: 8).fill(app == corner.apps[index] ? Color.white.opacity(0.14) : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
        }
        .frame(width: 400, height: 380)
    }

    private var powerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mac power").foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(corner.power.name).fontWeight(.semibold)
            }
            .font(.system(size: 13))
            HStack(spacing: 7) {
                ForEach(MacPower.allCases) { power in
                    let isOn = corner.power == power
                    Button { game.setup.corners[side].power = power } label: {
                        Image(systemName: power.symbol).font(.system(size: 16, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 34)
                            .foregroundStyle(isOn ? Color.black.opacity(0.85) : .white.opacity(0.9))
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isOn ? .white.opacity(0.92) : .white.opacity(0.1)))
                    }
                    .buttonStyle(.plain).help(power.summary).accessibilityLabel(power.name).accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            Text(corner.power.summary).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.62)).fixedSize(horizontal: false, vertical: true).frame(height: 30, alignment: .top)
        }
    }

    @ViewBuilder private var record: some View {
        let other = game.setup.corners[1 - side], tally = game.records.between(corner.figure, other.figure)
        if tally.played > 0, corner.figure != other.figure {
            HStack(spacing: 5) {
                if game.records.champion == corner.figure { Image(systemName: "crown.fill").foregroundStyle(FightLook.gold) }
                Text("\(tally.won)–\(tally.lost) against \(other.chosenFigure.name)")
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.72))
        }
    }

    private func shuffle() {
        guard let figure = Figure.all.filter({ $0.isInstalled && $0.id != game.setup.corners[1 - side].figure }).randomElement() else { return }
        game.setup.corners[side] = FightSetup.Corner(
            figure: figure.id, outfit: (figure.outfits.randomElement() ?? figure.outfits[0]).id, apps: AppIcons.suggestion(from: game.apps, shuffled: true), power: MacPower.allCases.randomElement() ?? .undo
        )
    }
}

/// Who is waiting in the arcade.
private struct LadderPanel: View {
    let game: FightGame

    var body: some View {
        let weekday = Calendar.current.component(.weekday, from: Date()), best = game.records.arcade[game.setup.skill.rawValue] ?? 0
        VStack(alignment: .leading, spacing: 12) {
            Text("Arcade").font(.system(size: 12, weight: .bold)).foregroundStyle(FightLook.sides[1])
            Text("Everyone else").font(FightLook.title(22))
            HStack(spacing: 6) {
                ForEach(Figure.all.filter { $0.isInstalled && $0.id != game.setup.corners[0].figure }) { figure in
                    if let picture = FightLook.face(figure.id) { Image(nsImage: picture).resizable().scaledToFill().frame(width: 46, height: 46).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous)).help(figure.name) }
                }
            }
            Text("They get better as you go on. Then one of these:").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
            ForEach(Boss.allCases) { boss in
                let isThere = Boss.available(weekday: weekday).contains(boss)
                VStack(alignment: .leading, spacing: 2) {
                    Text(boss.name).font(.system(size: 13, weight: .bold))
                    Text(boss.rule).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true)
                }
                .opacity(isThere ? 1 : 0.42)
            }
            if best > 0 { Text("Furthest on \(game.setup.skill.name): \(best) of 6").font(.system(size: 12, weight: .semibold)).foregroundStyle(FightLook.gold) }
        }
        .padding(15).frame(width: 292, alignment: .leading).fightPanel()
    }
}

/// Whose ghost to fight, and one's own.
private struct GhostPanel: View {
    let game: FightGame
    @State private var store = GhostStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ghost").font(.system(size: 12, weight: .bold)).foregroundStyle(FightLook.sides[1])
            Text("Fight somebody’s habits").font(FightLook.title(22))
            row(store.mine, title: "You", note: store.mine.habits.isReady ? "From \(store.mine.habits.fights) fights" : "Play a few fights against the computer first. Your ghost learns from them.", isReady: store.mine.habits.isReady)
            ForEach(store.others) { ghost in
                row(ghost, title: ghost.name, note: Figure.all.first { $0.id == ghost.figure }?.name ?? "", isReady: true)
                    .contextMenu { Button("Remove") { store.remove(ghost) } }
            }
            HStack(spacing: 8) {
                Button("Add…") { game.problem = store.take() }.buttonStyle(FightButton())
                Button("Send Mine…") { store.export() }.buttonStyle(FightButton()).disabled(!store.mine.habits.isReady)
            }
            Text("A ghost is a small file: the fighter, the five apps, and counts of what somebody tends to do. It holds no recording.").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(15).frame(width: 292, alignment: .leading).fightPanel()
        .onAppear { if let ghost = game.ghost { game.take(ghost) } }
    }

    private func row(_ ghost: Ghost, title: String, note: String, isReady: Bool) -> some View {
        let isOn = game.ghost?.id == ghost.id
        return Button { game.ghostID = ghost.id } label: {
            HStack(spacing: 10) {
                if let picture = FightLook.face(ghost.figure) { Image(nsImage: picture).resizable().scaledToFill().frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(note).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(8).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(isOn ? 0.16 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isOn ? FightLook.sides[1] : .clear, lineWidth: 2)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!isReady)
    }
}

/// A room for two Macs.
private struct FriendPanel: View {
    let game: FightGame
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Friend").font(.system(size: 12, weight: .bold)).foregroundStyle(FightLook.sides[1])
            switch game.line {
            case .closed, .failed:
                Text("On the same network").font(FightLook.title(22))
                Text("Open a room and tell your friend the code, or type in theirs.").font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField("Code", text: $code).textFieldStyle(.plain).font(.system(size: 19, weight: .bold, design: .monospaced)).textCase(.uppercase)
                        .padding(.horizontal, 12).padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.12)))
                        .onChange(of: code) { code = String(code.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(5)) }.onSubmit { game.joinRoom(code) }
                    Button("Join") { game.joinRoom(code) }.buttonStyle(FightButton()).disabled(code.count != 5)
                }
            case .waiting:
                Text("Tell your friend").font(.system(size: 13)).foregroundStyle(.white.opacity(0.75))
                Text(game.code).font(.system(size: 44, weight: .heavy, design: .monospaced)).kerning(4).textSelection(.enabled)
                HStack(spacing: 9) { ProgressView().controlSize(.small); Text("The room is open").font(.system(size: 13)) }
                Button("Close the Room") { game.hangUp() }.buttonStyle(FightButton())
            case .searching:
                HStack(spacing: 9) { ProgressView().controlSize(.small); Text("Looking for room \(game.code)").font(.system(size: 13)) }
                Button("Cancel") { game.hangUp() }.buttonStyle(FightButton())
            case .connected:
                HStack(spacing: 9) { ProgressView().controlSize(.small); Text("Your friend is here").font(.system(size: 13)) }
            }
            Text("Both need the same version of Pet, and the same network or Wi-Fi turned on. Your friend sees your fighter, your five apps and what you draw. Nothing else leaves this Mac.").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(15).frame(width: 292, alignment: .leading).fightPanel()
    }
}
