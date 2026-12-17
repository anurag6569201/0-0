import Darwin
import Foundation
import os
import simd

/// Errors raised when decoding or binding a MuJoCo UDP PoseFrame stream.
public enum MuJoCoPacketError: Error, Equatable, Sendable {
    case emptyPayload
    case invalidMagic
    case unsupportedVersion(UInt16)
    case invalidBinaryLength(expected: Int, actual: Int)
    case invalidJSON(String)
    case invalidRootPositionCount(Int)
    case invalidQuaternionCount(Int)
    case invalidFootContactCount(Int)
    case nonFiniteValue
    case socketCreationFailed(Int32)
    case invalidBindAddress(String)
    case socketBindFailed(Int32)
}

/// Decoded 60 Hz SMPL-22 pose packet received from Phase 1 MuJoCo (`run_phase1_mujoco.py`).
public struct MuJoCoPosePacket: Sendable {
    public var sequence: UInt64?
    public var timestampSeconds: Double?
    public var pose: PoseFrame

    public init(sequence: UInt64? = nil, timestampSeconds: Double? = nil, pose: PoseFrame) {
        self.sequence = sequence
        self.timestampSeconds = timestampSeconds
        self.pose = pose
    }
}

/// Wire-format constants matching Phase 1 `run_phase1_mujoco.py --stream-udp 127.0.0.1:19870`.
public enum MuJoCoPacketCodec {
    /// 4-byte ASCII magic `"MCPF"` (MacCharacter PoseFrame).
    public static let binaryMagic: [UInt8] = [0x4D, 0x43, 0x50, 0x46]
    public static let binaryVersion: UInt16 = 1
    /// Exact little-endian payload size: `<4sHHQd3ff88f4f` = 408 bytes.
    public static let binaryPacketSize: Int = 408
    public static let jointCount: Int = 22

