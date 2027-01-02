import AppKit
import Carbon.HIToolbox
import GameController

/// Which key does what. Both hands have their own set of four buttons, so either one can do the hitting.
struct KeyMap: Codable, Equatable {
    /// Key codes are the same place on every keyboard, whatever is printed there.
    var left: UInt16, right: UInt16, up: UInt16, down: UInt16
    var punch: UInt16, kick: UInt16, app: UInt16, power: UInt16

    /// W A S D with F G R T.
    static let first = KeyMap(left: 0, right: 2, up: 13, down: 1, punch: 3, kick: 5, app: 15, power: 17)
    /// The arrows with J K U I.
    static let second = KeyMap(left: 123, right: 124, up: 126, down: 125, punch: 38, kick: 40, app: 32, power: 34)

    var all: [(WritableKeyPath<KeyMap, UInt16>, Buttons, String)] {
        [
            (\.left, .left, "Left"), (\.right, .right, "Right"), (\.up, .up, "Step away, jump"), (\.down, .down, "Step near, duck"),
            (\.punch, .punch, "Punch"), (\.kick, .kick, "Kick"), (\.app, .app, "App"), (\.power, .power, "Power"),
        ]
    }

    func button(for key: UInt16) -> Buttons? { all.first { self[keyPath: $0.0] == key }?.1 }

    /// What is printed on a key on the keyboard in use.
    static func name(of key: UInt16) -> String {
        switch key {
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 36: return "↩"
        case 48: return "⇥"
        case 49: return "Space"
        case 51: return "⌫"
        case 53: return "esc"
        default: break
        }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "#\(key)" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            _ = UCKeyTranslate(layout, key, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
        }
        let text = String(utf16CodeUnits: characters, count: length).uppercased()
        return text.isEmpty ? "#\(key)" : text
    }
}

/// What is held down right now, on the keyboard and on up to two controllers. Written on the main thread, read by the fight.
nonisolated final class FightInput: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [Buttons] = [[], []]
    private var pads: [Buttons] = [[], []]
    /// The number that is held down. It counts for whoever is choosing an app at that moment.
    private var number = 0

    /// With one player, both sets of keys and every controller belong to them.
    func buttons(for player: Int, isAlone: Bool) -> Buttons {
        lock.withLock { (isAlone ? keys[0].union(keys[1]).union(pads[0]).union(pads[1]) : keys[player].union(pads[player])).union(.pick(number)) }
    }

    func set(_ button: Buttons, _ isDown: Bool, set index: Int) {
        lock.withLock { if isDown { keys[index].insert(button) } else { keys[index].remove(button) } }
    }

    func setNumber(_ number: Int, _ isDown: Bool) {
        lock.withLock { if isDown { self.number = number } else if self.number == number { self.number = 0 } }
    }

    func setPad(_ buttons: Buttons, player: Int) { lock.withLock { pads[player] = buttons } }

    func releaseAll() { lock.withLock { keys = [[], []]; pads = [[], []]; number = 0 } }
}

/// Listens to keys and controllers while a fight is on, and to nothing at any other time.
final class FightControls {
    let input = FightInput()
    var maps: [KeyMap]
    /// Only during a fight. At any other time keys do what they always do, apart from Escape.
    var isOn = false { didSet { if !isOn { input.releaseAll() } } }
    /// Somebody is choosing a key right now, so the next one is not meant for the game.
    var isAsking = false
    var onPause: (() -> Void)?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    init(maps: [KeyMap]) { self.maps = maps }

    func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in self?.handle(event) == true ? nil : event }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.connect() } })
        }
        connect()
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        for controller in GCController.controllers() { controller.extendedGamepad?.valueChangedHandler = nil }
        input.releaseAll()
    }

    /// The row above the letters, and the keypad.
    private static let numbers: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9]

    private func handle(_ event: NSEvent) -> Bool {
        // Shortcuts such as Command-Q go on working.
        guard event.modifierFlags.isDisjoint(with: [.command, .control]), !isAsking else { return false }
        // A list or a panel that is open closes with Escape before anything else does.
        if let window = event.window, !(window is FightWindow) { return false }
        if event.keyCode == 53 {
            if event.type == .keyDown, !event.isARepeat { onPause?() }
            return true
        }
        guard isOn else { return false }
        var isKnown = false
        for (index, map) in maps.enumerated() {
            guard let button = map.button(for: event.keyCode) else { continue }
            if !event.isARepeat { input.set(button, event.type == .keyDown, set: index) }
            isKnown = true
        }
        if !isKnown, let number = Self.numbers[event.keyCode] {
            if !event.isARepeat { input.setNumber(number, event.type == .keyDown) }
            return true
        }
        // Any other key would only make the system beep.
        return isKnown || event.type == .keyDown
    }

    private func connect() {
        for (index, controller) in GCController.controllers().prefix(2).enumerated() {
            let input = input
            controller.extendedGamepad?.valueChangedHandler = { pad, _ in
                var buttons: Buttons = []
                let x = pad.leftThumbstick.xAxis.value, y = pad.leftThumbstick.yAxis.value
                if pad.dpad.left.isPressed || x < -0.45 { buttons.insert(.left) }
                if pad.dpad.right.isPressed || x > 0.45 { buttons.insert(.right) }
                if pad.dpad.up.isPressed || y > 0.6 { buttons.insert(.up) }
                if pad.dpad.down.isPressed || y < -0.6 { buttons.insert(.down) }
                if pad.buttonX.isPressed { buttons.insert(.punch) }
                if pad.buttonA.isPressed { buttons.insert(.kick) }
                if pad.buttonY.isPressed || pad.rightShoulder.isPressed { buttons.insert(.app) }
                if pad.buttonB.isPressed || pad.rightTrigger.isPressed { buttons.insert(.power) }
                input.setPad(buttons, player: index)
            }
            controller.extendedGamepad?.buttonMenu.pressedChangedHandler = { [weak self] _, _, isDown in
                if isDown { DispatchQueue.main.async { self?.onPause?() } }
            }
        }
    }
}
