import CryptoKit
import Foundation

// The other end of the WireGuard app's tunnel, inside Strata. iOS doesn't let an app reach the iPhone's own services
// directly. WireGuard sends what goes to 10.7.0.1 here (127.0.0.1), and this sends it back with sender and receiver
// swapped, so that it arrives as if another device had sent it. SideStore's em_proxy had the idea; this is a separate
// implementation of the WireGuard protocol (https://www.wireguard.com/protocol/) on CryptoKit, with keys made on each iPhone.

// MARK: - Settings

/// The keys and addresses both ends share. Kept in the app group, because the JIT helper needs them too.
struct StrataLoopbackKeys {
    /// Not WireGuard's usual 51820, which SideStore's own tunnel uses.
    static let port: UInt16 = 51830, appPort: UInt16 = 51831
    private static let ownKey = "StrataWireGuardOwnKey", appKey = "StrataWireGuardAppKey"
    let own: Curve25519.KeyAgreement.PrivateKey, app: Curve25519.KeyAgreement.PrivateKey

    static func load(_ defaults: UserDefaults) -> StrataLoopbackKeys? {
        guard let own = defaults.data(forKey: ownKey).flatMap({ try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }),
              let app = defaults.data(forKey: appKey).flatMap({ try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }) else { return nil }
        return StrataLoopbackKeys(own: own, app: app)
    }
    /// Keeps existing keys, so that a tunnel that was added before goes on working.
    static func loadOrMake(_ defaults: UserDefaults) -> StrataLoopbackKeys {
        if let keys = load(defaults) { return keys }
        let keys = StrataLoopbackKeys(own: .init(), app: .init())
        defaults.set(keys.own.rawRepresentation, forKey: ownKey); defaults.set(keys.app.rawRepresentation, forKey: appKey)
        return keys
    }
    /// The file for the WireGuard app. Only 10.7.0.x goes through the tunnel and there is no DNS entry, so the internet
    /// is not affected while it is on. The fixed ListenPort lets Strata greet WireGuard instead of waiting for it.
    var configuration: String {
        """
        [Interface]
        PrivateKey = \(app.rawRepresentation.base64EncodedString())
        ListenPort = \(Self.appPort)
        Address = 10.7.0.10/24

        [Peer]
        PublicKey = \(own.publicKey.rawRepresentation.base64EncodedString())
        AllowedIPs = 10.7.0.0/24
        Endpoint = 127.0.0.1:\(Self.port)

        """
    }
}

// MARK: - Socket

/// Listens on 127.0.0.1 while something needs the tunnel. Strata and its JIT helper can both start one: whoever has the
/// port does the work, the other one waits for it to become free.
final class StrataLoopback: @unchecked Sendable {
    static let shared = StrataLoopback()
    static let choiceKey = "StrataVPNApp"
    private let lock = NSLock()
    private var run = 0
    private var active = false
    private var greetUntil = Date.distantPast
    private var lastHeard = Date.distantPast

    /// WireGuard was heard from lately, so the tunnel is on and has the right keys.
    var connected: Bool { lock.lock(); defer { lock.unlock() }; return active && lastHeard.timeIntervalSinceNow > -150 }
    var running: Bool { lock.lock(); defer { lock.unlock() }; return active }

    /// Does nothing unless WireGuard is used. Calling it again greets WireGuard again if it hasn't answered.
    func start(_ defaults: UserDefaults?) {
        guard let defaults, defaults.string(forKey: Self.choiceKey) == "WireGuard", let keys = StrataLoopbackKeys.load(defaults) else { return }
        start(keys: keys)
    }
    func start(keys: StrataLoopbackKeys, port: UInt16 = StrataLoopbackKeys.port, appPort: UInt16 = StrataLoopbackKeys.appPort) {
        lock.lock(); defer { lock.unlock() }
        greetUntil = Date().addingTimeInterval(20)
        guard !active else { return }
        active = true; run += 1; lastHeard = .distantPast
        let current = run
        let thread = Thread { [self] in serve(current, StrataWireGuardPeer(own: keys.own, other: keys.app.publicKey), port, appPort) }
        thread.name = "Strata.WireGuard"; thread.qualityOfService = .userInitiated
        thread.start()
    }
    func stop() { lock.lock(); active = false; run += 1; lock.unlock() }

