import AppKit
import SwiftUI

enum LauncherEdge: String, CaseIterable {
    case left, right, top, bottom
    var title: String {
        switch self { case .left: return "左侧"; case .right: return "右侧"; case .top: return "顶部"; case .bottom: return "底部" }
    }
    var vertical: Bool { self == .left || self == .right }
}

// All coordinates are screen points, including displays left of the main one.
struct LauncherPlacement {
    static let expandedSize = CGSize(width: 269, height: 66)
    static func clamped(_ frame: CGRect, to screen: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, screen.width), height: min(frame.height, screen.height))
        return CGRect(x: max(screen.minX, min(frame.minX, screen.maxX - size.width)),
                      y: max(screen.minY, min(frame.minY, screen.maxY - size.height)), width: size.width, height: size.height)
    }
    static func expanded(_ frame: CGRect, edge: LauncherEdge, screen: CGRect) -> CGRect {
        var result = clamped(CGRect(origin: frame.origin, size: expandedSize), to: screen)
        switch edge {
        case .left: result.origin.x = screen.minX
        case .right: result.origin.x = screen.maxX - result.width
        case .top: result.origin.y = screen.maxY - result.height
        case .bottom: result.origin.y = screen.minY
        }
        return result
    }
    static func collapsed(_ frame: CGRect, edge: LauncherEdge, screen: CGRect) -> CGRect {
        let size = edge.vertical ? CGSize(width: 14, height: 58) : CGSize(width: 72, height: 14)
        var result = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        switch edge {
        case .left: result.origin.x = screen.minX
        case .right: result.origin.x = screen.maxX - size.width
        case .top: result.origin.y = screen.maxY - size.height
        case .bottom: result.origin.y = screen.minY
        }
        return clamped(result, to: screen)
    }
    static func nearbyEdge(_ frame: CGRect, screen: CGRect, threshold: CGFloat = 28) -> LauncherEdge? {
        let distances: [(LauncherEdge, CGFloat)] = [(.left, abs(frame.minX - screen.minX)), (.right, abs(frame.maxX - screen.maxX)),
                                                   (.top, abs(frame.maxY - screen.maxY)), (.bottom, abs(frame.minY - screen.minY))]
        guard let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 <= threshold else { return nil }
        return nearest.0
    }
    static func selfTest() {
        for screen in [CGRect(x: 0, y: 25, width: 1440, height: 850), CGRect(x: -1920, y: -200, width: 1920, height: 1080)] {
            for edge in LauncherEdge.allCases {
                let proposed = CGRect(x: screen.maxX + 400, y: screen.minY - 200, width: 269, height: 66)
                let open = expanded(proposed, edge: edge, screen: screen)
                let grip = collapsed(open, edge: edge, screen: screen)
                precondition(screen.contains(open) && screen.contains(grip))
                precondition(grip.width < open.width && grip.height < open.height)
                precondition(nearbyEdge(open, screen: screen) != nil)
                let again = expanded(open, edge: edge, screen: screen)
                precondition(open == again)
            }
            let middle = CGRect(x: screen.midX - 134, y: screen.midY - 33, width: 269, height: 66)
            precondition(nearbyEdge(middle, screen: screen) == nil)
        }
        print("PASS: launcher four edges, compact hit bounds, clamping, negative display origins and floating placement")
    }
}

final class LauncherTrackingView: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    private var tracking: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}

