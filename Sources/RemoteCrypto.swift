import Foundation
import CryptoKit

enum RemoteWireError: Error { case invalid, replayed }
extension Data {
    var remoteBase64: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    init?(remoteBase64 text: String) {
        let normal = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: normal + String(repeating: "=", count: (4 - normal.count % 4) % 4))
    }
}
final class RemoteCrypto {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64?
    static func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    private static func proof(_ key: Data, _ value: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: key))).remoteBase64
    }
    static func macProof(key: Data, pair: String, nonce: String) -> String { proof(key, "LD1|hello|mac|" + pair + "|" + nonce) }
    static func phoneProof(key: Data, pair: String, macNonce: String, phoneNonce: String) -> String { proof(key, "LD1|hello|phone|" + pair + "|" + macNonce + "|" + phoneNonce) }
    static func validPhoneProof(_ value: String, key: Data, pair: String, macNonce: String, phoneNonce: String) -> Bool {
        guard let bytes = Data(remoteBase64: value) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(bytes, authenticating: Data(("LD1|hello|phone|" + pair + "|" + macNonce + "|" + phoneNonce).utf8), using: SymmetricKey(data: key))
    }
    init(key: Data, pair: String, macNonce: Data, phoneNonce: Data, isMac: Bool) throws {
        guard key.count == 32, macNonce.count == 32, phoneNonce.count == 32 else { throw RemoteWireError.invalid }
        let salt = Data(SHA256.hash(data: macNonce + phoneNonce))
        func derive(_ direction: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: salt, info: Data(("LD1|" + pair + "|" + direction).utf8), outputByteCount: 32)
        }
        sendKey = derive(isMac ? "mac-to-phone" : "phone-to-mac")
        receiveKey = derive(isMac ? "phone-to-mac" : "mac-to-phone")
    }
    private func sequenceData(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    func seal(_ plaintext: Data) throws -> Data {
        guard sent < UInt64(Int64.max) else { throw RemoteWireError.invalid }
        let sequence = sequenceData(sent), header = Data([1]) + sequence
        sent += 1
        let nonce = try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + sequence)
        let encrypted = try AES.GCM.seal(plaintext, using: sendKey, nonce: nonce, authenticating: header)
        return header + encrypted.ciphertext + encrypted.tag
    }
    func open(_ packet: Data) throws -> Data {
        guard packet.count >= 25, packet.count <= 1_048_576, packet.first == 1 else { throw RemoteWireError.invalid }
        let header = Data(packet.prefix(9)), sequence = header.dropFirst().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard sequence <= UInt64(Int64.max), received.map({ sequence > $0 }) ?? true else { throw RemoteWireError.replayed }
        let nonce = try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + header.dropFirst())
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: packet.dropFirst(9).dropLast(16), tag: packet.suffix(16))
        let plain = try AES.GCM.open(box, using: receiveKey, authenticating: header)
        received = sequence
        return plain
    }
}
