import Foundation

enum RemoteLANAddress {
    static func url(host: String, port: Int) -> URL? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...65535).contains(port), parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) else { return nil }
        let octets = parts.map { Int($0)! }
        guard octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254) else { return nil }
        let canonical = octets.map(String.init).joined(separator: ".")
        return URL(string: "ws://\(canonical):\(port)/linkdesk")
    }
}
