import Foundation

@main struct RemoteIntegration {
    @MainActor static func wait(_ manager: RemoteManager, _ condition: () -> Bool) async throws {
        var deadline = Date().addingTimeInterval(25)
        let maximum = Date().addingTimeInterval(120)
        var progress: Int64 = -1
        while !condition() {
            if let failed = manager.jobs.first(where: { $0.status == "error" }) { throw RemoteError.message(failed.detail) }
            let current = manager.jobs.reduce(Int64(0)) { $0 + ($1.bytesDone ?? 0) }
            if current > progress { progress = current; deadline = min(maximum, Date().addingTimeInterval(25)) }
            guard Date() < deadline else { throw RemoteError.message("Integration timeout: " + manager.route + "; jobs=" + manager.jobs.map { $0.status + ":" + String($0.bytesDone ?? -1) }.joined(separator: ",") + "; " + manager.error) }
            manager.testTick(); try await Task.sleep(nanoseconds: 100_000_000)
        }
    }
    @MainActor static func main() async {
        setbuf(stdout, nil)
        let manager = RemoteManager()
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("linkdesk-remote-test-" + UUID().uuidString)
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let pair = try JSONDecoder().decode(RemotePair.self, from: data)
            let fixture = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            print("Phase: encrypted relay authentication")
            manager.testConnect(pair)
            try await wait(manager) { manager.connected && manager.accessibility }
            precondition(manager.route == "服务器转接")
            print("Phase: control acknowledgment")
            manager.control("home")
            try await wait(manager) { manager.testPendingControls == 0 }
            precondition(manager.error.isEmpty)
            print("Phase: peer replacement without losing pairing")
            manager.send(["type": "test.replace"])
            try await wait(manager) { manager.phoneName == "Integration phone 2" && manager.connected }
            let original = Data((0..<250000).map { UInt8($0 % 251) })
            let source = directory.appendingPathComponent("fixture.bin"); try original.write(to: source)
            print("Phase: idle transition and relay upload")
            let idleConnection = manager.active?.id
            try await Task.sleep(nanoseconds: 13_000_000_000)
            manager.files.send([source]); manager.testTick()
            precondition(manager.active?.id == idleConnection, "Starting a transfer after idle must probe before declaring the connection dead")
            try await wait(manager) { manager.jobs.contains { $0.status == "done" } }
            precondition(!manager.jobs.contains { $0.status == "error" })
            print("Phase: shared-file list and download")
            manager.listFiles(); try await wait(manager) { !manager.sharedFiles.isEmpty }
            let downloads = directory.appendingPathComponent("downloads"); try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            manager.files.download(manager.sharedFiles[0], directory: downloads)
            try await wait(manager) { manager.jobs.filter { $0.status == "done" }.count == 2 }
            let received = try Data(contentsOf: downloads.appendingPathComponent("fixture.bin")); precondition(received == original)
            print("Phase: authenticated LAN preference")
            manager.testLAN(URL(string: fixture["lanURL"] as! String)!)
            try await wait(manager) { manager.route == "局域网直连" }
            print("Phase: LAN interruption and resumed relay upload")
            let larger = Data((0..<1_100_000).map { UInt8($0 % 239) }); let second = directory.appendingPathComponent("failover.bin"); try larger.write(to: second)
            manager.files.send([second])
            try await wait(manager) { manager.jobs.filter { $0.status == "done" }.count == 3 }
            precondition(manager.route == "服务器转接"); precondition(!manager.jobs.contains { $0.status == "error" })
            print("PASS: Swift ↔ independent peer over public WSS: authenticated control ACK, bidirectional file SHA-256, LAN preference, interrupted upload resumed on relay")
            manager.stop(); try? FileManager.default.removeItem(at: directory)
        } catch {
            manager.stop(); try? FileManager.default.removeItem(at: directory)
            fputs("Remote integration failed: \(error.localizedDescription)\n", stderr); exit(1)
        }
    }
}