    /// Auto-detects JSON (`{...}`) vs compact 408-byte binary (`MCPF`) UDP packet and decodes to `MuJoCoPosePacket`.
    public static func decode(_ data: Data) throws -> MuJoCoPosePacket {
        guard !data.isEmpty else {
            throw MuJoCoPacketError.emptyPayload
        }

        if data.count >= 4,
           data[data.startIndex] == binaryMagic[0],
           data[data.startIndex + 1] == binaryMagic[1],
           data[data.startIndex + 2] == binaryMagic[2],
           data[data.startIndex + 3] == binaryMagic[3] {
            return try decodeBinary(data)
        }

        // Trim leading ASCII whitespace to detect JSON payload.
        if let firstNonWS = data.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }),
           firstNonWS == 0x7B /* '{' */ {
            return try decodeJSON(data)
        }

        throw MuJoCoPacketError.invalidMagic
    }

    /// Decodes the 408-byte little-endian binary packet (`<4sHHQd3ff88f4f`).
    public static func decodeBinary(_ data: Data) throws -> MuJoCoPosePacket {
        guard data.count == binaryPacketSize else {
            throw MuJoCoPacketError.invalidBinaryLength(expected: binaryPacketSize, actual: data.count)
        }

        return try data.withUnsafeBytes { raw in
            guard raw[0] == binaryMagic[0],
                  raw[1] == binaryMagic[1],
                  raw[2] == binaryMagic[2],
                  raw[3] == binaryMagic[3] else {
                throw MuJoCoPacketError.invalidMagic
            }

            let version = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt16.self))
            guard version == binaryVersion else {
                throw MuJoCoPacketError.unsupportedVersion(version)
            }
            // Bytes 6..<8: reserved flags (UInt16)
            let seq = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            let tsBits = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
            let timestamp = Double(bitPattern: tsBits)
            guard timestamp.isFinite else { throw MuJoCoPacketError.nonFiniteValue }

            @inline(__always)
            func readFloat(_ byteOffset: Int) throws -> Float {
                let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self))
                let val = Float(bitPattern: bits)
                guard val.isFinite else { throw MuJoCoPacketError.nonFiniteValue }
                return val
            }

            let rx = try readFloat(24)
            let ry = try readFloat(28)
            let rz = try readFloat(32)
            let rootYaw = try readFloat(36)

            var quats: [simd_quatf] = []
            quats.reserveCapacity(jointCount)
            var offset = 40
            for _ in 0..<jointCount {
                let qx = try readFloat(offset)
                let qy = try readFloat(offset + 4)
                let qz = try readFloat(offset + 8)
                let qw = try readFloat(offset + 12)
                offset += 16
                quats.append(normalizeSafeQuat(ix: qx, iy: qy, iz: qz, r: qw))
            }

            let c0 = try readFloat(392)
            let c1 = try readFloat(396)
            let c2 = try readFloat(400)
            let c3 = try readFloat(404)

            let pose = PoseFrame(
                rootPositionMeters: SIMD3<Float>(rx, ry, rz),
                rootYawRadians: rootYaw,
                smplQuaternions: quats,
                footContacts: SIMD4<Float>(c0, c1, c2, c3)
            )
            return MuJoCoPosePacket(sequence: seq, timestampSeconds: timestamp, pose: pose)
        }
    }

    /// Encodes a `MuJoCoPosePacket` into the exact 408-byte little-endian binary format (`<4sHHQd3ff88f4f`).
    public static func encodeBinary(_ packet: MuJoCoPosePacket) -> Data {
        var data = Data()
        data.reserveCapacity(binaryPacketSize)

        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        func appendFloat(_ value: Float) {
            appendLE(value.bitPattern)
        }

        data.append(contentsOf: binaryMagic)
        appendLE(binaryVersion)
        appendLE(UInt16(0)) // flags
        appendLE(packet.sequence ?? 0)
        appendLE((packet.timestampSeconds ?? 0.0).bitPattern)

        let p = packet.pose.rootPositionMeters
        appendFloat(p.x)
        appendFloat(p.y)
        appendFloat(p.z)
        appendFloat(packet.pose.rootYawRadians)

        for i in 0..<jointCount {
            let q = i < packet.pose.smplQuaternions.count
                ? packet.pose.smplQuaternions[i]
                : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            appendFloat(q.imag.x)
            appendFloat(q.imag.y)
            appendFloat(q.imag.z)
            appendFloat(q.real)
        }

        let c = packet.pose.footContacts
        appendFloat(c.x)
        appendFloat(c.y)
        appendFloat(c.z)
        appendFloat(c.w)

        return data
    }

    /// Decodes a UTF-8 JSON UDP PoseFrame packet (supports both `[[x,y,z,w] x 22]` and flat 88-float `smpl_quats_xyzw`).
    public static func decodeJSON(_ data: Data) throws -> MuJoCoPosePacket {
        let obj: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw MuJoCoPacketError.invalidJSON("Root JSON value must be an object")
            }
            obj = parsed
        } catch let err as MuJoCoPacketError {
            throw err
        } catch {
            throw MuJoCoPacketError.invalidJSON(error.localizedDescription)
        }

        // Optional sequence and timestamp
        let seq: UInt64?
        if let n = obj["seq"] as? NSNumber {
            let v = n.int64Value
            seq = v >= 0 ? UInt64(v) : nil
        } else {
            seq = nil
        }

        let timestamp: Double?
        if let n = obj["timestamp_s"] as? NSNumber {
            let d = n.doubleValue
            guard d.isFinite else { throw MuJoCoPacketError.nonFiniteValue }
            timestamp = d
        } else {
            timestamp = nil
        }

        guard let rootPosArr = (obj["root_pos_m"] as? [NSNumber]) else {
            throw MuJoCoPacketError.invalidJSON("Missing root_pos_m")
        }
        guard rootPosArr.count == 3 else {
            throw MuJoCoPacketError.invalidRootPositionCount(rootPosArr.count)
        }
        let rx = rootPosArr[0].floatValue
        let ry = rootPosArr[1].floatValue
        let rz = rootPosArr[2].floatValue
        guard rx.isFinite && ry.isFinite && rz.isFinite else {
            throw MuJoCoPacketError.nonFiniteValue
        }

        let rootYaw: Float
        if let yawNum = obj["root_yaw"] as? NSNumber {
            rootYaw = yawNum.floatValue
            guard rootYaw.isFinite else { throw MuJoCoPacketError.nonFiniteValue }
        } else {
            rootYaw = 0
        }

        // Accept either nested [[x,y,z,w] x 22] or flat [88 floats]
        var quats: [simd_quatf] = []
        quats.reserveCapacity(jointCount)
        if let nested = obj["smpl_quats_xyzw"] as? [[NSNumber]] {
            guard nested.count == jointCount else {
                throw MuJoCoPacketError.invalidQuaternionCount(nested.count)
            }
            for qArr in nested {
                guard qArr.count == 4 else {
                    throw MuJoCoPacketError.invalidJSON("Each quaternion in smpl_quats_xyzw must have 4 elements")
                }
                let qx = qArr[0].floatValue
                let qy = qArr[1].floatValue
                let qz = qArr[2].floatValue
                let qw = qArr[3].floatValue
                guard qx.isFinite && qy.isFinite && qz.isFinite && qw.isFinite else {
                    throw MuJoCoPacketError.nonFiniteValue
                }
                quats.append(normalizeSafeQuat(ix: qx, iy: qy, iz: qz, r: qw))
            }
        } else if let flat = obj["smpl_quats_xyzw"] as? [NSNumber] {
            guard flat.count == jointCount * 4 else {
                throw MuJoCoPacketError.invalidQuaternionCount(flat.count)
            }
            for j in 0..<jointCount {
                let b = j * 4
                let qx = flat[b].floatValue
                let qy = flat[b + 1].floatValue
                let qz = flat[b + 2].floatValue
                let qw = flat[b + 3].floatValue
                guard qx.isFinite && qy.isFinite && qz.isFinite && qw.isFinite else {
                    throw MuJoCoPacketError.nonFiniteValue
                }
                quats.append(normalizeSafeQuat(ix: qx, iy: qy, iz: qz, r: qw))
            }
        } else {
            throw MuJoCoPacketError.invalidJSON("Missing or malformed smpl_quats_xyzw")
        }

        let contacts: SIMD4<Float>
        if let cArr = obj["foot_contacts"] as? [NSNumber] {
            guard cArr.count == 4 else {
                throw MuJoCoPacketError.invalidFootContactCount(cArr.count)
            }
            let c0 = cArr[0].floatValue
            let c1 = cArr[1].floatValue
            let c2 = cArr[2].floatValue
            let c3 = cArr[3].floatValue
            guard c0.isFinite && c1.isFinite && c2.isFinite && c3.isFinite else {
                throw MuJoCoPacketError.nonFiniteValue
            }
            contacts = SIMD4<Float>(c0, c1, c2, c3)
        } else {
            contacts = SIMD4<Float>(1, 1, 1, 1)
        }

        let pose = PoseFrame(
            rootPositionMeters: SIMD3<Float>(rx, ry, rz),
            rootYawRadians: rootYaw,
            smplQuaternions: quats,
            footContacts: contacts
        )
        return MuJoCoPosePacket(sequence: seq, timestampSeconds: timestamp, pose: pose)
    }

    /// Encodes a `MuJoCoPosePacket` to UTF-8 JSON matching the Phase 1 wire schema.
    public static func encodeJSON(_ packet: MuJoCoPosePacket) throws -> Data {
        var dict: [String: Any] = [
            "root_pos_m": [
                packet.pose.rootPositionMeters.x,
                packet.pose.rootPositionMeters.y,
                packet.pose.rootPositionMeters.z,
            ],
            "root_yaw": packet.pose.rootYawRadians,
            "smpl_quats_xyzw": (0..<jointCount).map { i -> [Float] in
                let q = i < packet.pose.smplQuaternions.count
                    ? packet.pose.smplQuaternions[i]
                    : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                return [q.imag.x, q.imag.y, q.imag.z, q.real]
            },
            "foot_contacts": [
                packet.pose.footContacts.x,
                packet.pose.footContacts.y,
                packet.pose.footContacts.z,
                packet.pose.footContacts.w,
            ],
        ]
        if let seq = packet.sequence {
            dict["seq"] = seq
        }
        if let ts = packet.timestampSeconds {
            dict["timestamp_s"] = ts
        }
        return try JSONSerialization.data(withJSONObject: dict, options: [])
    }

    @inline(__always)
    private static func normalizeSafeQuat(ix: Float, iy: Float, iz: Float, r: Float) -> simd_quatf {
        let lenSq = ix * ix + iy * iy + iz * iz + r * r
        guard lenSq > 1e-12 else {
            return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        }
        return simd_normalize(simd_quatf(ix: ix, iy: iy, iz: iz, r: r))
    }
}

