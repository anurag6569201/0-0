import SwiftUI

@main
struct PetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Pet", systemImage: "figure.dance") {
            PetMenu()
        }
    }
}

private struct PetMenu: View {
    @AppStorage("playsSounds") private var playsSounds = true

    var body: some View {
        Button("Show or Hide") { PetActions.summonPet() }
        Divider()
        Button("Kick the Front Window") { KickCommand.run() }
        if !KickCommand.canSeeWindows {
            Button("Show Real Window Contents…") { KickCommand.allowSeeingWindows() }
        }
        Divider()
        Button("Wave") { PetActions.playOneHandWave() }
        Button("Dance") { PetActions.playRandomDancePackCenteredOnActiveDesktop() }
        Button("Sit") { PetActions.goSit() }
        Button("Climb a Window") { PetActions.climbAndPerchOnWindowAutonomously() }
        Divider()
        Toggle("Sound", isOn: $playsSounds)
        Button("Quit") { NSApp.terminate(nil) }
    }
}
