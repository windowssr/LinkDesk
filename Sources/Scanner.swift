import AppKit
import SwiftUI
import ScreenCaptureKit
import Vision
import CoreImage
import QuartzCore

@MainActor final class ScannerController: ObservableObject {
    @Published var result = ""
    @Published var handingToWeChat = false
    @Published var status = "拖动顶栏，对准二维码"
    @Published var permitted = CGPreflightScreenCaptureAccess()
    weak var model: DeskModel?
    var window: FloatingPanel?
    var resultWindow: FloatingPanel?
    var glass: ScanGlass?
    var timer: Timer?
    var busy = false
    var lastImage: CGImage?
    var generation = 0
    var captureBlocked = false
    var captureConfirmed = false
    private let captureWorker = CaptureWorkerClient()
    private var activationObservers: [NSObjectProtocol] = []
    init() {
        activationObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pauseForOtherApp() }
        })
        activationObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true, self.result.isEmpty, !self.captureBlocked, self.timer == nil else { return }
                self.resume()
            }
        })
    }
    private func pauseForOtherApp() {
        guard window?.isVisible == true, result.isEmpty else { return }
        generation += 1
        timer?.invalidate()
        timer = nil
        captureWorker.stop()
        status = "取景已暂停 · 点击扫码框继续"
        glass?.setPhase(.waiting)
    }
    var webURL: URL? {
        guard let url = URL(string: result.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }
    func open() {
        model?.coordinator?.mainWindow?.orderOut(nil)
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            traceWindow()
            return
        }
        if window == nil {
            let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 380), styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
            panel.title = "LinkDesk 扫码框"
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.minSize = NSSize(width: 320, height: 340)
            panel.isReleasedWhenClosed = false
            let view = ScanGlass(frame: NSRect(x: 0, y: 0, width: 360, height: 380))
            view.onClose = { [weak self] in self?.close() }
            let bar = ActionHostingView(rootView: ScanBar(scanner: self).firstClickActions().preferredColorScheme(.light))
            bar.frame = NSRect(x: 9, y: 333, width: 342, height: 38)
            bar.autoresizingMask = [.width, .minYMargin]
            view.addSubview(bar)
            let footer = ActionHostingView(rootView: ScanFooter(scanner: self).firstClickActions().preferredColorScheme(.light))
            footer.frame = NSRect(x: 14, y: 12, width: 332, height: 25)
            footer.autoresizingMask = [.width, .maxYMargin]
            view.addSubview(footer)
            panel.contentView = view
            panel.center()
            panel.setFrameAutosaveName("LinkDesk.Scanner")
            panel.setFrameUsingName("LinkDesk.Scanner")
            if panel.frame.height < 340 { panel.setContentSize(NSSize(width: max(panel.frame.width, 320), height: 380)) }
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { panel.center() }
            window = panel
            glass = view
        }
        resume()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        traceWindow()
        permitted = captureConfirmed || CGPreflightScreenCaptureAccess()
        if !permitted {
            status = "正在检测屏幕访问…"
        }
    }
    private func traceWindow() {
        guard let window, let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let detail = "frame=\(NSStringFromRect(window.frame)) visible=\(window.isVisible) key=\(window.isKeyWindow) screen=\(String(describing: window.screen?.frame)) phase=\(String(describing: glass?.phase))"
        try? detail.write(to: support.appendingPathComponent("LinkDesk/scanner-window.log"), atomically: true, encoding: .utf8)
    }
    func resume() {
        generation += 1
        captureBlocked = false
        result = ""
        lastImage = nil
        resultWindow?.orderOut(nil)
        status = permitted ? "拖动顶栏，对准二维码" : "正在检测屏幕访问…"
        glass?.setPhase(permitted ? .scanning : .waiting)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.capture() }
        }
    }
    func close() {
        generation += 1
        timer?.invalidate()
        timer = nil
        captureWorker.stop()
        glass?.setPhase(.stopped)
        window?.orderOut(nil)
        resultWindow?.orderOut(nil)
    }
    func askPermission() {
        captureBlocked = false
        status = "正在重新检测屏幕访问…"
        if timer == nil { resume() }
        Task { await capture() }
    }
    func openPermissions() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    func screenImage() async throws -> CGImage {
        guard let window, window.isVisible, let glass else { throw ScannerError.noFrame }
        // NSWindow is bottom-left based. ScreenCaptureKit sourceRect is
        // top-left based relative to the selected display, in points.
        let local = glass.scanRect
        let global = window.convertToScreen(local)
        guard let screen = NSScreen.screens.max(by: {
            $0.frame.intersection(global).area < $1.frame.intersection(global).area
        }), let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { throw ScannerError.noFrame }
        let clipped = global.intersection(screen.frame)
        guard clipped.width > 20, clipped.height > 20 else { throw ScannerError.noFrame }
        var excludedIDs = [window.windowNumber]
        if let resultWindow { excludedIDs.append(resultWindow.windowNumber) }
        if let launcher = model?.coordinator?.launcher { excludedIDs.append(launcher.windowNumber) }
        excludedIDs.append(contentsOf: model?.coordinator?.mirrorControls?.windowNumbers ?? [])
        let region = CaptureRegion(display: screenID,
                                   rect: CGRect(x: clipped.minX - screen.frame.minX, y: screen.frame.maxY - clipped.maxY, width: clipped.width, height: clipped.height),
                                   scale: screen.backingScaleFactor, excludedWindows: excludedIDs)
        return try await captureWorker.capture(region)
    }
    func capture() async {
        guard NSApp.isActive, !busy, !captureBlocked, result.isEmpty, let window, window.isVisible, let glass else { return }
        busy = true
        let currentGeneration = generation
        defer { busy = false }
        do {
            let image = try await screenImage()
            guard generation == currentGeneration, window.isVisible else { return }
            captureConfirmed = true
            permitted = true
            let text = try Self.decode(image)
            if let text { found(text, image: image) }
            else { status = "正在扫描 · 对准二维码"; glass.setPhase(.scanning) }
        } catch {
            guard generation == currentGeneration, window.isVisible else { return }
            let failure = error as NSError
            if failure.domain == SCStreamErrorDomain && failure.code == -3801 {
                permitted = false
                captureConfirmed = false
                captureBlocked = true
                timer?.invalidate()
                timer = nil
                status = "系统尚未允许本次取景 · 可重新检测"
            } else {
                status = "暂时无法读取画面 · 正在重试"
            }
            if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                try? "\(failure.domain) [\(failure.code)] \(failure.localizedDescription)".write(to: support.appendingPathComponent("LinkDesk/scanner-capture.log"), atomically: true, encoding: .utf8)
            }
            glass.setPhase(.waiting)
        }
    }
    nonisolated static func decode(_ image: CGImage) throws -> String? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results?.compactMap(\.payloadStringValue).first
    }
    func found(_ text: String, image: CGImage) {
        timer?.invalidate()
        result = text
        lastImage = image
        glass?.setPhase(.success)
        status = "识别成功 · 已暂停截图"
        let revision = generation
        if window?.isVisible == true {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard generation == revision, !result.isEmpty, window?.isVisible == true else { return }
                showResult()
            }
        } else { showResult() }
    }
    func showResult() {
        if let model {
            if resultWindow == nil {
                let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 420), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
                panel.title = "扫码结果"
                panel.level = .floating
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.contentView = ActionHostingView(rootView: QRResultView(scanner: self, model: model).padding(20).frame(width: 430, height: 420).background(paper).firstClickActions().preferredColorScheme(.light))
                resultWindow = panel
            }
            if let frame = window?.frame, window?.isVisible == true {
                let screen = window?.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
                let size = resultWindow!.frame.size
                let proposedX = frame.maxX + 15
                let x = proposedX + size.width < screen.maxX ? proposedX : max(screen.minX, frame.minX - size.width - 15)
                resultWindow?.setFrameOrigin(NSPoint(x: x, y: max(screen.minY, min(frame.maxY - size.height, screen.maxY - size.height))))
            } else { resultWindow?.center() }
            resultWindow?.title = result.isEmpty ? "手机微信识别" : "扫码结果"
            resultWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    func chooseImage() {
        let panel = NSOpenPanel()
        panel.title = "选择含有二维码的图片"
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .gif]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw ScannerError.invalidImage }
            guard let text = try Self.decode(image) else { throw ScannerError.noCode }
            found(text, image: image)
        } catch { model?.error = error.localizedDescription }
    }
    func sendImageToPhone() {
        guard let image = lastImage, let model else { return }
        close()
        model.coordinator?.mainWindow?.orderOut(nil)
        guard !model.selectedPhoneID.isEmpty else { report("请先通过 USB 或无线调试连接安卓手机。", failed: true); return }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LinkDesk-QR-\(UUID().uuidString).png")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            model.tempFiles.append(url)
            model.action("/send-usb", ["device": model.selectedPhoneID, "paths": [url.path]], success: "二维码图片正在发到手机 Download 文件夹；在对应应用中从相册识别。")
            status = "正在发送二维码图片到手机"
            report(status)
        } catch { report(error.localizedDescription, failed: true) }
    }
    private func report(_ text: String, failed: Bool = false) {
        status = text
        if failed { model?.error = text }
        else { model?.message = text }
        model?.coordinator?.showNotice(text, failed: failed)
    }
    func handToWeChat(currentFrame: Bool = false) {
        guard !handingToWeChat, let model else { return }
        model.coordinator?.mainWindow?.orderOut(nil)
        let storedImage = currentFrame ? nil : lastImage
        if !currentFrame { close() }
        guard !model.selectedPhoneID.isEmpty else {
            close()
            model.tab = 0
            report("请先连接安卓手机，再交给手机微信识别。", failed: true)
            return
        }
        let device = model.selectedPhoneID
        model.error = ""
        if currentFrame { result = ""; lastImage = nil }
        handingToWeChat = true
        timer?.invalidate()
        timer = nil
        generation += 1
        let captureGeneration = generation
        status = "正在准备微信识别…"
        glass?.setPhase(.waiting)
        Task { @MainActor in
            defer { handingToWeChat = false }
            do {
                let image: CGImage
                if let stored = storedImage { image = stored }
                else {
                    image = try await screenImage()
                    guard generation == captureGeneration else { return }
                    captureConfirmed = true
                    permitted = true
                    lastImage = image
                }
                if currentFrame { close() }
                guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw ScannerError.invalidImage }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("LinkDesk-WeChat-\(UUID().uuidString).png")
                try data.write(to: file, options: [.atomic, .completeFileProtection])
                model.tempFiles.append(file)
                report("正在交给手机微信识别，可在投屏窗口中查看结果。")
                struct Started: Decodable { let job: String }
                let started = try JSONDecoder().decode(Started.self, from: await model.request("/wechat/scan", body: ["device": device, "path": file.path]))
                var focusedMirror = false
                for _ in 0..<150 {
                    await model.refresh()
                    if let job = model.state.jobs.first(where: { $0.id == started.job }) {
                        status = job.detail
                        model.message = job.detail
                        if job.progress >= 0.35 && !focusedMirror,
                           let mirror = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "local.linkdesk.mirror" }) {
                            mirror.activate(options: [.activateAllWindows])
                            focusedMirror = true
                        }
                        if job.status != "running" {
                            report(job.detail, failed: job.status == "error")
                            return
                        }
                    }
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                status = "请在投屏窗口中查看微信处理进度。"
            } catch {
                if generation == captureGeneration { close() }
                report(error.localizedDescription, failed: true)
            }
        }
    }
    nonisolated static func selfTest() {
        do {
            let expected = "https://example.com/linkdesk-test?text=\u{4e2d}\u{6587}&id=2026"
            let filter = CIFilter(name: "CIQRCodeGenerator")!
            filter.setValue(Data(expected.utf8), forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            let qr = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 9, y: 9))
            let white = CIImage(color: CIColor.white).cropped(to: qr.extent.insetBy(dx: -36, dy: -36))
            let composed = qr.composited(over: white)
            let image = CIContext().createCGImage(composed, from: composed.extent)!
            let decoded = try decode(image)
            guard decoded == expected else { print("FAIL: QR round-trip"); exit(1) }
            let path = "/private/tmp/linkdesk-qr-test.png"
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
            print("PASS: Vision QR round-trip (URL + Chinese); fixture: \(path)")
        } catch { print("FAIL: \(error)"); exit(1) }
    }
}

