import AppKit
import Darwin

// Keep network ownership separate from frequently rebuilt UI code.
final class NetworkDelegate: NSObject, NSApplicationDelegate {
    var server: Process?
    var watchdog: Timer?
    var owner: pid_t = 0
    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        func value(_ key: String) -> String? {
            guard let i = arguments.firstIndex(of: key), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        guard let rawPort = value("--port"), let port = Int(rawPort), port > 1024, port <= 65535, port != 5037,
              let rawOwner = value("--owner"), let pid = Int32(rawOwner), pid > 1, kill(pid, 0) == 0 else { NSApp.terminate(nil); return }
        owner = pid
        let contents = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let adb = contents.appendingPathComponent("Resources/tools/adb")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LinkDesk")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let logURL = support.appendingPathComponent("wireless-adb.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let log = try FileHandle(forWritingTo: logURL)
            let child = Process()
            child.executableURL = adb
            child.arguments = ["-P", String(port), "--one-device", "linkdesk-wireless-only", "nodaemon", "server"]
            child.environment = ProcessInfo.processInfo.environment.merging(["ADB_MDNS_AUTO_CONNECT": ""]) { _, new in new }
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = log
            child.standardError = log
            child.terminationHandler = { _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
            try child.run()
            try? log.close()
            server = child
            watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self else { return }
                if kill(self.owner, 0) != 0 { NSApp.terminate(nil) }
            }
        } catch { NSApp.terminate(nil) }
    }
    func applicationWillTerminate(_ notification: Notification) {
        watchdog?.invalidate()
        if let server, server.isRunning { server.terminate() }
    }
}
@main struct NetworkHelper {
    static func main() {
        let delegate = NetworkDelegate()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