    private func continues(_ id: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return active && run == id }
    private func heard() { lock.lock(); lastHeard = Date(); lock.unlock() }
    private var greeting: Bool { lock.lock(); defer { lock.unlock() }; return greetUntil > Date() }

    private static func local(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian; address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        return address
    }
    private static func open(_ port: UInt16) -> Int32? {
        let handle = socket(AF_INET, SOCK_DGRAM, 0)
        guard handle >= 0 else { return nil }
        var size: Int32 = 1 << 20, wait = timeval(tv_sec: 0, tv_usec: 200_000), address = local(port)
        setsockopt(handle, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(handle, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { close(handle); return nil }
        return handle
    }
    private func serve(_ id: Int, _ peer: StrataWireGuardPeer, _ port: UInt16, _ appPort: UInt16) {
        var handle: Int32 = -1, app = Self.local(appPort), greeted = Date.distantPast
        var buffer = [UInt8](repeating: 0, count: 65536)
        defer { if handle >= 0 { close(handle) } }
        func send(_ packet: Data) {
            _ = packet.withUnsafeBytes { bytes in withUnsafePointer(to: &app) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(handle, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } }
        }
        while continues(id) {
            if handle < 0 {
                guard let opened = Self.open(port) else { Thread.sleep(forTimeInterval: 0.3); continue }
                handle = opened; greeted = .distantPast
            }
            // WireGuard only starts talking when it has something to send, and waits up to 15 seconds when this end was
            // replaced (Strata was closed, or the JIT helper takes over). Greeting it first avoids that.
            if greeting, peer.needsGreeting, Date().timeIntervalSince(greeted) > 0.7 { greeted = Date(); if let hello = peer.greeting() { send(hello) } }
            var sender = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(handle, &buffer, buffer.count, 0, $0, &length) } }
            if count < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR || errno == ECONNREFUSED { continue }
                close(handle); handle = -1   // iOS takes sockets from suspended apps
                continue
            }
            guard count > 0 else { continue }
            let known = autoreleasepool { () -> Bool in
                guard let answers = peer.receive(Data(bytes: buffer, count: count)) else { return false }
                app = sender
                answers.forEach(send)
                return true
            }
            if known { heard() }
        }
    }
}

// MARK: - Protocol

