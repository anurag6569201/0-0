import SceneKit
import SwiftUI

/// Shows the replay over and over.
struct ReplayView: View {
    let memory: FightMemory
    @State private var player: ReplayPlayer?

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.08, blue: 0.1)
            if let player { ReplayScreen(player: player) } else { ProgressView() }
        }
        .task {
            let memory = memory
            let bodies = await Task.detached(priority: .userInitiated) { zip(memory.figures, memory.outfits).compactMap { FighterFigure($0, outfit: $1) } }.value
            if bodies.count == 2, memory.frames.count > 60 { player = ReplayPlayer(ReplayStage(memory, figures: bodies)) }
        }
    }
}

final class ReplayPlayer: NSObject, SCNSceneRendererDelegate {
    let stage: ReplayStage
    private var start: TimeInterval = 0
    private var round = 0

    init(_ stage: ReplayStage) {
        self.stage = stage
        super.init()
        stage.show(at: 0)
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        if start == 0 { start = time }
        if time - start > ReplayStage.length + 0.5 { start = time; round += 1 }
        stage.show(at: min(time - start, ReplayStage.length), round: round)
    }
}

private struct ReplayScreen: NSViewRepresentable {
    let player: ReplayPlayer

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = player.stage.scene
        view.pointOfView = player.stage.camera
        view.delegate = player
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = true
        view.isPlaying = true
        view.loops = true
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {}

    static func dismantleNSView(_ view: SCNView, coordinator: ()) {
        view.delegate = nil
        view.rendersContinuously = false
        view.isPlaying = false
    }
}
