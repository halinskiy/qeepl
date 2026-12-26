import CryptoKit
import Foundation
import Network
import Security

/// The link between two Macs is TLS with a key per pair of Macs (S1, 26.12).
///
/// Network.framework takes an external pre-shared key only in TLS 1.2 (a
/// TLS 1.3 handshake with one fails: tested on loopback), so the suite is
/// TLS 1.2 ECDHE-PSK with ChaCha20-Poly1305 (RFC 7905, 0xCCAC): the pair key
/// proves both ends, a fresh ECDHE key per session means a key that leaks
/// later does not open recorded sessions. No resumption, tickets or
/// renegotiation: every session is a full handshake with the pair key.
///
/// The PSK identity is the client id (a random UUID, not secret). A Mac that
/// has no key yet connects with the public identity `qeepl-pair-1`, whose
/// key is public too: that session protects nothing by itself, the pairing
/// inside it does (`PairCode`).
///
/// The host cannot ask which identity a session used, and its listener takes
/// keys only when it is made (a key added later is not seen: tested), so the
/// listener is made again after each pairing, and the hello carries a proof
/// bound to this very session (`proof`).
enum RemoteTLS {
    static let pairingIdentity = "qeepl-pair-1"
    /// Public: everyone may open a pairing session.
    static let pairingKey = Data(SHA256.hash(data: Data("qeepl-pair-1: a public key, it protects nothing".utf8)))
    static let suite: UInt16 = 0xCCAC  // TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256

    struct Key {
        let identity: String
        let key: Data
        static let pairing = Key(identity: RemoteTLS.pairingIdentity, key: RemoteTLS.pairingKey)
    }

    /// TLS for the client (its one key) or the host (every pair key and the
    /// pairing key), over the usual TCP options.
    static func parameters(keys: [Key]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        for k in keys {
            sec_protocol_options_add_pre_shared_key(options, dispatchData(k.key) as __DispatchData,
                                                    dispatchData(Data(k.identity.utf8)) as __DispatchData)
        }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: suite)!)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_tls_renegotiation_enabled(options, false)
        return NWParameters(tls: tls, tcp: JSONLineConnection.tcpOptions())
    }

    private static func dispatchData(_ data: Data) -> DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) }
    }

    /// A secret of this TLS session only (an RFC 5705 exporter): both ends
    /// get the same bytes, another session (a man in the middle has two)
    /// gets others.
    static func binding(of nw: NWConnection) -> Data? {
        guard let meta = nw.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        let label = "EXPORTER-qeepl-session-1"
        return label.withCString { label in
            sec_protocol_metadata_create_secret(meta.securityProtocolMetadata, strlen(label), label, 32)
                .map { Data($0 as DispatchData) }
        }
    }

    /// The hello's proof: the client holds the pair key of the id it gives,
    /// in this session. A client paired under its own id cannot say hello
    /// as another Mac, whatever key its TLS session used.
    static func proof(key: Data, client: String, binding: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: proofMessage(client: client, binding: binding),
                                             using: SymmetricKey(data: key))).base64EncodedString()
    }

    static func proofIsValid(_ proof: String?, key: Data, client: String, binding: Data) -> Bool {
        guard let proof, let mac = Data(base64Encoded: proof), mac.count == 32 else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: proofMessage(client: client, binding: binding),
                                                      using: SymmetricKey(data: key))
    }

    private static func proofMessage(client: String, binding: Data) -> Data {
        var message = Data("qeepl-hello-1".utf8)
        message.append(0)
        message.append(Data(client.utf8))
        message.append(0)
        message.append(binding)
        return message
    }

    /// The other Mac does not have this Mac's key: it never paired with it,
    /// took it back, or pairs with another key.
    static func isUnknownKey(_ status: OSStatus) -> Bool {
        status == errSSLUnknownPSKIdentity || status == errSSLPeerBadRecordMac || status == errSSLBadRecordMac
    }

    /// Plain bytes came in where a TLS handshake belongs: an older Qeepl's
    /// hello, a knock that asks for one, or anything else.
    static func isPlainPeer(_ status: OSStatus) -> Bool { status == errSSLPeerProtocolVersion }

    /// The host's TLS, with `PlainHello` under it: a peer whose first bytes
    /// are an older Qeepl's hello fails with `PlainHello.error`.
    static func listenerParameters(keys: [Key]) -> NWParameters {
        let parameters = Self.parameters(keys: keys)
        // Top of the stack first: appended, it sits between TLS and TCP.
        parameters.defaultProtocolStack.applicationProtocols.append(NWProtocolFramer.Options(definition: PlainHello.definition))
        return parameters
    }
}

