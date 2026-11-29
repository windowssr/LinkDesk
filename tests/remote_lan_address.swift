import Foundation
@main struct LANAddressTest {
    static func main() {
        for host in ["10.0.0.1", "172.16.1.2", "172.31.255.254", "192.168.0.101", "169.254.10.3"] { precondition(RemoteLANAddress.url(host: host, port: 34567) != nil) }
        for host in ["127.0.0.1", "0.0.0.0", "8.8.8.8", "localhost", "192.168.1.1@evil.invalid", "192.168.256.1", "172.32.1.1", "10..1.2", "10.0.0.1/path"] { precondition(RemoteLANAddress.url(host: host, port: 34567) == nil) }
        for port in [-1, 0, 65536] { precondition(RemoteLANAddress.url(host: "192.168.1.2", port: port) == nil) }
        print("PASS: authenticated LAN hints accept private IPv4 endpoints and reject loopback, public hosts, URL injection and invalid ports")
    }
}
