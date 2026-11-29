import AppKit
import SwiftUI
import ImageIO

@MainActor final class RemoteMirrorWindow: NSWindowController, NSWindowDelegate {
    private unowned let manager: RemoteManager
    private let canvas = RemoteScreenView()
    private var caption: NSTextField!
    private var pin: NSButton!
    init(manager: RemoteManager) {
        self.manager = manager
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "LinkDesk · 远程手机"; window.minSize = NSSize(width: 320, height: 420); window.isReleasedWhenClosed = false; window.setFrameAutosaveName("LinkDesk.RemoteMirror"); window.center(); window.delegate = self
        canvas.manager = manager
        let content = NSView(); window.contentView = content
        let bar = NSStackView(); bar.orientation = .horizontal; bar.distribution = .fillEqually; bar.spacing = 6
        for (title, symbol, action) in [("返回", "chevron.left", #selector(back)), ("主页", "house", #selector(home)), ("最近任务", "square.3.layers.3d", #selector(recent)), ("输入文字", "keyboard", #selector(text)), ("置顶", "pin", #selector(togglePin))] {
            let button = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!, target: self, action: action); button.bezelStyle = .rounded; button.imagePosition = .imageAbove; button.toolTip = title; bar.addArrangedSubview(button); if title == "置顶" { pin = button }
        }
        caption = NSTextField(wrappingLabelWithString: "正在获取画面…"); caption.font = .systemFont(ofSize: 11); caption.textColor = .secondaryLabelColor; caption.maximumNumberOfLines = 2
        for view in [bar, caption!, canvas] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor, constant: 8), bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8), bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8), bar.heightAnchor.constraint(equalToConstant: 54),
            caption.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6), caption.leadingAnchor.constraint(equalTo: bar.leadingAnchor), caption.trailingAnchor.constraint(equalTo: bar.trailingAnchor), caption.heightAnchor.constraint(equalToConstant: 34),
            canvas.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 6), canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor), canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor), canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func refresh() {
        if !manager.connected { caption.stringValue = "手机连接已断开，正在重连…" }
        else if !manager.accessibility { caption.stringValue = "请在手机中启用 LinkDesk 的远程操作权限，才可查看画面和操作。" }
        else { caption.stringValue = manager.error.isEmpty ? manager.route + " · 省流预览约 2 帧/秒 · 可点击、拖动和滚动" : manager.error }
    }
    func image(_ data: Data) { canvas.setImage(data); if manager.error.isEmpty { refresh() } }
    func showError(_ text: String) { caption.stringValue = text }
    func windowWillClose(_ notification: Notification) { manager.stopStream(); canvas.clear() }
    @objc private func back() { manager.control("back") }
    @objc private func home() { manager.control("home") }
    @objc private func recent() { manager.control("recent") }
    @objc private func text() {
        let alert = NSAlert(); alert.messageText = "发送文字到手机"; alert.informativeText = "先点选手机中的输入框。此操作会替换该输入框的内容。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 55)); field.isEditable = true; field.isSelectable = true; alert.accessoryView = field; alert.addButton(withTitle: "发送"); alert.addButton(withTitle: "取消")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { Task { @MainActor in self?.manager.control("text", fields: ["value": field.stringValue]) } }
        }
    }
    @objc private func togglePin() { let pinned = window?.level != .floating; window?.level = pinned ? .floating : .normal; pin.title = pinned ? "取消置顶" : "置顶"; pin.state = pinned ? .on : .off }
}

@MainActor private final class RemoteScreenView: NSView {
    weak var manager: RemoteManager?
    private var picture: NSImage?
    private var imageRect = NSRect.zero
    private var down: CGPoint?
    private var downAt = Date()
    private var lastScroll = Date.distantPast
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func setImage(_ data: Data) {
        guard data.count <= 1_000_000, let source = CGImageSourceCreateWithData(data as CFData, nil), let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2000] as CFDictionary) else { return }
        picture = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)); needsDisplay = true
    }
    func clear() { picture = nil; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill(); bounds.fill(); imageRect = .zero
        guard let picture else { return }
        let ratio = min(bounds.width / picture.size.width, bounds.height / picture.size.height)
        let size = NSSize(width: picture.size.width * ratio, height: picture.size.height * ratio)
        imageRect = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        picture.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    private func point(_ event: NSEvent) -> CGPoint? {
        let p = convert(event.locationInWindow, from: nil)
        guard imageRect.width > 0, imageRect.contains(p) else { return nil }
        return CGPoint(x: (p.x - imageRect.minX) / imageRect.width, y: (p.y - imageRect.minY) / imageRect.height)
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); down = point(event); downAt = Date() }
    override func mouseUp(with event: NSEvent) {
        defer { down = nil }; guard let from = down, let to = point(event) else { return }
        if hypot(from.x - to.x, from.y - to.y) < 0.015 { manager?.control("tap", fields: ["x": from.x, "y": from.y]) }
        else { manager?.control("swipe", fields: ["x": from.x, "y": from.y, "toX": to.x, "toY": to.y, "duration": min(1000, max(150, Date().timeIntervalSince(downAt) * 1000))]) }
    }
    override func scrollWheel(with event: NSEvent) {
        guard Date().timeIntervalSince(lastScroll) > 0.4, abs(event.scrollingDeltaY) > 0.5 else { return }; lastScroll = Date()
        let start: Double = event.scrollingDeltaY > 0 ? 0.35 : 0.7
        manager?.control("swipe", fields: ["x": 0.5, "y": start, "toX": 0.5, "toY": event.scrollingDeltaY > 0 ? 0.7 : 0.35, "duration": 280])
    }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { manager?.control("back") } else { super.keyDown(with: event) } }
}