@MainActor final class LauncherDockController: ObservableObject {
    @Published private(set) var expanded = true
    @Published private(set) var edge: LauncherEdge? = .right
    private weak var panel: NSPanel?
    private var expandedFrame = CGRect.zero
    private var adjusting = false
    private var menuTracking = false
    private var collapseTask: Task<Void, Never>?
    private var moveTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(panel: NSPanel, model: DeskModel) {
        self.panel = panel
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: "launcherExpandedFrame") ?? defaults.string(forKey: "launcherFrame")
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        expandedFrame = saved.map(NSRectFromString) ?? CGRect(x: screen.maxX - 269, y: screen.midY - 33, width: 269, height: 66)
        if let stored = defaults.string(forKey: "launcherDockEdge") { edge = LauncherEdge(rawValue: stored) }
        let view = LauncherTrackingView(frame: CGRect(origin: .zero, size: LauncherPlacement.expandedSize))
        let host = ActionHostingView(rootView: LauncherDockView(model: model, dock: self).firstClickActions().preferredColorScheme(.light))
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        view.onEnter = { [weak self] in self?.expand() }
        view.onExit = { [weak self] in self?.scheduleCollapse() }
        panel.contentView = view
        expanded = edge == nil
        applyFrame()
        observe(NSWindow.didMoveNotification, object: panel) { [weak self] in self?.windowMoved() }
        observe(NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.applyFrame() }
        observe(NSMenu.didBeginTrackingNotification) { [weak self] in self?.menuTracking = true; self?.collapseTask?.cancel() }
        observe(NSMenu.didEndTrackingNotification) { [weak self] in self?.menuTracking = false; self?.scheduleCollapse() }
    }
    private func observe(_ name: Notification.Name, object: AnyObject? = nil, action: @escaping @MainActor () -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        })
    }
    private var screen: CGRect {
        let screens = NSScreen.screens.map(\.visibleFrame)
        return screens.max { $0.intersection(expandedFrame).area < $1.intersection(expandedFrame).area }
            .flatMap { $0.intersects(expandedFrame) ? $0 : nil } ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
    private func applyFrame() {
        guard let panel else { return }
        let display = screen
        expandedFrame = edge.map { LauncherPlacement.expanded(expandedFrame, edge: $0, screen: display) }
            ?? LauncherPlacement.clamped(CGRect(origin: expandedFrame.origin, size: LauncherPlacement.expandedSize), to: display)
        let frame = !expanded && edge != nil ? LauncherPlacement.collapsed(expandedFrame, edge: edge!, screen: display) : expandedFrame
        adjusting = true
        // Resize the actual window, so a collapsed launcher cannot intercept
        // clicks in the empty area formerly occupied by its buttons.
        panel.setFrame(frame, display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
        adjusting = false
    }
    func show() {
        expanded = edge == nil
        applyFrame()
        panel?.orderFrontRegardless()
        UserDefaults.standard.set(true, forKey: "launcherVisible")
    }
    func hide() {
        collapseTask?.cancel()
        panel?.orderOut(nil)
        UserDefaults.standard.set(false, forKey: "launcherVisible")
        persist()
    }
    func expand() {
        collapseTask?.cancel()
        guard !expanded else { return }
        expanded = true
        applyFrame()
    }
    func collapse() {
        collapseTask?.cancel()
        guard edge != nil else { return }
        expanded = false
        applyFrame()
    }
    func dock(to edge: LauncherEdge) {
        self.edge = edge
        expanded = true
        applyFrame()
        persist()
        scheduleCollapse()
    }
    func scheduleCollapse() {
        collapseTask?.cancel()
        guard edge != nil else { return }
        collapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard !Task.isCancelled, let self, let panel = self.panel, panel.isVisible else { return }
            if NSEvent.pressedMouseButtons != 0 || self.menuTracking { self.scheduleCollapse(); return }
            guard !panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) else { return }
            self.collapse()
        }
    }
    private func windowMoved() {
        guard !adjusting, expanded, let panel, panel.frame.size == LauncherPlacement.expandedSize else { return }
        moveTask?.cancel()
        collapseTask?.cancel()
        moveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self, let panel = self.panel else { return }
            if NSEvent.pressedMouseButtons != 0 { self.windowMoved(); return }
            self.expandedFrame = panel.frame
            self.edge = LauncherPlacement.nearbyEdge(panel.frame, screen: self.screen)
            self.applyFrame()
            self.persist()
            self.scheduleCollapse()
        }
    }
    func persist() {
        UserDefaults.standard.set(NSStringFromRect(expandedFrame), forKey: "launcherExpandedFrame")
        UserDefaults.standard.set(edge?.rawValue ?? "floating", forKey: "launcherDockEdge")
    }
    func stop() {
        collapseTask?.cancel()
        moveTask?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        persist()
    }
}

struct LauncherGrip: View {
    var edge: LauncherEdge
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7).fill(paper)
            Capsule().fill(accent.opacity(0.75)).frame(width: edge.vertical ? 3 : 30, height: edge.vertical ? 26 : 3)
        }.overlay(RoundedRectangle(cornerRadius: 7).stroke(accent.opacity(0.16)).allowsHitTesting(false))
            .contentShape(Rectangle()).help("移入展开 LinkDesk，拖动展开后的手柄可调整位置")
    }
}

struct LauncherDockView: View {
    @ObservedObject var model: DeskModel
    @ObservedObject var dock: LauncherDockController
    var body: some View {
        Group {
            if dock.expanded { LauncherView(model: model) }
            else { Button { dock.expand() } label: { LauncherGrip(edge: dock.edge ?? .right) }.buttonStyle(.plain) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu {
                ForEach(LauncherEdge.allCases, id: \.self) { edge in Button("贴靠屏幕" + edge.title) { dock.dock(to: edge) } }
                Divider()
                Button("隐藏快捷启动条") { dock.hide() }
            }
    }
}
