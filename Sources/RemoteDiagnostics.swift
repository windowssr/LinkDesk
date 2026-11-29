import Foundation

// Connection metadata only: never include credentials, packet contents or screenshots.
enum RemoteDiagnostics {
    private static let queue = DispatchQueue(label: "local.linkdesk.remote.diagnostics")
    private static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LinkDesk")
    static func record(_ event: String) {
        #if REMOTE_INTEGRATION_TEST
        print("Connection:", event)
        #else
        queue.async {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent("remote.log")
                if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                let handle = try FileHandle(forWritingTo: url); defer { try? handle.close() }
                if (try handle.seekToEnd()) > 131072 { try handle.truncate(atOffset: 0) }
                try handle.write(contentsOf: Data((ISO8601DateFormatter().string(from: Date()) + " " + event + "\n").utf8))
            } catch { }
        }
        #endif
    }
    static func status(_ value: [String: Any]) {
        #if !REMOTE_INTEGRATION_TEST
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return }
        queue.async {
            let url = directory.appendingPathComponent("remote-status.json")
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        #endif
    }
}