/// Looks at the first bytes a peer sends to the host, before TLS reads them
/// (26.12): Qeepl from before the encrypted link says its hello in clear,
/// `{"hello":`, and only that is told "an older Qeepl" on screen. Anything
/// else goes on to TLS untouched, and the framer steps out of the way.
final class PlainHello: NWProtocolFramerImplementation {
    static let definition = NWProtocolFramer.Definition(implementation: PlainHello.self)
    static var label: String { "qeepl-plain-hello" }
    /// How the connection of an older Qeepl fails.
    static let error = NWError.posix(.EPROTONOSUPPORT)
    private static let prefix = Data(#"{"hello":"#.utf8)

    init(framer: NWProtocolFramer.Instance) {}

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        framer.passThroughOutput()
        return .ready
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        var head = Data()
        var count = 0
        _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: 1 << 20) { buffer, _ in
            if let buffer {
                count = buffer.count
                head = Data(buffer.prefix(Self.prefix.count))
            }
            return 0
        }
        // A TLS record never starts with "{"; only a few bytes so far: wait for the rest.
        if head.count < Self.prefix.count, head.first == UInt8(ascii: "{") { return Self.prefix.count }
        if head == Self.prefix {
            framer.markFailed(error: Self.error)
            return 0
        }
        // The bytes already here go up to TLS, the rest passes by itself
        // (pass-through alone left the first bytes behind: tested).
        _ = framer.deliverInputNoCopy(length: count, message: NWProtocolFramer.Message(definition: Self.definition),
                                      isComplete: false)
        framer.passThroughInput()
        return 0
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message,
                      messageLength: Int, isComplete: Bool) {
        try? framer.writeOutputNoCopy(length: messageLength)
    }

    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}

/// A Mac's name as another Mac gives it, before anything shows or logs it
/// (26.12): a name is the other side's to choose, and one with quotes or a
/// line break could put words of its own into the pairing question or the
/// log. Letters, digits, spaces and `’'.-_()` stay ("Sam’s MacBook Air",
/// "MacBook Air (2)"), anything else becomes a space, 40 characters at most.
enum MacName {
    static let maxLength = 40
    private static let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ’'.-_()"))

    /// Nil when nothing is left.
    static func clean(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let kept = String(String.UnicodeScalarView(raw.unicodeScalars.map { allowed.contains($0) ? $0 : " " }))
        let name = String(kept.split(separator: " ").joined(separator: " ").prefix(maxLength))
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

/// Pairing two Macs once (S1, S2): X25519 inside the pairing session, and a
/// 6-digit code the person compares on both screens. The client commits to
/// its key first (`commitment`), the host sends its key, then the client
/// shows its own: a man in the middle has to choose his keys before he
/// knows the code they make, so the two Macs show the same code only
/// without him (one chance in a million). Without the commitment he could
/// try keys until both codes matched, a second's work for six digits.
enum PairCode {
    static func commitment(_ publicKey: Data) -> Data {
        Data(SHA256.hash(data: Data("qeepl-commit-1".utf8) + publicKey))
    }

    /// The shared secret, or nil for a key that gives none (a low-order
    /// point gives all zeros, which anyone can compute).
    static func shared(_ secret: Curve25519.KeyAgreement.PrivateKey, _ otherPublic: Data) -> SharedSecret? {
        guard otherPublic.count == 32,
              let other = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: otherPublic),
              let shared = try? secret.sharedSecretFromKeyAgreement(with: other),
              shared.withUnsafeBytes({ $0.contains { $0 != 0 } }) else { return nil }
        return shared
    }

    /// "123 456".
    static func code(_ shared: SharedSecret, clientPublic: Data, hostPublic: Data) -> String {
        let bytes = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: clientPublic + hostPublic,
                                                   sharedInfo: Data("qeepl-sas-1".utf8), outputByteCount: 8)
        let n = bytes.withUnsafeBytes { raw in raw.reduce(UInt64(0)) { sum, byte in sum << 8 | UInt64(byte) } } % 1_000_000
        let digits = String(format: "%06llu", n)
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    static func pairKey(_ shared: SharedSecret, client: String, clientPublic: Data, hostPublic: Data) -> Data {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(client.utf8),
                                       sharedInfo: Data("qeepl-pair-key-1".utf8) + clientPublic + hostPublic,
                                       outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }
}

/// The client's half of a pairing: `start` goes first, the host's key
/// comes back, `reveal` goes with the code shown here.
struct ClientPairing {
    let client: String
    private let secret = Curve25519.KeyAgreement.PrivateKey()
    private(set) var code: String?
    private(set) var pairKey: Data?
    /// The person here said the code is the same on the other Mac.
    var confirmed = false

    init(client: String) { self.client = client }

    var publicKey: Data { secret.publicKey.rawRepresentation }

    func start(name: String) -> [String: Any] {
        ["pair": ["op": "start", "client": client, "name": name, "ver": RemoteBridge.appVersion,
                  "commit": PairCode.commitment(publicKey).base64EncodedString()]]
    }

