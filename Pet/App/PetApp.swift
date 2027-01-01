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
    @ObservedObject private var wardrobe = Wardrobe.shared

    var body: some View {
        Button("Show or Hide") { PetActions.summonPet() }
        Divider()
        Button("Kick the Front Window") { KickCommand.run() }
        Button("Dock Fight…") { FightGame.shared.open() }
        if !KickCommand.canSeeWindows {
            Button("Show Real Window Contents…") { KickCommand.allowSeeingWindows() }
        }
        Divider()
        Menu("Character") {
            ForEach(Figure.all.filter(\.isInstalled)) { figure in
                Toggle(figure.name, isOn: Binding(get: { wardrobe.figure == figure }, set: { _ in wardrobe.choose(figure) }))
            }
        }
        Menu("Outfit") {
            ForEach(wardrobe.figure.outfits + [wardrobe.custom]) { outfit in
                Toggle(outfit.name, isOn: Binding(get: { wardrobe.current.id == outfit.id }, set: { _ in wardrobe.wear(outfit) }))
            }
            if !wardrobe.figure.hasOwnBody {
                Divider()
                ForEach(Accessory.allCases) { accessory in
                    Toggle(accessory.name, isOn: Binding(get: { wardrobe.accessories.contains(accessory) }, set: { wardrobe.setWorn($0, accessory) }))
                }
            }
            Divider()
            Button("Surprise Me") { wardrobe.surprise() }
            Button("Open Wardrobe…") { WardrobeWindow.show() }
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