/// One end of a WireGuard connection. It can start the handshake and answer it, and returns every IPv4 packet to its sender.
final class StrataWireGuardPeer {
    typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey
    typealias PublicKey = Curve25519.KeyAgreement.PublicKey
    private struct Session {
        let ownIndex: UInt32, otherIndex: UInt32, sending: SymmetricKey, receiving: SymmetricKey, started = Date(), initiator: Bool
        var sent: UInt64 = 0, received: UInt64?
    }
    private struct Pending { let index: UInt32, key: PrivateKey, chain: Data, hash: Data }
    private static let chain0 = StrataBlake2s.hash(Data("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8))
    private static let hash0 = StrataBlake2s.hash(chain0 + Data("WireGuard v1 zx2c4 Jason@zx2c4.com".utf8))
    private let own: PrivateKey, other: PublicKey, ownPublic: Data, otherPublic: Data, shared: Data
    private var sessions = [Session]()   // the newest first
    private var pending: Pending?
    private var lastTimestamp = Data()
    /// What is done with a decrypted packet; the default sends it back.
    var handle: (Data) -> Data? = StrataWireGuardPeer.returned

    init(own: PrivateKey, other: PublicKey, shared: Data = Data(count: 32)) {
        self.own = own; self.other = other; self.shared = shared
        ownPublic = own.publicKey.rawRepresentation; otherPublic = other.rawRepresentation
    }
    /// No connection yet, or one that this end has to renew.
    var needsGreeting: Bool { sessions.first.map { $0.started.timeIntervalSinceNow < -120 } ?? true }

    static func returned(_ packet: Data) -> Data? {
        guard packet.count >= 20, packet[packet.startIndex] >> 4 == 4 else { return nil }
        var bytes = [UInt8](packet)
        for i in 12..<16 { bytes.swapAt(i, i + 4) }   // the checksums stay right: they add both addresses
        return Data(bytes)
    }

    // Handshake, first message

    func greeting() -> Data? {
        let key = PrivateKey(), index = UInt32.random(in: 1...UInt32.max), ephemeral = key.publicKey.rawRepresentation
        var chain = Self.chain0, hash = StrataBlake2s.hash(Self.hash0 + otherPublic)
        chain = Self.derive(chain, ephemeral, 1)[0]
        hash = StrataBlake2s.hash(hash + ephemeral)
        guard let first = Self.agree(key, other), let second = Self.agree(own, other) else { return nil }
        var keys = Self.derive(chain, first, 2); chain = keys[0]
        guard let identity = Self.seal(ownPublic, keys[1], 0, hash) else { return nil }
        hash = StrataBlake2s.hash(hash + identity)
        keys = Self.derive(chain, second, 2); chain = keys[0]
        guard let time = Self.seal(Self.timestamp(), keys[1], 0, hash) else { return nil }
        hash = StrataBlake2s.hash(hash + time)
        pending = Pending(index: index, key: key, chain: chain, hash: hash)
        return finish(Data([1, 0, 0, 0]) + Self.bytes(index) + ephemeral + identity + time)
    }
    private func answer(_ message: Data) -> Data? {
        guard message.count == 148, checked(message) else { return nil }
        let otherIndex = Self.number(message[4..<8]), ephemeral = Data(message[8..<40])
        guard let theirs = try? PublicKey(rawRepresentation: ephemeral) else { return nil }
        var chain = Self.derive(Self.chain0, ephemeral, 1)[0], hash = StrataBlake2s.hash(StrataBlake2s.hash(Self.hash0 + ownPublic) + ephemeral)
        guard let first = Self.agree(own, theirs), let second = Self.agree(own, other) else { return nil }
        var keys = Self.derive(chain, first, 2); chain = keys[0]
        guard Self.open(Data(message[40..<88]), keys[1], 0, hash) == otherPublic else { return nil }
        hash = StrataBlake2s.hash(hash + message[40..<88])
        keys = Self.derive(chain, second, 2); chain = keys[0]
        guard let time = Self.open(Data(message[88..<116]), keys[1], 0, hash), lastTimestamp.isEmpty || lastTimestamp.lexicographicallyPrecedes(time) else { return nil }
        lastTimestamp = time
        hash = StrataBlake2s.hash(hash + message[88..<116])
        // Second message
        let key = PrivateKey(), index = UInt32.random(in: 1...UInt32.max), mine = key.publicKey.rawRepresentation
        chain = Self.derive(chain, mine, 1)[0]
        hash = StrataBlake2s.hash(hash + mine)
        guard let third = Self.agree(key, theirs), let fourth = Self.agree(key, other) else { return nil }
        chain = Self.derive(chain, third, 1)[0]
        chain = Self.derive(chain, fourth, 1)[0]
        keys = Self.derive(chain, shared, 3); chain = keys[0]
        hash = StrataBlake2s.hash(hash + keys[1])
        guard let empty = Self.seal(Data(), keys[2], 0, hash) else { return nil }
        let transport = Self.derive(chain, Data(), 2)
        add(Session(ownIndex: index, otherIndex: otherIndex, sending: SymmetricKey(data: transport[1]), receiving: SymmetricKey(data: transport[0]), initiator: false))
        return finish(Data([2, 0, 0, 0]) + Self.bytes(index) + Self.bytes(otherIndex) + mine + empty)
    }
    private func accept(_ message: Data) -> Bool {
        guard message.count == 92, checked(message), let pending, Self.number(message[8..<12]) == pending.index else { return false }
        let ephemeral = Data(message[12..<44])
        guard let theirs = try? PublicKey(rawRepresentation: ephemeral), let third = Self.agree(pending.key, theirs), let fourth = Self.agree(own, theirs) else { return false }
        var chain = Self.derive(pending.chain, ephemeral, 1)[0], hash = StrataBlake2s.hash(pending.hash + ephemeral)
        chain = Self.derive(chain, third, 1)[0]
        chain = Self.derive(chain, fourth, 1)[0]
        let keys = Self.derive(chain, shared, 3); chain = keys[0]
        hash = StrataBlake2s.hash(hash + keys[1])
        guard Self.open(Data(message[44..<60]), keys[2], 0, hash) != nil else { return false }
        let transport = Self.derive(chain, Data(), 2)
        self.pending = nil
        add(Session(ownIndex: pending.index, otherIndex: Self.number(message[4..<8]), sending: SymmetricKey(data: transport[0]), receiving: SymmetricKey(data: transport[1]), initiator: true))
        return true
    }
    private func add(_ session: Session) { sessions.insert(session, at: 0); if sessions.count > 3 { sessions.removeLast() } }

    // Packets

    /// nil when the packet isn't from the other end; otherwise what has to be sent back.
    func receive(_ message: Data) -> [Data]? {
        guard message.count >= 32, message[1] == 0, message[2] == 0, message[3] == 0 else { return nil }
        switch message[0] {
        case 1: return answer(message).map { [$0] }
        case 2: return accept(message) ? [send(Data())].compactMap { $0 } : nil   // WireGuard waits for a packet before it uses the new keys
        case 4:
            let index = Self.number(message[4..<8])
            guard let place = sessions.firstIndex(where: { $0.ownIndex == index }), sessions[place].started.timeIntervalSinceNow > -180 else { return nil }
            let counter = message[8..<16].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            // Nothing overtakes on 127.0.0.1, so a number that isn't higher is a repetition.
            if let last = sessions[place].received, counter <= last { return nil }
            guard let packet = Self.open(Data(message[16...]), sessions[place].receiving, counter) else { return nil }
            sessions[place].received = counter
            var answers = [Data]()
            if !packet.isEmpty, let reply = handle(packet), let sealed = send(reply) { answers.append(sealed) }
            // The end that started a connection renews it every two minutes.
            if place == 0, sessions[0].initiator, sessions[0].started.timeIntervalSinceNow < -120, lastRenewal.timeIntervalSinceNow < -5, let hello = greeting() {
                lastRenewal = Date(); answers.append(hello)
            }
            return answers
        default: return nil
        }
    }
    private var lastRenewal = Date.distantPast
    /// Encrypts a packet for the other end. Empty means “still here”.
    func send(_ packet: Data) -> Data? {
        // One that the other end started counts only once it was used, as the other end may not have it yet.
        guard let place = sessions.firstIndex(where: { $0.initiator || $0.received != nil }), sessions[place].started.timeIntervalSinceNow > -180 else { return nil }
        let counter = sessions[place].sent
        sessions[place].sent += 1
        let padded = packet + Data(count: (16 - packet.count % 16) % 16)
        guard let sealed = Self.seal(padded, sessions[place].sending, counter) else { return nil }
        return Data([4, 0, 0, 0]) + Self.bytes(sessions[place].otherIndex) + withUnsafeBytes(of: counter.littleEndian) { Data($0) } + sealed
    }

    // Building blocks

    private func finish(_ message: Data) -> Data {
        message + StrataBlake2s.hash(message, key: StrataBlake2s.hash(Data("mac1----".utf8) + otherPublic), length: 16) + Data(count: 16)
    }
    private func checked(_ message: Data) -> Bool {
        let end = message.count - 32
        return StrataBlake2s.hash(Data(message[0..<end]), key: StrataBlake2s.hash(Data("mac1----".utf8) + ownPublic), length: 16) == message[end..<end + 16]
    }
    private static func agree(_ mine: PrivateKey, _ theirs: PublicKey) -> Data? {
        (try? mine.sharedSecretFromKeyAgreement(with: theirs)).map { $0.withUnsafeBytes { Data($0) } }
    }
    private static func derive(_ chain: Data, _ input: Data, _ count: Int) -> [Data] {
        let secret = StrataBlake2s.authenticate(input, key: chain)
        var results = [Data]()
        for number in 1...count { results.append(StrataBlake2s.authenticate((results.last ?? Data()) + Data([UInt8(number)]), key: secret)) }
        return results
    }
    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce? {
        try? ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.littleEndian) { Data($0) })
    }
    private static func seal(_ data: Data, _ key: Data, _ counter: UInt64, _ hash: Data) -> Data? {
        guard let nonce = nonce(counter), let box = try? ChaChaPoly.seal(data, using: SymmetricKey(data: key), nonce: nonce, authenticating: hash) else { return nil }
        return box.ciphertext + box.tag
    }
    private static func seal(_ data: Data, _ key: SymmetricKey, _ counter: UInt64) -> Data? {
        guard let nonce = nonce(counter), let box = try? ChaChaPoly.seal(data, using: key, nonce: nonce) else { return nil }
        return box.ciphertext + box.tag
    }
    private static func open(_ data: Data, _ key: Data, _ counter: UInt64, _ hash: Data) -> Data? {
        guard data.count >= 16, let nonce = nonce(counter), let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: data.dropLast(16), tag: data.suffix(16)) else { return nil }
        return try? ChaChaPoly.open(box, using: SymmetricKey(data: key), authenticating: hash)
    }
    private static func open(_ data: Data, _ key: SymmetricKey, _ counter: UInt64) -> Data? {
        guard data.count >= 16, let nonce = nonce(counter), let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: data.dropLast(16), tag: data.suffix(16)) else { return nil }
        return try? ChaChaPoly.open(box, using: key)
    }
    private static func bytes(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func number(_ data: Data) -> UInt32 { data.reversed().reduce(0) { $0 << 8 | UInt32($1) } }
    /// TAI64N. WireGuard only accepts a handshake that is newer than the last one.
    private static func timestamp() -> Data {
        var now = timespec(); clock_gettime(CLOCK_REALTIME, &now)
        return withUnsafeBytes(of: (UInt64(0x400000000000000a) + UInt64(now.tv_sec)).bigEndian) { Data($0) } + withUnsafeBytes(of: UInt32(now.tv_nsec).bigEndian) { Data($0) }
    }
}

