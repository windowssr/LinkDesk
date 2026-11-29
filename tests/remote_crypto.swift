import Foundation

@main struct RemoteCryptoTest {
    static func main() throws {
        let path = CommandLine.arguments.dropFirst().first ?? "protocol/test-vectors.json"
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: String]
        func bytes(_ field: String) -> Data { Data(remoteBase64: fixture[field]!)! }
        let key = bytes("key"), mac = bytes("macNonce"), phone = bytes("phoneNonce"), pair = fixture["pair"]!
        precondition(RemoteCrypto.macProof(key: key, pair: pair, nonce: fixture["macNonce"]!) == fixture["macProof"])
        precondition(RemoteCrypto.phoneProof(key: key, pair: pair, macNonce: fixture["macNonce"]!, phoneNonce: fixture["phoneNonce"]!) == fixture["phoneProof"])
        let session = try RemoteCrypto(key: key, pair: pair, macNonce: mac, phoneNonce: phone, isMac: true)
        let sealed = try session.seal(Data([1]) + Data("{\"type\":\"fixture\"}".utf8))
        precondition(sealed.remoteBase64 == fixture["macPacket"])
        let opened = try session.open(bytes("phonePacket"))
        precondition(opened == Data([1]) + Data("{\"type\":\"reply\"}".utf8))
        do { _ = try session.open(bytes("phonePacket")); preconditionFailure("Replay accepted") } catch {}
        var tampered = bytes("phonePacket"); tampered[tampered.count - 1] ^= 1
        let fresh = try RemoteCrypto(key: key, pair: pair, macNonce: mac, phoneNonce: phone, isMac: true)
        do { _ = try fresh.open(tampered); preconditionFailure("Tampered packet accepted") } catch {}
        let recovered = try fresh.open(bytes("phonePacket"))
        precondition(recovered == Data([1]) + Data("{\"type\":\"reply\"}".utf8))
        print("PASS: Swift matches independent HMAC/HKDF/AES-GCM vectors; tampering and replay rejected")
    }
}
