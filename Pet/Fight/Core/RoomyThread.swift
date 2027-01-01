import Foundation

/// A thread with plenty of room on its stack.
///
/// Fighters are large plain values. A step of a match takes about 150 KB of stack, and around 700 KB in a build without
/// optimization, while the threads that SceneKit and Swift lend out have about 500 KB. So the steps are taken here.
nonisolated final class RoomyThread: @unchecked Sendable {
    private final class Desk: @unchecked Sendable {
        let wake = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        var work: (() -> Void)?
        var isOver = false
    }

    private static let room = 4 << 20
    private let desk = Desk()

    init() {
        let desk = desk, thread = Thread {
            while true {
                desk.wake.wait()
                if desk.isOver { return }
                autoreleasepool { desk.work?() }
                desk.work = nil
                desk.done.signal()
            }
        }
        thread.name = "pet.fight"
        thread.stackSize = Self.room
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit {
        desk.isOver = true
        desk.wake.signal()
    }

    /// Does this over there and waits for it. Only for one caller at a time.
    func run<Result>(_ body: () -> Result) -> Result {
        var result: Result?
        withoutActuallyEscaping(body) { body in
            desk.work = { result = body() }
            desk.wake.signal()
            desk.done.wait()
        }
        return result!
    }

    private static let places = DispatchSemaphore(value: max(ProcessInfo.processInfo.activeProcessorCount - 1, 2))

    /// For something longer that is done once. Never more of them at a time than there are processors for.
    static func result<Result: Sendable>(_ body: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                places.wait()
                let result = body()
                places.signal()
                continuation.resume(returning: result)
            }
            thread.stackSize = room
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
}
