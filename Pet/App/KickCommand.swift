import AppKit

/// Handles "Kick the Front Window", including asking for the permissions it needs.
enum KickCommand {
    static func run() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        guard AXIsProcessTrusted() else {
            explainAccessibility()
            return
        }
        // Without this the kick still works, but a plain drawing of the window breaks instead of the real thing.
        if !canSeeWindows { CGRequestScreenCaptureAccess() }
        Task {
            do {
                PetController.shared.kick(try await KickableWindow.frontmost(on: screen))
            } catch KickableWindow.Failure.cannotMove {
                show("This window can’t be kicked", "The app it belongs to doesn’t let other apps move it. Try another window.")
            } catch {
                show("There’s no window to kick", "Open a window on this screen and try again. Full-screen windows don’t count.")
            }
        }
    }

    /// True when the pet may take a picture of a window, so that its real contents break.
    static var canSeeWindows: Bool { CGPreflightScreenCaptureAccess() }

    static func allowSeeingWindows() {
        let alert = NSAlert()
        alert.messageText = "Break windows with their real contents"
        alert.informativeText = "Your pet kicks a picture of the window, so the real one is never harmed. To take that picture, turn on Pet under Screen & System Audio Recording in System Settings, then open Pet again. Nothing is saved or sent anywhere. Without it, a plain window with the app’s icon breaks instead."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func explainAccessibility() {
        let alert = NSAlert()
        alert.messageText = "Let your pet kick windows"
        alert.informativeText = "To move other apps’ windows, turn on Pet under Accessibility in System Settings. A kicked window ends up minimized in the Dock. Click it there to get it back."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }
}
