import Foundation

/// The few settings the body needs. Values are read on SceneKit's render thread every frame,
/// so they are plain constants until there is a settings screen to change them.
nonisolated struct PetSettings: Sendable {
    static let shared = PetSettings()

    let movementSpeedMultiplier: Double = 1.0
    /// Seconds without activity before the pet walks to a corner and sits down.
    let sitIdleTimeoutSeconds: Double = 45.0
}
