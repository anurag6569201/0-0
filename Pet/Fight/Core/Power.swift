import Foundation

/// What an app does in a fight. It goes by the type of app, so every app works without being set up.
nonisolated enum AppPower: String, CaseIterable, Codable, Identifiable, Sendable {
    case meeting, inbox, notifications, mute, tabs, bass, flash, build, sudo, pin, sticky, trash, vault, backup, heavy

    var id: String { rawValue }

    var name: String {
        switch self {
        case .meeting: "Meeting"
        case .inbox: "Full Inbox"
        case .notifications: "Notifications"
        case .mute: "On Mute"
        case .tabs: "Too Many Tabs"
        case .bass: "Bass Drop"
        case .flash: "Flash"
        case .build: "Building…"
        case .sudo: "sudo"
        case .pin: "Dropped Pin"
        case .sticky: "Sticky Notes"
        case .trash: "Empty Trash"
        case .vault: "Vault"
        case .backup: "Backup"
        case .heavy: "Heavyweight"
        }
    }

    var summary: String {
        switch self {
        case .meeting: "Calendar pages drop around them. They are stuck until they get out."
        case .inbox: "Mail pours down and piles up. Everyone wades through it."
        case .notifications: "Five banners fly in, one after the other."
        case .mute: "No apps and no powers for them for a while."
        case .tabs: "A stack of tabs on their back slows them down."
        case .bass: "A shock through the floor throws them back."
        case .flash: "Blinds anyone who looks. They cannot guard."
        case .build: "Takes a moment. Then the next blow is huge."
        case .sudo: "The next blow cannot be blocked."
        case .pin: "Comes down where they are standing."
        case .sticky: "Notes on the floor hold on to their feet."
        case .trash: "Pulls them in."
        case .vault: "Nothing gets through from the front."
        case .backup: "Gives back some of the health just lost."
        case .heavy: "Thrown, it hits twice as hard."
        }
    }

    /// How to deal with it.
    var answer: String {
        switch self {
        case .meeting: "Move before the pages land, or press buttons to get out."
        case .inbox: "Step out of it, or fight at a distance."
        case .notifications: "Guard, or step aside."
        case .mute: "Use your fists."
        case .tabs: "Guard until it passes."
        case .bass: "Guard, or be far away."
        case .flash: "Guard or duck to cover your eyes."
        case .build: "Hit them while they build."
        case .sudo: "Do not block. Move."
        case .pin: "Watch its shadow, and step away."
        case .sticky: "Step aside over them."
        case .trash: "Dash away."
        case .vault: "Wait it out."
        case .backup: "Hit them before it is done."
        case .heavy: "Duck, or step aside."
        }
    }

    /// Seconds until the same app can be taken out again.
    var wait: Float {
        switch self {
        case .meeting, .flash, .build: 20
        case .heavy, .notifications, .mute: 13
        default: 16
        }
    }

    /// Goes by the category an app gives itself, and by its name where that says more.
    static func of(bundleID: String, category: String?, name: String) -> AppPower {
        let id = bundleID.lowercased(), name = name.lowercased()
        func has(_ words: String...) -> Bool { words.contains { id.contains($0) || name.contains($0) } }
        if has("calendar", "fantastical", "ical") { return .meeting }
        if has("zoom", "facetime", "teams", "webex", "meet", "skype", "gotomeeting") { return .mute }
        if has("slack", "discord", "whatsapp", "telegram", "messages", "mobilesms", "messenger", "signal", "wechat") { return .notifications }
        if has("mail", "outlook", "spark", "airmail", "superhuman", "thunderbird") { return .inbox }
        if has("terminal", "iterm", "warp", "ghostty", "kitty", "alacritty", "hyper") { return .sudo }
        if has("safari", "chrome", "firefox", "browser", "edge", "opera", "vivaldi", "thebrowsercompany") { return .tabs }
        if has("photos", "photo", "lightroom", "camera", "booth", "darkroom", "image capture") { return .flash }
        if has("maps", "earth", "uber", "findmy") { return .pin }
        if has("notes", "notion", "obsidian", "stickies", "bear", "evernote", "craft", "onenote", "reminders", "things") { return .sticky }
        if has("password", "keychain", "authenticator", "bitwarden", "vpn", "lastpass", "security") { return .vault }
        if has("dropbox", "drive", "icloud", "onedrive", "box", "backup", "timemachine", "sync") { return .backup }
        if has("trash", "finder", "cleaner", "cleanmymac", "uninstaller") { return .trash }
        if has("music", "spotify", "garageband", "logic", "ableton", "tidal", "deezer", "podcasts", "voicememos", "sound") { return .bass }
        if has("xcode", "code", "jetbrains", "intellij", "android", "cursor", "sublime", "github", "docker", "simulator", "zed") { return .build }
        switch category ?? "" {
        case let c where c.contains("music"): return .bass
        case let c where c.contains("photo"): return .flash
        case let c where c.contains("developer"): return .build
        case let c where c.contains("social"): return .notifications
        case let c where c.contains("navigation") || c.contains("travel"): return .pin
        case let c where c.contains("utilities"): return .vault
        default: return .heavy
        }
    }
}

/// One of the five apps a fighter brings along.
nonisolated struct AppSlot: Codable, Hashable, Sendable {
    var bundleID: String
    var name: String
    var power: AppPower
}

/// What the Mac itself can do. Everybody picks one, and it takes a full bar of energy.
nonisolated enum MacPower: String, CaseIterable, Codable, Identifiable, Sendable {
    case undo, windowDrop, beachBall, darkMode

    var id: String { rawValue }

    var name: String {
        switch self {
        case .undo: "Undo"
        case .windowDrop: "Window Drop"
        case .beachBall: "Beach Ball"
        case .darkMode: "Dark Mode"
        }
    }

    var summary: String {
        switch self {
        case .undo: "You run backwards through the last three seconds, and get that health back."
        case .windowDrop: "You pull a window down on their head."
        case .beachBall: "They stop responding for a moment."
        case .darkMode: "The light goes out. You see them, they hardly see you."
        }
    }

    var answer: String {
        switch self {
        case .undo: "Be there when they arrive."
        case .windowDrop: "Watch the shadow, and step away."
        case .beachBall: "Guard when they raise their hand."
        case .darkMode: "Watch the edges of their body."
        }
    }

    var symbol: String {
        switch self {
        case .undo: "arrow.uturn.backward"
        case .windowDrop: "macwindow"
        case .beachBall: "circle.hexagongrid.circle"
        case .darkMode: "moon.fill"
        }
    }
}
