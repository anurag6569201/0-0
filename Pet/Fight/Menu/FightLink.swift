import CryptoKit
import Foundation
import Network

/// The line between two Macs that fight each other. They find each other on the same network, or directly by Wi-Fi, with a room
/// code. The code is also the key: whoever does not know it can neither join nor listen in.
///
/// What travels: characters, outfits, the five chosen apps, and buttons. Nothing else.
nonisolated final class FightLink: @unchecked Sendable {
    /// Everything that is said, apart from buttons.
    enum Word: Codable, Sendable {
        case hello(Hello)
        /// Which app is taken away from the other side.
        case ban(Int?)
        /// Everything is loaded, and the fight can begin.
        case ready
        /// `game` counts the matches. The last one goes on behind the result, so what it says must not be taken for the next one.
        case check(game: Int, tick: Int, UInt64)
        case again
        case bye
    }

    struct Hello: Codable, Sendable {
        /// Both need the same version of the game, and have to come to the same results.
        var version: String
        var probe: UInt64
        var corner: FightSetup.Corner
        /// The host decides.
        var rules: Match.Rules
        var hasApps: Bool
        var hasBans: Bool
    }

    enum State: Equatable, Sendable { case closed, waiting, searching, connected, failed(String) }

    static let service = "_dockfight._tcp"
    /// No letters that look like others.
    private static let letters = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    static func newCode() -> String { String((0..<5).map { _ in letters.randomElement()! }) }

    private let queue = DispatchQueue(label: "pet.fight-link", qos: .userInteractive)
    private let lock = NSLock()
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var inbox: [(game: UInt8, tick: Int, buttons: Buttons, lead: Int)] = []
    private var buffer = Data()
    private var isOver = false
    /// Both are called on the main thread.
    var onState: (@MainActor (State) -> Void)?
    var onWord: (@MainActor (Word) -> Void)?

    // MARK: Getting together

    private static func parameters(_ code: String) -> NWParameters {
        let tcp = NWProtocolTCP.Options(), tls = NWProtocolTLS.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        // The room code makes the key, so a stranger on the same network gets nowhere.
        let key = SymmetricKey(data: SHA256.hash(data: Data("Dock Fight \(code.uppercased())".utf8))), proof = HMAC<SHA256>.authenticationCode(for: Data("dock-fight".utf8), using: key)
        let secret = proof.withUnsafeBytes { DispatchData(bytes: $0) }, name = Data("dock-fight".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, secret as __DispatchData, name as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        parameters.serviceClass = .interactiveVideo
        return parameters
    }

    /// Opens a room and waits for the friend.
    func host(_ code: String) {
        do {
            let listener = try NWListener(using: Self.parameters(code))
            listener.service = NWListener.Service(name: Self.name(code), type: Self.service)
            listener.newConnectionLimit = 4
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return connection.cancel() }
                self.lock.withLock { self.connection == nil } ? self.use(connection) : connection.cancel()
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state { self?.fail("The room could not be opened. \(error.localizedDescription)") }
                if case .waiting = state { self?.fail("The room could not be opened. Check that Pet may use the local network in System Settings, under Privacy & Security.") }
            }
            lock.withLock { self.listener = listener }
            listener.start(queue: queue)
            tell(.waiting)
        } catch { fail("The room could not be opened. \(error.localizedDescription)") }
    }

    /// Looks for a room and goes in.
    func join(_ code: String) {
        let browsing = NWParameters()
        browsing.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: Self.service, domain: nil), using: browsing)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.lock.withLock({ self.connection == nil }) else { return }
            for result in results { if case .service(let name, _, _, _) = result.endpoint, name == Self.name(code) { self.use(NWConnection(to: result.endpoint, using: Self.parameters(code))); return } }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .waiting = state { self?.fail("Pet may not look around on the local network. Allow it in System Settings, under Privacy & Security.") }
        }
        lock.withLock { self.browser = browser }
        browser.start(queue: queue)
        tell(.searching)
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.lock.withLock({ self.connection == nil && !self.isOver }) else { return }
            self.fail("No room with that code nearby. Both Macs need the same network, or Wi-Fi turned on.")
        }
    }

    /// The name others can see does not give the code away.
    private static func name(_ code: String) -> String { "room-" + SHA256.hash(data: Data("room \(code.uppercased())".utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }

    private func use(_ connection: NWConnection) {
        lock.withLock { self.connection = connection }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.withLock { self.listener?.cancel(); self.browser?.cancel(); self.listener = nil; self.browser = nil }
                self.tell(.connected)
                self.receive()
            case .failed, .waiting:
                // With the wrong code the two cannot agree on a key.
                self.fail("The connection broke off.")
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func tell(_ state: State) { DispatchQueue.main.async { [weak self] in self?.onState?(state) } }

    private func fail(_ reason: String) {
        guard lock.withLock({ if isOver { return false }; isOver = true; return true }) else { return }
        shut()
        tell(.failed(reason))
    }

    /// Says goodbye and hangs up.
    func close() {
        guard lock.withLock({ if isOver { return false }; isOver = true; return true }) else { return }
        say(.bye)
        queue.asyncAfter(deadline: .now() + 0.2) { [self] in shut() }
    }

    private func shut() {
        lock.withLock {
            listener?.cancel(); browser?.cancel(); connection?.cancel()
            (listener, browser, connection) = (nil, nil, nil)
        }
    }

    // MARK: Talking

    // A message is its length in two bytes, one byte for its kind, and what it says.
    private func send(_ kind: UInt8, _ body: Data) {
        guard body.count < 60_000, let connection = lock.withLock({ self.connection }) else { return }
        var data = Data([UInt8(body.count >> 8), UInt8(body.count & 255), kind])
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func say(_ word: Word) { if let data = try? JSONEncoder().encode(word) { send(1, data) } }

    func send(_ tick: Int, _ buttons: Buttons, lead: Int, game: Int) {
        send(0, withUnsafeBytes(of: UInt32(truncatingIfNeeded: tick).bigEndian) { Data($0) } + [UInt8(buttons.rawValue >> 8), UInt8(buttons.rawValue & 255), UInt8(clamping: lead), UInt8(truncatingIfNeeded: game)])
    }

    /// The buttons that have come for this match since the last time.
    func takeButtons(of game: Int) -> [(tick: Int, buttons: Buttons, lead: Int)] {
        lock.withLock {
            guard !inbox.isEmpty else { return [] }
            let number = UInt8(truncatingIfNeeded: game), mine = inbox.filter { $0.game == number }
            inbox.removeAll { $0.game == number || $0.game == number &- 1 }
            return mine.map { ($0.tick, $0.buttons, $0.lead) }
        }
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isDone, error in
            guard let self else { return }
            if let data { self.buffer.append(data); self.unpack() }
            if isDone || error != nil { self.fail("Your friend has left.") } else { self.receive() }
        }
    }

    private func unpack() {
        while buffer.count >= 3 {
            let bytes = [UInt8](buffer.prefix(3)), length = Int(bytes[0]) << 8 | Int(bytes[1])
            guard buffer.count >= 3 + length else { return }
            let body = Data(buffer.dropFirst(3).prefix(length))
            buffer = Data(buffer.dropFirst(3 + length))
            if bytes[2] == 0, body.count == 8 {
                let tick = body.prefix(4).reduce(0) { $0 << 8 | Int($1) }, buttons = Buttons(rawValue: UInt16(body[body.startIndex + 4]) << 8 | UInt16(body[body.startIndex + 5]))
                lock.withLock { if inbox.count < 2000 { inbox.append((body[body.startIndex + 7], tick, buttons, Int(body[body.startIndex + 6]))) } }
            } else if bytes[2] == 1, let word = try? JSONDecoder().decode(Word.self, from: body) {
                DispatchQueue.main.async { [weak self] in self?.onWord?(word) }
            }
        }
    }
}