/// Real-time 60 Hz UDP `MotorBackend` that dresses Mushroom directly onto the live
/// Phase 1 MuJoCo SMPL physics body (`127.0.0.1:19870`), with smooth quaternion slerp
/// interpolation and automatic fallback to the last valid pose on packet drop.
public final class MuJoCoStreamBackend: MotorBackend, @unchecked Sendable {
    public struct Config: Sendable {
        public var host: String
        public var port: UInt16
        /// Exponential interpolation time constant in seconds (0 = snap immediately, ~0.02s = smooth 60 Hz).
        public var smoothingTimeConstant: Float
        /// Duration without incoming packets after which the stream is flagged stale while holding the last pose.
        public var dropTimeoutSeconds: Double
        /// Standing pelvis height used for initial neutral fallback pose before the first packet arrives.
        public var defaultPelvisHeight: Float
        /// When true, the first valid packet snaps directly instead of blending from neutral T-pose.
        public var snapOnFirstPacket: Bool
        /// Uses a C¹ critically-damped spring filter on position, yaw, and all 22 SMPL quaternions
        /// (eliminates 30->60 Hz micro-jitter with zero overshoot while keeping jumps/shoves crisp).
        public var useCriticallyDampedFilter: Bool

        public init(
            host: String = "127.0.0.1",
            port: UInt16 = 19870,
            smoothingTimeConstant: Float = 0.022,
            dropTimeoutSeconds: Double = 0.25,
            defaultPelvisHeight: Float = 0.95433,
            snapOnFirstPacket: Bool = true,
            useCriticallyDampedFilter: Bool = true
        ) {
            self.host = host
            self.port = port
            self.smoothingTimeConstant = smoothingTimeConstant
            self.dropTimeoutSeconds = dropTimeoutSeconds
            self.defaultPelvisHeight = defaultPelvisHeight
            self.snapOnFirstPacket = snapOnFirstPacket
            self.useCriticallyDampedFilter = useCriticallyDampedFilter
        }
    }