    /// The host's key: the reveal to send, or nil for a key that gives no secret.
    mutating func receive(hostKey: String?) -> [String: Any]? {
        guard code == nil, let hostPublic = hostKey.flatMap({ Data(base64Encoded: $0) }),
              let shared = PairCode.shared(secret, hostPublic) else { return nil }
        code = PairCode.code(shared, clientPublic: publicKey, hostPublic: hostPublic)
        pairKey = PairCode.pairKey(shared, client: client, clientPublic: publicKey, hostPublic: hostPublic)
        return ["pair": ["op": "reveal", "pub": publicKey.base64EncodedString()]]
    }
}

/// The host's half of a pairing, for one connection.
final class HostPairing {
    let client: String
    let name: String
    let address: String?
    private let commit: Data
    private let secret = Curve25519.KeyAgreement.PrivateKey()
    private(set) var code: String?
    private(set) var pairKey: Data?
    /// The person here allowed it, and the person there confirmed the code.
    var allowed = false
    var confirmed = false
    /// Takes the question on screen down when the other Mac goes.
    var dismiss: (() -> Void)?
    var timer: Timer?

    init?(_ pair: [String: Any], address: String?) {
        guard let client = pair["client"] as? String, !client.isEmpty, client.count <= 128,
              let commit = (pair["commit"] as? String).flatMap({ Data(base64Encoded: $0) }), commit.count == 32 else { return nil }
        self.client = client
        self.name = MacName.clean(pair["name"]) ?? "unknown Mac"
        self.address = address
        self.commit = commit
    }

    var publicKey: Data { secret.publicKey.rawRepresentation }

    /// The client's key, which must be the one it committed to.
    func receive(clientKey: String?) -> Bool {
        guard code == nil, let clientPublic = clientKey.flatMap({ Data(base64Encoded: $0) }),
              PairCode.commitment(clientPublic) == commit,
              let shared = PairCode.shared(secret, clientPublic) else { return false }
        code = PairCode.code(shared, clientPublic: clientPublic, hostPublic: publicKey)
        pairKey = PairCode.pairKey(shared, client: client, clientPublic: clientPublic, hostPublic: publicKey)
        return true
    }

    deinit { timer?.invalidate() }
}

/// Where the pair keys live: the Keychain (generic passwords of service
/// `com.empq.qeepl.pair`, account `client:<id>` on the host and
/// `host:<Bonjour name>` on the client), memory in tests, a file in a test
/// copy's own folder (it shares the Keychain and would mix its keys with the
/// real Qeepl's).
protocol PairKeyStore: AnyObject {
    func key(for account: String) -> Data?
    func set(_ key: Data, for account: String)
    func remove(_ account: String)
}

enum PairKeys {
    static var store: PairKeyStore = defaultStore()

    static func host(_ name: String) -> String { "host:" + name }
    static func client(_ id: String) -> String { "client:" + id }

    private static func defaultStore() -> PairKeyStore {
        if PtyKeeper.underTests { return MemoryPairKeyStore() }
        if RemoteBridge.isTestCopy {
            return FilePairKeyStore(url: SessionStore.directory.appendingPathComponent("pair-keys.json"))
        }
        return KeychainPairKeyStore()
    }
}

final class MemoryPairKeyStore: PairKeyStore {
    private(set) var keys: [String: Data] = [:]
    func key(for account: String) -> Data? { keys[account] }
    func set(_ key: Data, for account: String) { keys[account] = key }
    func remove(_ account: String) { keys[account] = nil }
}

final class KeychainPairKeyStore: PairKeyStore {
    static let service = "com.empq.qeepl.pair"

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
    }

    func key(for account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return data
    }

    func set(_ key: Data, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        var add = query(account)
        add[kSecValueData as String] = key
        add[kSecAttrLabel as String] = "Qeepl pairing key"
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess { Log.error("remote", "could not keep a pairing key in the Keychain: \(status)") }
    }

    func remove(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

/// A test copy's keys: base64 in a 0600 file in its support folder.
final class FilePairKeyStore: PairKeyStore {
    let url: URL
    init(url: URL) { self.url = url }

    private func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return [:] }
        return dict
    }

    /// Written to a new 0600 file and moved over the old one: never readable by others, not even for a moment.
    private func save(_ dict: [String: String]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else { return }
        let temp = url.path + ".new"
        unlink(temp)
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return }
        let wrote = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard wrote == data.count else { unlink(temp); return }
        rename(temp, url.path)
    }

    func key(for account: String) -> Data? { load()[account].flatMap { Data(base64Encoded: $0) } }

    func set(_ key: Data, for account: String) {
        var dict = load()
        dict[account] = key.base64EncodedString()
        save(dict)
    }

    func remove(_ account: String) {
        var dict = load()
        guard dict.removeValue(forKey: account) != nil else { return }
        save(dict)
    }
}