/// BLAKE2s (RFC 7693), the one part of WireGuard that CryptoKit doesn't have. Only the handshake uses it.
enum StrataBlake2s {
    private static let iv: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    private static let order: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15], [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4], [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13], [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11], [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5], [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0]]

    static func hash(_ input: Data, key: Data = Data(), length: Int = 32) -> Data {
        var state = iv, bytes = [UInt8](input)
        state[0] ^= 0x01010000 ^ UInt32(key.count) << 8 ^ UInt32(length)
        if !key.isEmpty { bytes = [UInt8](key) + [UInt8](repeating: 0, count: 64 - key.count) + bytes }
        let total = bytes.count, blocks = max(1, (total + 63) / 64)
        bytes += [UInt8](repeating: 0, count: blocks * 64 - total)
        for block in 0..<blocks {
            let last = block == blocks - 1
            compress(&state, bytes[(block * 64)..<(block * 64 + 64)], UInt64(last ? total : (block + 1) * 64), last)
        }
        return Data(state.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) } }.prefix(length))
    }
    private static func compress(_ state: inout [UInt32], _ block: ArraySlice<UInt8>, _ count: UInt64, _ last: Bool) {
        let words = (0..<16).map { word in (0..<4).reduce(UInt32(0)) { $0 | UInt32(block[block.startIndex + word * 4 + $1]) << UInt32($1 * 8) } }
        var v = state + iv
        v[12] ^= UInt32(truncatingIfNeeded: count); v[13] ^= UInt32(truncatingIfNeeded: count >> 32)
        if last { v[14] = ~v[14] }
        func turn(_ value: UInt32, _ by: UInt32) -> UInt32 { value >> by | value << (32 - by) }
        func mix(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
            v[a] = v[a] &+ v[b] &+ x; v[d] = turn(v[d] ^ v[a], 16)
            v[c] = v[c] &+ v[d]; v[b] = turn(v[b] ^ v[c], 12)
            v[a] = v[a] &+ v[b] &+ y; v[d] = turn(v[d] ^ v[a], 8)
            v[c] = v[c] &+ v[d]; v[b] = turn(v[b] ^ v[c], 7)
        }
        for round in order {
            mix(0, 4, 8, 12, words[round[0]], words[round[1]]); mix(1, 5, 9, 13, words[round[2]], words[round[3]])
            mix(2, 6, 10, 14, words[round[4]], words[round[5]]); mix(3, 7, 11, 15, words[round[6]], words[round[7]])
            mix(0, 5, 10, 15, words[round[8]], words[round[9]]); mix(1, 6, 11, 12, words[round[10]], words[round[11]])
            mix(2, 7, 8, 13, words[round[12]], words[round[13]]); mix(3, 4, 9, 14, words[round[14]], words[round[15]])
        }
        for i in 0..<8 { state[i] ^= v[i] ^ v[i + 8] }
    }
    /// HMAC.
    static func authenticate(_ input: Data, key: Data) -> Data {
        let block = [UInt8](key) + [UInt8](repeating: 0, count: 64 - key.count)
        return hash(Data(block.map { $0 ^ 0x5c }) + hash(Data(block.map { $0 ^ 0x36 }) + input))
    }
}
