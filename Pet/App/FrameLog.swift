#if DEBUG
import Foundation

/// Records how evenly frames arrive, to find stutters. Used by `--timing`.
nonisolated final class FrameLog: @unchecked Sendable {
    static let shared = FrameLog()
    private let lock = NSLock()
    private var frames: [(at: Double, work: Double)] = []
    private var marks: [(at: Double, name: String)] = []
    var isOn = false

    func add(at time: Double, work: Double) {
        guard isOn else { return }
        lock.withLock { frames.append((time, work)) }
    }

    func mark(_ name: String, at time: Double) {
        guard isOn else { return }
        lock.withLock { marks.append((time, name)) }
    }

    func report() -> String {
        lock.withLock {
            guard let start = frames.first?.at, frames.count > 2 else { return "no frames" }
            let gaps = zip(frames, frames.dropFirst()).map { (at: $0.at - start, gap: $1.at - $0.at, work: $0.work) }
            let sorted = gaps.map(\.gap).sorted()
            func ms(_ value: Double) -> String { String(format: "%.1f", value * 1000) }
            var lines = ["frames \(frames.count), typical gap \(ms(sorted[sorted.count / 2])) ms, 99% under \(ms(sorted[sorted.count * 99 / 100])) ms, worst \(ms(sorted.last!)) ms, dropped (>25 ms) \(gaps.filter { $0.gap > 0.025 }.count)"]
            lines += gaps.filter { $0.gap > 0.025 }.prefix(20).map { "  stutter at \(String(format: "%.2f", $0.at))s: \(ms($0.gap)) ms, of which our code \(ms($0.work)) ms" }
            lines += marks.map { "  \($0.name) at \(String(format: "%.2f", $0.at - start))s" }
            return lines.joined(separator: "\n")
        }
    }
}
#endif
