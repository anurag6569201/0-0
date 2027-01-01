import SwiftUI

/// Everything that lies over the stage when nobody is fighting.
struct FightMenus: View {
    let game: FightGame
    /// Room taken by the menu bar and by the Dock.
    let top: CGFloat
    let bottom: CGFloat

    var body: some View {
        ZStack {
            switch game.step {
            case .closed, .fighting: Color.clear
            case .loading: Badge(text: "Getting the fighters")
            case .lobby: LobbyView(game: game).padding(.top, top).transition(.opacity)
            case .reveal: RevealView(game: game).padding(.top, top).transition(.opacity)
            case .waiting: Badge(text: "Waiting for your friend")
            case .drawing(let who): DrawingView(game: game, who: who).id(who).transition(.opacity)
            case .paused: PauseView(game: game).transition(.opacity)
            case .over(let winner): ResultView(game: game, winner: winner).padding(.top, top).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.22), value: game.step)
        .environment(\.colorScheme, .dark)
        .tint(FightLook.gold)
    }
}

private struct Badge: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 15, weight: .medium))
        }
        .padding(.horizontal, 22).padding(.vertical, 15).fightPanel(18)
    }
}

/// Colours and shapes that all the menus share.
enum FightLook {
    static let gold = Color(red: 1, green: 0.8, blue: 0.36)
    static let sides = [Color(red: 1, green: 0.5, blue: 0.36), Color(red: 0.42, green: 0.72, blue: 1)]

    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy).width(.condensed) }

    /// A portrait of a character.
    static func face(_ id: String) -> NSImage? {
        if let known = faces[id] { return known }
        let picture = Figure.jackie.file("wardrobe/face-\(id).png").flatMap(NSImage.init(contentsOf:))
        faces[id] = picture
        return picture
    }
    private static var faces: [String: NSImage] = [:]
}

/// Frosted glass that shows the desktop behind the window.
struct Frost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension View {
    func fightPanel(_ corner: CGFloat = 22) -> some View {
        background(Frost().overlay(Color.black.opacity(0.38)).clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(.white.opacity(0.14)))
            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
    }
}

/// The big one, and the quiet ones.
struct FightButton: ButtonStyle {
    var isMain = false
    var isWide = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, isMain: isMain, isWide: isWide) }

    private struct Face: View {
        let configuration: Configuration
        let isMain: Bool, isWide: Bool
        @State private var isOver = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(isMain ? FightLook.title(25) : .system(size: 14, weight: .semibold))
                .foregroundStyle(isMain ? Color.black.opacity(0.86) : .white)
                .padding(.horizontal, isMain ? 34 : 16).padding(.vertical, isMain ? 11 : 8)
                .frame(maxWidth: isWide ? .infinity : nil)
                .background(
                    RoundedRectangle(cornerRadius: isMain ? 15 : 10, style: .continuous)
                        .fill(isMain ? AnyShapeStyle(FightLook.gold.opacity(isOver ? 1 : 0.92)) : AnyShapeStyle(.white.opacity(isOver ? 0.2 : 0.11)))
                )
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { isOver = $0 }
                .animation(.easeOut(duration: 0.12), value: isOver)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Turns the sounds of the pet and of the fight on or off. It is one switch for both.
struct SoundButton: View {
    @AppStorage("playsSounds") private var playsSounds = true
    var isWide = false

    var body: some View {
        Button {
            playsSounds.toggle()
            if playsSounds { FightSounds.shared.prepare(); FightSounds.shared.play(.bell, volume: 0.5) }
        } label: {
            if isWide { Text(playsSounds ? "Turn Sound Off" : "Turn Sound On") } else { Image(systemName: playsSounds ? "speaker.wave.2.fill" : "speaker.slash.fill").frame(width: 20, height: 17) }
        }
        .buttonStyle(FightButton(isWide: isWide)).accessibilityLabel(playsSounds ? "Turn sound off" : "Turn sound on").help(playsSounds ? "Sound is on" : "Sound is off")
    }
}

/// A few choices next to each other, of which one is on.
struct Choices<Value: Hashable>: View {
    let all: [(Value, String)]
    @Binding var chosen: Value

    var body: some View {
        HStack(spacing: 3) {
            ForEach(all, id: \.0) { value, name in
                let isOn = value == chosen
                Button { chosen = value } label: {
                    Text(name).font(.system(size: 12.5, weight: isOn ? .bold : .medium)).foregroundStyle(isOn ? Color.black.opacity(0.85) : .white.opacity(0.86))
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isOn ? .white.opacity(0.92) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.1)))
    }
}

/// An app's icon as a button or a picture.
struct AppTile: View {
    let slot: AppSlot
    var size: CGFloat = 44

    var body: some View {
        Image(nsImage: NSImage(cgImage: AppIcons.picture(of: slot), size: CGSize(width: size, height: size)))
            .resizable().frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
    }
}
