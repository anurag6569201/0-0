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
    var body: some View {
        Button("Show or Hide") { PetActions.summonPet() }
        Divider()
        Button("Wave") { PetActions.playOneHandWave() }
        Button("Dance") { PetActions.playRandomDancePackCenteredOnActiveDesktop() }
        Button("Sit") { PetActions.goSit() }
        Button("Climb a Window") { PetActions.climbAndPerchOnWindowAutonomously() }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
    }
}
