import AppKit
import ScreenCaptureKit

struct CaptureRegion: Codable {
    let display: UInt32
    let rect: CGRect
    let scale: Double
    let excludedWindows: [Int]
    func validate() throws {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0, rect.width <= 16384, rect.height <= 16384,
              scale.isFinite, scale > 0, scale <= 4, rect.width * rect.height * scale * scale <= 80_000_000,
              excludedWindows.count <= 128 else { throw ScannerError.noFrame }
    }
}

// A short-lived instance of this same signed executable owns each screenshot.
// The UI process never opens a ScreenCaptureKit capture session. Exiting or
// terminating the worker releases the framework's capture state completely.
@MainActor final class CaptureWorkerClient {
    private var process: Process?
    func stop() {
        if let process, process.isRunning { process.terminate() }
    }
    func capture(_ region: CaptureRegion) async throws -> CGImage {
        try region.validate()
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--capture-frame", String(data: try JSONEncoder().encode(region), encoding: .utf8)!]
        let output = Pipe()
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        process = child
        defer { if process === child { process = nil } }
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let image = output.fileHandleForReading.readDataToEndOfFile()
                child.waitUntilExit()
                if child.terminationStatus == 0, !image.isEmpty, image.count <= 64 * 1024 * 1024 {
                    continuation.resume(returning: image)
                } else if let failure = (try? JSONSerialization.jsonObject(with: image)) as? [String: Any],
                          let domain = failure["domain"] as? String, let code = failure["code"] as? Int {
                    continuation.resume(throwing: NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: failure["message"] as? String ?? "取景未完成"]))
                } else { continuation.resume(throwing: CancellationError()) }
            }
        }
        guard let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw ScannerError.invalidImage }
        return image
    }
}

enum CaptureWorker {
    @MainActor static func run() -> Never {
        do {
            guard CommandLine.arguments.count == 3 else { throw ScannerError.noFrame }
            let region = try JSONDecoder().decode(CaptureRegion.self, from: Data(CommandLine.arguments[2].utf8))
            try region.validate()
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                fail(NSError(domain: "LinkDesk.Capture", code: 1, userInfo: [NSLocalizedDescriptionKey: "取景超时，请重试"]))
            }
            Task { @MainActor in
                do {
                    let image = try await image(region)
                    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw ScannerError.invalidImage }
                    FileHandle.standardOutput.write(png)
                    exit(0)
                } catch { fail(error) }
            }
            NSApp.run()
            exit(1)
        } catch { fail(error) }
    }
    @MainActor private static func image(_ region: CaptureRegion) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == region.display }) else { throw ScannerError.noFrame }
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { region.excludedWindows.contains(Int($0.windowID)) })
        if #available(macOS 26.0, *) {
            let config = SCScreenshotConfiguration()
            config.sourceRect = region.rect
            config.width = Int(region.rect.width * region.scale)
            config.height = Int(region.rect.height * region.scale)
            config.showsCursor = false
            config.dynamicRange = .sdr
            let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
            guard let image = output.sdrImage else { throw ScannerError.invalidImage }
            return image
        } else {
            let config = SCStreamConfiguration()
            config.sourceRect = region.rect
            config.width = Int(region.rect.width * region.scale)
            config.height = Int(region.rect.height * region.scale)
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }
    private static func fail(_ error: Error) -> Never {
        let failure = error as NSError
        let payload: [String: Any] = ["domain": failure.domain, "code": failure.code, "message": failure.localizedDescription]
        if let data = try? JSONSerialization.data(withJSONObject: payload) { FileHandle.standardOutput.write(data) }
        exit(1)
    }
    static func selfTest() throws {
        let valid = CaptureRegion(display: 1, rect: CGRect(x: -100, y: 50, width: 320, height: 240), scale: 2, excludedWindows: [42])
        let decoded = try JSONDecoder().decode(CaptureRegion.self, from: JSONEncoder().encode(valid))
        try decoded.validate()
        precondition(decoded.rect == valid.rect && decoded.excludedWindows == [42])
        for rect in [CGRect(x: 0, y: 0, width: 0, height: 10), CGRect(x: 0, y: 0, width: 20000, height: 100), CGRect(x: 0, y: 0, width: 16000, height: 16000)] {
            do { try CaptureRegion(display: 1, rect: rect, scale: 2, excludedWindows: []).validate(); preconditionFailure("Invalid capture accepted") }
            catch {}
        }
        print("PASS: capture worker request roundtrip and invalid/oversized region rejection; no screen captured")
    }
}