enum ScannerError: LocalizedError {
    case invalidImage, noCode, noFrame
    var errorDescription: String? {
        switch self {
        case .invalidImage: return "无法读取这张图片。"
        case .noCode: return "图片中没有识别到二维码，请试试更清晰的原图。"
        case .noFrame: return "请打开扫码框，将完整二维码放进透明取景区。"
        }
    }
}
extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

struct ScanBar: View {
    @ObservedObject var scanner: ScannerController
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "qrcode.viewfinder").font(.system(size: 13)).foregroundStyle(accent)
            Text(scanner.result.isEmpty ? "拖动此处 · 对准二维码" : "识别成功").font(.system(size: 11, weight: .medium)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).overlay(DragArea())
            if !scanner.permitted {
                Button("重新检测") { scanner.askPermission() }.buttonStyle(TextActionButton()).font(.system(size: 11))
            } else if !scanner.result.isEmpty {
                Button { scanner.resume() } label: { Image(systemName: "arrow.clockwise").frame(width: 28, height: 28).contentShape(Rectangle()) }.buttonStyle(PlainActionButton()).help("继续扫码")
            }
            Button { scanner.close() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 28, height: 28).contentShape(Rectangle()) }.buttonStyle(PlainActionButton()).help("关闭扫码框")
        }.padding(.horizontal, 14).frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(ink)
    }
}

