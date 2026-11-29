// Render the production views with fictional data; never starts the backend,
// reads the user's display, connects to a phone or brings a window forward.
import AppKit
import SwiftUI
import CoreImage

final class DemoProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = Data("""
        {"files":[{"id":"/sdcard/Download/演示图片.png","name":"演示图片.png","directory":false},{"id":"/sdcard/Download/使用说明.pdf","name":"使用说明.pdf","directory":false}]}
        """.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct ScreenshotExport {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        URLProtocol.registerClass(DemoProtocol.self)
        let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "docs/screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = DeskModel()
        let scanner = ScannerController()
        model.ready = true
        model.port = 1 // All URLSession requests are intercepted by DemoProtocol.
        model.connectionMode = 1
        model.state.alias = "LinkDesk · Demo Mac"
        model.state.downloadDirectory = "/Users/demo/Downloads/LinkDesk"
        model.state.lanReady = true
        model.state.wireless = [Phone(id: "demo-android", name: "Android 演示设备", status: "device", transport: "wifi")]
        model.state.mirroring = ["demo-android"]
        model.state.mirrorSessions = [MirrorSession(id: "demo-android", pid: 0, pinned: true)]
        model.selectedDevice = "demo-android"
        model.recipient = "adb:demo-android"
        scanner.permitted = true
        try save(MainView(model: model, scanner: scanner), size: CGSize(width: 960, height: 760), name: "connection", directory: directory)

        model.tab = 1
        model.state.jobs = [
            Job(id: "demo-send", title: "Mac → 手机 · 演示视频.mp4", detail: "正在发送到手机 Download 文件夹", status: "running", progress: 0.64, kind: "transfer", bytesDone: 67108864, bytesTotal: 104857600, rate: 12582912, retryable: false, savedPaths: nil),
            Job(id: "demo-receive", title: "手机 → Mac · 演示图片.png", detail: "已保存到 Downloads/LinkDesk", status: "done", progress: 1, kind: "transfer", bytesDone: 2097152, bytesTotal: 2097152, rate: nil, retryable: false, savedPaths: ["/Users/demo/Downloads/LinkDesk/演示图片.png"])
        ]
        try save(MainView(model: model, scanner: scanner), size: CGSize(width: 960, height: 1030), name: "transfers", directory: directory)
        try save(ShortcutWidgetView().padding(16).background(paper), size: CGSize(width: 344, height: 164), name: "widget", directory: directory)
        try save(VStack(alignment: .leading, spacing: 20) {
            Text("移入屏幕边缘，展开快捷入口").font(.system(size: 17, weight: .semibold))
            HStack(spacing: 24) {
                LauncherGrip(edge: .right).frame(width: 14, height: 58)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                LauncherView(model: model).frame(width: 269, height: 66)
            }
            Text("移开约半秒收起 · 拖到边缘自动贴靠 · 可贴靠四边").font(.system(size: 12)).foregroundStyle(.secondary)
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).background(paper), size: CGSize(width: 490, height: 210), name: "launcher", directory: directory)

        let canvas = NSView(frame: CGRect(x: 0, y: 0, width: 480, height: 490))
        let qr = makeQRImage("https://example.com/linkdesk-demo")!
        let background = ActionHostingView(rootView: VStack(spacing: 16) {
            Text("二维码演示").font(.system(size: 19, weight: .semibold))
            Image(nsImage: qr).interpolation(.none).resizable().frame(width: 184, height: 184).padding(18).background(.white, in: RoundedRectangle(cornerRadius: 12))
            Text("example.com · 示例链接").font(.system(size: 12)).foregroundStyle(.secondary)
        }.frame(width: 480, height: 490).background(Color(red: 0.90, green: 0.94, blue: 0.93)))
        background.frame = canvas.bounds
        let glass = ScanGlass(frame: CGRect(x: 60, y: 55, width: 360, height: 380))
        let bar = ActionHostingView(rootView: ScanBar(scanner: scanner).preferredColorScheme(.light))
        bar.frame = CGRect(x: 9, y: 333, width: 342, height: 38)
        glass.addSubview(bar)
        let footer = ActionHostingView(rootView: ScanFooter(scanner: scanner).preferredColorScheme(.light))
        footer.frame = CGRect(x: 14, y: 12, width: 332, height: 25)
        glass.addSubview(footer)
        glass.setPhase(.stopped)
        // Render the transparent chrome separately: its .copy clear operation
        // must not erase the already rendered example page in a shared bitmap.
        let page = try bitmap(background)
        glass.setFrameOrigin(.zero)
        let chrome = try bitmap(glass)
        let composite = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 960, pixelsHigh: 980, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        composite.size = canvas.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: composite)
        page.draw(in: canvas.bounds)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: glass.bounds.insetBy(dx: 4, dy: 4).offsetBy(dx: 60, dy: 55), xRadius: 13, yRadius: 13).addClip()
        chrome.draw(in: CGRect(x: 60, y: 55, width: 360, height: 380))
        NSGraphicsContext.restoreGraphicsState()
        // AppKit's offscreen window backing flattens a .copy clear to black.
        // Composite the example page through the production aperture geometry.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: glass.scanRect.offsetBy(dx: 60, dy: 55), xRadius: 10, yRadius: 10).addClip()
        page.draw(in: canvas.bounds)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        try composite.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("scanner.png"))
        print("Rendered scanner.png")
    }
    @MainActor static func save<V: View>(_ view: V, size: CGSize, name: String, directory: URL) throws {
        let host = ActionHostingView(rootView: view.preferredColorScheme(.light))
        host.frame = CGRect(origin: .zero, size: size)
        try saveView(host, name: name, directory: directory)
    }
    @MainActor static func saveView(_ view: NSView, name: String, directory: URL) throws {
        let bitmap = try bitmap(view)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("No PNG for " + name) }
        try png.write(to: directory.appendingPathComponent(name + ".png"))
        print("Rendered " + name + ".png")
    }
    @MainActor static func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.appearance = NSAppearance(named: .aqua)
        // The window is deliberately never ordered on screen.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("No bitmap") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        window.contentView = nil
        window.close()
        return bitmap
    }
}