    public struct StreamStats: Sendable, Equatable {
        public var packetsReceived: UInt64
        public var packetsDropped: UInt64
        public var malformedPackets: UInt64
        public var lastSequence: UInt64?
        public var lastPacketAgeSeconds: Double?
        public var isStale: Bool
        public var isListening: Bool
        public var boundPort: UInt16
    }

    private struct State {
        var renderedPose: PoseFrame
        var targetPose: PoseFrame
        var rootPosVelocity: SIMD3<Float> = .zero
        var rootYawVelocity: Float = 0
        var jointAngVelocities: [SIMD3<Float>] = Array(repeating: .zero, count: 22)
        var hasReceivedFirstPacket: Bool = false
        var packetsReceived: UInt64 = 0
        var packetsDropped: UInt64 = 0
        var malformedPackets: UInt64 = 0
        var lastSequence: UInt64? = nil
        var lastPacketArrivalTime: CFAbsoluteTime? = nil
        var currentGoal: MotorGoal? = nil
        var isListening: Bool = false
        var boundPort: UInt16 = 0
    }

    public let config: Config
    private let stateLock: OSAllocatedUnfairLock<State>
    private let ioQueue = DispatchQueue(label: "com.maccharacter.mujoco-udp", qos: .userInteractive)

    // Protected by ioQueue / socketLock
    private let socketLock = NSLock()
    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead?

    public init(config: Config = Config(), autoStart: Bool = false) throws {
        self.config = config
        let neutral = PoseFrame.neutralTpose(pelvisHeight: config.defaultPelvisHeight)
        self.stateLock = OSAllocatedUnfairLock(initialState: State(
            renderedPose: neutral,
            targetPose: neutral
        ))
        if autoStart {
            try start()
        }
    }

    deinit {
        stop()
    }