struct ScanFooter: View {
    @ObservedObject var scanner: ScannerController
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: !scanner.result.isEmpty ? "checkmark.circle.fill" : scanner.permitted ? "viewfinder" : "lock.circle")
                .foregroundStyle(!scanner.result.isEmpty || scanner.permitted ? accent : Color.orange)
            Text(scanner.status).font(.system(size: 10, weight: .medium)).lineLimit(1)
            Spacer(minLength: 5)
            Button(scanner.handingToWeChat ? "处理中…" : "微信识别") { scanner.handToWeChat(currentFrame: true) }
                .buttonStyle(TextActionButton()).font(.system(size: 10, weight: .semibold)).foregroundStyle(accent)
                .disabled(scanner.handingToWeChat).help("把框内截图交给已连接手机上的微信")
        }.padding(.horizontal, 11).frame(height: 25)
            .foregroundStyle(ink.opacity(0.8))
            .frame(maxWidth: .infinity)
    }
}

enum ScanPhase { case stopped, waiting, scanning, success }
final class ScanGlass: NSView {
    private(set) var phase: ScanPhase = .stopped
    var onClose: (() -> Void)?
    private let scanSurface = CALayer()
    private let sweep = CALayer()
    private let glow = CAGradientLayer()
    private let scanLine = CAGradientLayer()
    private let seal = CALayer()
    private let disk = CAShapeLayer()
    private let check = CAShapeLayer()
    private let ripple = CAShapeLayer()
    private var layoutSize = CGSize.zero
    private let teal = NSColor(red: 0.04, green: 0.55, blue: 0.45, alpha: 1)
    var scanRect: CGRect { CGRect(x: 14, y: 40, width: max(1, bounds.width - 28), height: max(1, bounds.height - 96)) }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        scanSurface.masksToBounds = true
        scanSurface.cornerRadius = 10
        layer?.addSublayer(scanSurface)
        scanSurface.addSublayer(sweep)
        glow.colors = [teal.withAlphaComponent(0.18).cgColor, teal.withAlphaComponent(0).cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0)
        glow.endPoint = CGPoint(x: 0.5, y: 1)
        sweep.addSublayer(glow)
        scanLine.colors = [teal.withAlphaComponent(0).cgColor, teal.cgColor, teal.withAlphaComponent(0).cgColor]
        scanLine.startPoint = CGPoint(x: 0, y: 0.5)
        scanLine.endPoint = CGPoint(x: 1, y: 0.5)
        scanLine.shadowColor = teal.cgColor
        scanLine.shadowOpacity = 0.7
        scanLine.shadowRadius = 5
        sweep.addSublayer(scanLine)
        scanSurface.addSublayer(ripple)
        scanSurface.addSublayer(seal)
        seal.addSublayer(disk)
        seal.addSublayer(check)
        disk.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 78, height: 78), transform: nil)
        disk.fillColor = teal.cgColor
        disk.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        disk.lineWidth = 4
        disk.shadowColor = teal.cgColor
        disk.shadowOpacity = 0.23
        disk.shadowRadius = 10
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 21, y: 39))
        path.addLine(to: CGPoint(x: 34, y: 26))
        path.addLine(to: CGPoint(x: 58, y: 52))
        check.path = path
        check.fillColor = NSColor.clear.cgColor
        check.strokeColor = NSColor.white.cgColor
        check.lineWidth = 5
        check.lineCap = .round
        check.lineJoin = .round
        ripple.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 78, height: 78), transform: nil)
        ripple.fillColor = teal.withAlphaComponent(0.10).cgColor
        ripple.strokeColor = teal.withAlphaComponent(0.45).cgColor
        ripple.lineWidth = 2
        sweep.isHidden = true
        seal.isHidden = true
        ripple.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layout() {
        super.layout()
        guard layoutSize != bounds.size else { return }
        layoutSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scanSurface.frame = scanRect
        sweep.bounds = CGRect(x: 0, y: 0, width: scanRect.width - 18, height: 50)
        sweep.anchorPoint = CGPoint(x: 0.5, y: 0)
        glow.frame = sweep.bounds
        scanLine.frame = CGRect(x: 0, y: 0, width: sweep.bounds.width, height: 2)
        seal.bounds = CGRect(x: 0, y: 0, width: 78, height: 78)
        seal.position = CGPoint(x: scanRect.width / 2, y: scanRect.height / 2)
        ripple.bounds = seal.bounds
        ripple.position = seal.position
        CATransaction.commit()
        if phase == .scanning { startSweep() }
        needsDisplay = true
    }
    func setPhase(_ next: ScanPhase) {
        guard phase != next else { return }
        phase = next
        needsLayout = true
        layoutSubtreeIfNeeded()
        sweep.removeAllAnimations()
        seal.removeAllAnimations()
        check.removeAllAnimations()
        ripple.removeAllAnimations()
        sweep.isHidden = next != .scanning
        seal.isHidden = next != .success
        ripple.isHidden = next != .success
        needsDisplay = true
        if next == .scanning { startSweep() }
        if next == .success { animateSuccess() }
    }
    private func startSweep() {
        sweep.removeAllAnimations()
        sweep.position = CGPoint(x: scanRect.width / 2, y: scanRect.height / 2)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let movement = CABasicAnimation(keyPath: "position.y")
        movement.fromValue = scanRect.height - 3
        movement.toValue = 3
        movement.duration = 2.5
        movement.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.08, 0.9, 1]
        fade.duration = 2.5
        let group = CAAnimationGroup()
        group.animations = [movement, fade]
        group.duration = 2.5
        group.repeatCount = .infinity
        sweep.add(group, forKey: "scanSweep")
    }
    private func animateSuccess() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.55
        pop.toValue = 1
        pop.mass = 1
        pop.stiffness = 220
        pop.damping = 16
        pop.duration = 0.55
        seal.add(pop, forKey: "successPop")
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.beginTime = CACurrentMediaTime() + 0.12
        draw.duration = 0.33
        draw.fillMode = .backwards
        check.add(draw, forKey: "drawCheck")
        let expand = CABasicAnimation(keyPath: "transform.scale")
        expand.fromValue = 0.9
        expand.toValue = 2.3
        expand.duration = 0.7
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.8
        fade.toValue = 0
        fade.duration = 0.7
        let group = CAAnimationGroup()
        group.animations = [expand, fade]
        group.duration = 0.7
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        ripple.add(group, forKey: "successRipple")
    }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill(using: .copy)
        let rect = scanRect
        // Paint the window chrome as one solid shell and leave only the
        // capture aperture clear, including its rounded corners.
        let shell = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 13, yRadius: 13)
        shell.append(NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10))
        shell.windingRule = .evenOdd
        NSColor(red: 0.97, green: 0.98, blue: 0.975, alpha: 1).setFill()
        shell.fill()
        let color = phase == .waiting ? NSColor.gray : teal
        color.withAlphaComponent(0.22).setStroke()
        let outline = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        outline.lineWidth = 1.5
        color.withAlphaComponent(0.65).setStroke()
        outline.stroke()
        color.setStroke()
        let p = NSBezierPath()
        p.lineWidth = 4
        p.lineCapStyle = .round
        let len: CGFloat = 24
        for (x, y, dx, dy) in [(rect.minX, rect.minY, CGFloat(1), CGFloat(1)), (rect.maxX, rect.minY, -1, 1), (rect.minX, rect.maxY, 1, -1), (rect.maxX, rect.maxY, -1, -1)] {
            p.move(to: NSPoint(x: x + dx * len, y: y))
            p.line(to: NSPoint(x: x, y: y))
            p.line(to: NSPoint(x: x, y: y + dy * len))
        }
        p.stroke()
        let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 13, yRadius: 13)
        color.withAlphaComponent(0.82).setStroke()
        outer.lineWidth = 1.5
        outer.stroke()
        for (x, y) in [(CGFloat(7), CGFloat(7)), (bounds.maxX - 7, 7), (7, bounds.maxY - 7), (bounds.maxX - 7, bounds.maxY - 7)] {
            let handle = NSBezierPath(roundedRect: CGRect(x: x - 4, y: y - 4, width: 8, height: 8), xRadius: 2, yRadius: 2)
            NSColor.white.setFill()
            handle.fill()
            color.setStroke()
            handle.lineWidth = 1.5
            handle.stroke()
        }
    }
    private struct ResizeEdges: OptionSet {
        let rawValue: Int
        static let left = ResizeEdges(rawValue: 1)
        static let right = ResizeEdges(rawValue: 2)
        static let bottom = ResizeEdges(rawValue: 4)
        static let top = ResizeEdges(rawValue: 8)
    }
    private func resizeEdges(at point: NSPoint) -> ResizeEdges {
        var edges: ResizeEdges = []
        if point.x < 12 { edges.insert(.left) }
        if point.x > bounds.maxX - 12 { edges.insert(.right) }
        if point.y < 12 { edges.insert(.bottom) }
        if point.y > bounds.maxY - 12 { edges.insert(.top) }
        return edges
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if bounds.contains(local), !resizeEdges(at: local).isEmpty { return self }
        return super.hitTest(point)
    }
    override func resetCursorRects() {
        let inset: CGFloat = 12
        let corners: [(CGRect, Int)] = [
            (CGRect(x: 0, y: 0, width: inset, height: inset), 0),
            (CGRect(x: bounds.maxX - inset, y: 0, width: inset, height: inset), 1),
            (CGRect(x: 0, y: bounds.maxY - inset, width: inset, height: inset), 2),
            (CGRect(x: bounds.maxX - inset, y: bounds.maxY - inset, width: inset, height: inset), 3)]
        for (rect, corner) in corners {
            if #available(macOS 15.0, *) {
                let positions: [NSCursor.FrameResizePosition] = [.bottomLeft, .bottomRight, .topLeft, .topRight]
                addCursorRect(rect, cursor: .frameResize(position: positions[corner], directions: .all))
            } else { addCursorRect(rect, cursor: .crosshair) }
        }
        addCursorRect(CGRect(x: 0, y: inset, width: inset, height: bounds.height - 2 * inset), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: bounds.maxX - inset, y: inset, width: inset, height: bounds.height - 2 * inset), cursor: .resizeLeftRight)
        addCursorRect(CGRect(x: inset, y: 0, width: bounds.width - 2 * inset, height: inset), cursor: .resizeUpDown)
        addCursorRect(CGRect(x: inset, y: bounds.maxY - inset, width: bounds.width - 2 * inset, height: inset), cursor: .resizeUpDown)
    }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let edges = resizeEdges(at: point)
        if !edges.isEmpty {
            let start = NSEvent.mouseLocation, original = window.frame
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if next.type == .leftMouseUp { break }
                let delta = NSEvent.mouseLocation
                var frame = original
                if edges.contains(.right) { frame.size.width = max(window.minSize.width, original.width + delta.x - start.x) }
                if edges.contains(.left) {
                    frame.size.width = max(window.minSize.width, original.width - delta.x + start.x)
                    frame.origin.x = original.maxX - frame.width
                }
                if edges.contains(.top) { frame.size.height = max(window.minSize.height, original.height + delta.y - start.y) }
                if edges.contains(.bottom) {
                    frame.size.height = max(window.minSize.height, original.height - delta.y + start.y)
                    frame.origin.y = original.maxY - frame.height
                }
                window.setFrame(frame, display: true)
                window.invalidateCursorRects(for: self)
            }
        } else { window.performDrag(with: event) }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?() } else { super.keyDown(with: event) }
    }
}
