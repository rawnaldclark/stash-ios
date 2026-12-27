import Foundation
import Network
import Security
import WebKit
import XCTest

/// A few https sites that live in the test, under the names of real ones: a proxy sends whatever a web view asks for here. Their certificate is made on the spot and
/// trusted by nobody, so the web view's delegate has to take it.
final class PretendWeb: @unchecked Sendable {
    struct Answer {
        var status = 200, headers: [(String, String)] = [], body = ""
        static func page(_ body: String, _ headers: [(String, String)] = []) -> Answer { Answer(headers: headers + [("Content-Type", "text/html")], body: "<!doctype html><title>.</title><body>" + body) }
        static func to(_ address: String, _ headers: [(String, String)] = []) -> Answer { Answer(status: 302, headers: headers + [("Location", address)]) }
    }

    private let queue = DispatchQueue(label: "PretendWeb")
    private let site: NWListener, proxy: NWListener
    private let answer: @Sendable (String) -> Answer?
    private var held: [ObjectIdentifier: NWConnection] = [:]

    /// [answer]: what is under a method and an address without its https, such as "GET m.youtube.com/". Nil for nothing.
    init(_ answer: @escaping @Sendable (String) -> Answer?) throws {
        self.answer = answer
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try XCTUnwrap(sec_identity_create(try Certificate.identity())))
        site = try NWListener(using: NWParameters(tls: tls), on: .any)
        proxy = try NWListener(using: .tcp, on: .any)
        site.newConnectionHandler = { [weak self] in self?.serve($0) }
        proxy.newConnectionHandler = { [weak self] in self?.pass($0) }
        for listener in [site, proxy] {
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 20) == .success else { throw URLError(.cannotConnectToHost) }
        }
    }

    func stop() {
        queue.sync {
            site.cancel()
            proxy.cancel()
            held.values.forEach { $0.cancel() }
        }
    }

    /// A session of its own whose every question comes here.
    @MainActor
    func session() -> WKWebsiteDataStore {
        let session = WKWebsiteDataStore.nonPersistent()
        session.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: proxy.port!))]
        return session
    }

    private func open(_ connection: NWConnection) {
        held[ObjectIdentifier(connection)] = connection
        connection.stateUpdateHandler = { print("TESTWEB \(connection.endpoint) \($0)") }
        connection.start(queue: queue)
    }

    /// Everything up to an empty line.
    private func head(_ connection: NWConnection, _ read: Data = Data(), _ done: @escaping ([String]) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isOver, error in
            let read = read + (data ?? Data())
            if let end = read.range(of: Data("\r\n\r\n".utf8)) { return done(String(decoding: read[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")) }
            isOver || error != nil ? connection.cancel() : self.head(connection, read, done)
        }
    }

    private func pass(_ client: NWConnection) {
        open(client)
        head(client) { asked in
            print("TESTWEB proxy asked: \(asked[0])")
            let there = NWConnection(host: "127.0.0.1", port: self.site.port!, using: .tcp)
            self.open(there)
            client.send(content: Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8), completion: .contentProcessed { _ in
                self.relay(client, there)
                self.relay(there, client)
            })
        }
    }

    private func relay(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isOver, error in
            guard let data, !data.isEmpty else { return isOver || error != nil ? to.cancel() : self.relay(from, to) }
            to.send(content: data, completion: .contentProcessed { _ in isOver ? to.cancel() : self.relay(from, to) })
        }
    }

    private func serve(_ client: NWConnection) {
        open(client)
        head(client) { lines in
            let first = lines[0].split(separator: " "), host = lines.first { $0.lowercased().hasPrefix("host:") }?.dropFirst(5).trimmingCharacters(in: .whitespaces) ?? ""
            let answer = self.answer("\(first[0]) \(host)\(first[1])") ?? Answer(status: 404)
            let headers = answer.headers.map { "\($0): \($1)\r\n" }.joined()
            let text = "HTTP/1.1 \(answer.status) .\r\n\(headers)Content-Length: \(answer.body.utf8.count)\r\nConnection: close\r\n\r\n\(answer.body)"
            client.send(content: Data(text.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        }
    }
}

/// A certificate that signs itself, written out by hand: iOS can read one but not make one.
enum Certificate {
    struct Failure: Error { let what: String }

    /// The certificate and its key, by way of the Keychain, the only place iOS puts the two together.
    static func identity() throws -> SecIdentity {
        var error: Unmanaged<CFError>?
        let tag = Data("app.stashfm.ios.tests.pretend".utf8)
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrApplicationTag: tag] as CFDictionary)
        let wanted: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256, kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag] as [CFString: Any]]
        guard let key = SecKeyCreateRandomKey(wanted as CFDictionary, &error), let pub = SecKeyCopyPublicKey(key), let point = SecKeyCopyExternalRepresentation(pub, &error) as Data? else {
            throw Failure(what: "no key: \(String(describing: error?.takeRetainedValue()))")
        }
        let made = try bytes(point) { body in
            guard let signed = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, body as CFData, &error) as Data? else { throw Failure(what: "not signed") }
            return signed
        }
        guard let certificate = SecCertificateCreateWithData(nil, made as CFData) else { throw Failure(what: "iOS can't read the certificate") }
        let status = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: certificate] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw Failure(what: "not kept: \(status)") }
        defer { SecItemDelete([kSecClass: kSecClassCertificate, kSecValueRef: certificate] as CFDictionary) }
        var found: CFTypeRef?
        let asked = SecItemCopyMatching([kSecClass: kSecClassIdentity, kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitAll] as CFDictionary, &found)
        for identity in found as? [SecIdentity] ?? [] {
            var its: SecCertificate?
            if SecIdentityCopyCertificate(identity, &its) == errSecSuccess, let its, SecCertificateCopyData(its) as Data == made { return identity }
        }
        throw Failure(what: "not found again: \(asked)")
    }

    /// The certificate itself, for the key whose public half is [point].
    static func bytes(_ point: Data, signed: (Data) throws -> Data) throws -> Data {
        func item(_ tag: UInt8, _ parts: Data...) -> Data {
            let all = parts.reduce(Data(), +), size = all.count
            let length: [UInt8] = size < 128 ? [UInt8(size)] : size < 256 ? [0x81, UInt8(size)] : [0x82, UInt8(size >> 8), UInt8(size & 255)]
            return Data([tag] + length) + all
        }
        let withSHA256 = item(0x30, Data([0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
        let name = item(0x30, item(0x31, item(0x30, Data([0x06, 0x03, 0x55, 0x04, 0x03]), item(0x0C, Data("Stash's tests".utf8)))))
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.timeZone = TimeZone(identifier: "UTC")
        time.dateFormat = "yyMMddHHmmss'Z'"
        let span = item(0x30, item(0x17, Data(time.string(from: Date(timeIntervalSinceNow: -86_400)).utf8)), item(0x17, Data(time.string(from: Date(timeIntervalSinceNow: 86_400 * 30)).utf8)))
        // An elliptic key on P-256.
        let kind = item(0x30, Data([0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]), Data([0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]))
        let hosts = ["accounts.spotify.com", "open.spotify.com", "m.youtube.com", "accounts.youtube.com", "accounts.google.com"]
        let names = item(0x30, hosts.reduce(Data()) { $0 + item(0x82, Data($1.utf8)) })
        let more = item(0xA3, item(0x30, item(0x30, Data([0x06, 0x03, 0x55, 0x1D, 0x11]), item(0x04, names))))
        let serial = item(0x02, Data([0x01] + (0..<8).map { _ in UInt8.random(in: 0...255) }))
        let body = item(0x30, item(0xA0, item(0x02, Data([0x02]))), serial, withSHA256, name, span, name, item(0x30, kind, item(0x03, Data([0x00]), point)), more)
        return item(0x30, body, withSHA256, item(0x03, Data([0x00]), try signed(body)))
    }
}