    /// Starts listening for UDP packets on `config.host:config.port` (supports `port == 0` for ephemeral test port).
    public func start() throws {
        socketLock.lock()
        defer { socketLock.unlock() }
        if readSource != nil { return }

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            throw MuJoCoPacketError.socketCreationFailed(errno)
        }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))

        // Set non-blocking mode for DispatchSourceRead drain loop
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = config.port.bigEndian

        let ptonResult = config.host.withCString { cstr in
            inet_pton(AF_INET, cstr, &addr.sin_addr)
        }
        guard ptonResult == 1 else {
            Darwin.close(fd)
            throw MuJoCoPacketError.invalidBindAddress(config.host)
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw MuJoCoPacketError.socketBindFailed(err)
        }

        // Resolve actual bound port (critical when config.port == 0)
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        var actualPort = config.port
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &boundLen)
            }
        }
        if nameRes == 0 {
            actualPort = UInt16(bigEndian: boundAddr.sin_port)
        }
        let resolvedPort = actualPort

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.drainSocket(fd: fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }

        self.socketFD = fd
        self.readSource = source
        stateLock.withLock { st in
            st.isListening = true
            st.boundPort = resolvedPort
        }
        source.resume()
    }

    /// Stops listening and releases the UDP socket cleanly.
    public func stop() {
        socketLock.lock()
        let src = readSource
        readSource = nil
        socketFD = -1
        socketLock.unlock()

        src?.cancel()
        stateLock.withLock { st in
            st.isListening = false
            st.boundPort = 0
        }
    }

    /// The UDP port currently bound (useful when initialized with `port: 0`).
    public var boundPort: UInt16 {
        stateLock.withLock { $0.boundPort }
    }

    /// Current telemetry snapshot for stream health / packet-drop diagnostics.
    public var stats: StreamStats {
        let now = CFAbsoluteTimeGetCurrent()
        let timeout = config.dropTimeoutSeconds
        return stateLock.withLock { st in
            let age = st.lastPacketArrivalTime.map { max(0, now - $0) }
            let stale: Bool
            if let age {
                stale = age > timeout
            } else {
                stale = true
            }
            return StreamStats(
                packetsReceived: st.packetsReceived,
                packetsDropped: st.packetsDropped,
                malformedPackets: st.malformedPackets,
                lastSequence: st.lastSequence,
                lastPacketAgeSeconds: age,
                isStale: stale,
                isListening: st.isListening,
                boundPort: st.boundPort
            )
        }
    }

    /// Most recent `MotorGoal` passed to `setGoal(_:)`.
    public var currentGoal: MotorGoal? {
        stateLock.withLock { $0.currentGoal }
    }

    public func setGoal(_ goal: MotorGoal) {
        stateLock.withLock { st in
            st.currentGoal = goal
        }
    }

    /// Decodes and ingests a raw UDP datagram payload (also callable directly in deterministic unit tests).
    public func ingestPacketData(_ data: Data, arrivalTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) throws {
        let packet: MuJoCoPosePacket
        do {
            packet = try MuJoCoPacketCodec.decode(data)
        } catch {
            stateLock.withLock { st in
                st.malformedPackets += 1
            }
            throw error
        }
        ingestDecodedPacket(packet, arrivalTime: arrivalTime)
    }

    /// Ingests an already decoded `MuJoCoPosePacket` with sequence ordering & drop accounting.
    public func ingestDecodedPacket(
        _ packet: MuJoCoPosePacket,
        arrivalTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) {
        let timeout = config.dropTimeoutSeconds
        let snapFirst = config.snapOnFirstPacket

        stateLock.withLock { st in
            if let seq = packet.sequence, let prevSeq = st.lastSequence {
                let age = st.lastPacketArrivalTime.map { arrivalTime - $0 } ?? .infinity
                let looksLikeRestart = (seq == 0) || (age > timeout && seq < prevSeq)
                if !looksLikeRestart {
                    if seq <= prevSeq {
                        // Drop duplicate or out-of-order older packet
                        return
                    }
                    if seq > prevSeq + 1 {
                        st.packetsDropped += (seq - prevSeq - 1)
                    }
                }
                st.lastSequence = seq
            } else if let seq = packet.sequence {
                st.lastSequence = seq
            }

            st.packetsReceived += 1
            st.lastPacketArrivalTime = arrivalTime
            st.targetPose = packet.pose

            if !st.hasReceivedFirstPacket {
                st.hasReceivedFirstPacket = true
                if snapFirst {
                    st.renderedPose = packet.pose
                    st.rootPosVelocity = .zero
                    st.rootYawVelocity = 0
                    st.jointAngVelocities = Array(repeating: .zero, count: MuJoCoPacketCodec.jointCount)
                }
            }
        }
    }

    /// Advances interpolation at 60 Hz and returns the smoothed `PoseFrame`.
    /// On packet drops or stream silence, smoothly converges to and holds the last valid pose.
    public func step(deltaTime dt: Float) -> PoseFrame {
        let safeDt = max(0, min(dt, 0.25))
        let tau = config.smoothingTimeConstant
        let criticallyDamped = config.useCriticallyDampedFilter

        return stateLock.withLock { st in
            guard st.hasReceivedFirstPacket else {
                return st.renderedPose
            }
            if tau <= 1e-5 || safeDt <= 0 {
                st.renderedPose = st.targetPose
                st.rootPosVelocity = .zero
                st.rootYawVelocity = 0
                st.jointAngVelocities = Array(repeating: .zero, count: MuJoCoPacketCodec.jointCount)
                return st.renderedPose
            }

            if criticallyDamped {
                let omega = 2.0 / tau

                let (nextPos, nextPosVel) = Self.criticallyDampedStep(
                    current: st.renderedPose.rootPositionMeters,
                    velocity: st.rootPosVelocity,
                    target: st.targetPose.rootPositionMeters,
                    omega: omega,
                    dt: safeDt
                )
                st.rootPosVelocity = nextPosVel

                // Yaw wrapped into shortest arc
                let yawErr = Self.wrapAngleRadians(st.renderedPose.rootYawRadians - st.targetPose.rootYawRadians)
                let (nextYawErr, nextYawVel) = Self.criticallyDampedScalarStep(
                    delta: yawErr,
                    velocity: st.rootYawVelocity,
                    omega: omega,
                    dt: safeDt
                )
                st.rootYawVelocity = nextYawVel
                let nextYaw = Self.wrapAngleRadians(st.targetPose.rootYawRadians + nextYawErr)

                // Foot contacts smooth lightly with 1st-order exponential
                let contactAlpha = min(1.0, max(0.0, 1.0 - exp(-safeDt / max(0.012, tau * 0.6))))
                let nextContacts = simd_mix(
                    st.renderedPose.footContacts,
                    st.targetPose.footContacts,
                    SIMD4<Float>(repeating: contactAlpha)
                )

                // Critically-damped SO(3) tangent-space spring for all 22 SMPL joints
                let count = min(st.renderedPose.smplQuaternions.count, st.targetPose.smplQuaternions.count)
                if st.jointAngVelocities.count < count {
                    st.jointAngVelocities = Array(repeating: .zero, count: count)
                }
                var nextQuats: [simd_quatf] = []
                nextQuats.reserveCapacity(count)
                for i in 0..<count {
                    let qCur = st.renderedPose.smplQuaternions[i]
                    let qDst = st.targetPose.smplQuaternions[i]
                    let rotVec = Self.quaternionErrorRotVec(from: qCur, to: qDst)

                    let (nextRotVec, nextAngVel) = Self.criticallyDampedStep(
                        current: rotVec,
                        velocity: st.jointAngVelocities[i],
                        target: .zero,
                        omega: omega,
                        dt: safeDt
                    )
                    st.jointAngVelocities[i] = nextAngVel
                    let nextQ = simd_normalize(Self.quatFromRotVec(nextRotVec) * qDst)
                    nextQuats.append(nextQ)
                }

                st.renderedPose = PoseFrame(
                    rootPositionMeters: nextPos,
                    rootYawRadians: nextYaw,
                    smplQuaternions: nextQuats,
                    footContacts: nextContacts
                )
                return st.renderedPose
            } else {
                let alpha = min(1.0, max(0.0, 1.0 - exp(-safeDt / tau)))
                st.renderedPose = Self.interpolatePose(from: st.renderedPose, to: st.targetPose, t: alpha)
                return st.renderedPose
            }
        }
    }

    @inline(__always)
    private static func criticallyDampedStep(
        current: SIMD3<Float>,
        velocity: SIMD3<Float>,
        target: SIMD3<Float>,
        omega: Float,
        dt: Float
    ) -> (SIMD3<Float>, SIMD3<Float>) {
        let d = current - target
        let e = exp(-omega * dt)
        let temp = (velocity + omega * d) * dt
        let nextVal = target + (d + temp) * e
        let nextVel = (velocity - omega * temp) * e
        return (nextVal, nextVel)
    }

    @inline(__always)
    private static func criticallyDampedScalarStep(
        delta: Float,
        velocity: Float,
        omega: Float,
        dt: Float
    ) -> (Float, Float) {
        let e = exp(-omega * dt)
        let temp = (velocity + omega * delta) * dt
        let nextDelta = (delta + temp) * e
        let nextVel = (velocity - omega * temp) * e
        return (nextDelta, nextVel)
    }

    /// Returns axis-angle vector `v` such that `exp(v) * target == current` (shortest arc).
    @inline(__always)
    private static func quaternionErrorRotVec(from current: simd_quatf, to target: simd_quatf) -> SIMD3<Float> {
        var qErr = current * target.inverse
        if qErr.real < 0 {
            qErr = simd_quatf(vector: -qErr.vector)
        }
        let imag = qErr.imag
        let sinHalf = simd_length(imag)
        guard sinHalf > 1e-6 else {
            return 2.0 * imag
        }
        let halfAngle = atan2(sinHalf, min(1.0, max(-1.0, qErr.real)))
        return (2.0 * halfAngle / sinHalf) * imag
    }

    @inline(__always)
    private static func quatFromRotVec(_ v: SIMD3<Float>) -> simd_quatf {
        let angle = simd_length(v)
        guard angle > 1e-6 else {
            return simd_normalize(simd_quatf(ix: 0.5 * v.x, iy: 0.5 * v.y, iz: 0.5 * v.z, r: 1.0))
        }
        let half = 0.5 * angle
        let s = sin(half) / angle
        return simd_normalize(simd_quatf(ix: v.x * s, iy: v.y * s, iz: v.z * s, r: cos(half)))
    }

    private func drainSocket(fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let received = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, 0)
            }
            if received > 0 {
                let data = Data(bytes: buffer, count: received)
                _ = try? ingestPacketData(data)
            } else {
                break
            }
        }
    }

    /// Shortest-path interpolation between two SMPL-22 `PoseFrame`s.
    public static func interpolatePose(from a: PoseFrame, to b: PoseFrame, t: Float) -> PoseFrame {
        let clampedT = min(1.0, max(0.0, t))
        if clampedT >= 0.9999 {
            return b
        }
        if clampedT <= 0.0001 {
            return a
        }

        let pos = simd_mix(a.rootPositionMeters, b.rootPositionMeters, SIMD3<Float>(repeating: clampedT))
        let yawDelta = wrapAngleRadians(b.rootYawRadians - a.rootYawRadians)
        let yaw = wrapAngleRadians(a.rootYawRadians + yawDelta * clampedT)
        let contacts = simd_mix(a.footContacts, b.footContacts, SIMD4<Float>(repeating: clampedT))

        let count = min(a.smplQuaternions.count, b.smplQuaternions.count)
        var quats: [simd_quatf] = []
        quats.reserveCapacity(count)
        for i in 0..<count {
            quats.append(slerpShortest(a.smplQuaternions[i], b.smplQuaternions[i], t: clampedT))
        }

        return PoseFrame(
            rootPositionMeters: pos,
            rootYawRadians: yaw,
            smplQuaternions: quats,
            footContacts: contacts
        )
    }

    @inline(__always)
    private static func slerpShortest(_ q0: simd_quatf, _ q1: simd_quatf, t: Float) -> simd_quatf {
        var target = q1
        if simd_dot(q0.vector, target.vector) < 0 {
            target = simd_quatf(vector: -target.vector)
        }
        return simd_normalize(simd_slerp(q0, target, t))
    }

    @inline(__always)
    private static func wrapAngleRadians(_ angle: Float) -> Float {
        var a = angle.truncatingRemainder(dividingBy: 2.0 * .pi)
        if a > .pi { a -= 2.0 * .pi }
        if a < -.pi { a += 2.0 * .pi }
        return a
    }
}
