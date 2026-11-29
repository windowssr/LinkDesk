import AppKit
import SwiftUI
import CoreGraphics

struct PhoneNavigationButtons: View {
    @ObservedObject var model: DeskModel
    let device: String
    var vertical = false
    var body: some View {
        Group {
            if vertical { VStack(spacing: 4) { buttons } }
            else { HStack(spacing: 4) { buttons } }
        }
    }
    @ViewBuilder var buttons: some View {
        navigation("返回", "chevron.left", "back", "返回上一页 · 投屏快捷键 ⌘B")
        navigation("主页", "house", "home", "回到手机桌面 · 投屏快捷键 ⌘H")
        navigation("最近任务", "square.stack.3d.up", "recent", "打开手机最近任务 · 投屏快捷键 ⌘S")
        if let session = model.state.mirrorSessions?.first(where: { $0.id == device }) {
            let pinned = session.pinned == true
            Button { model.toggleMirrorPin(device: device) } label: {
                VStack(spacing: 4) {
                    if model.mirrorPinBusy.contains(device) { ProgressView().controlSize(.small).frame(height: 19) }
                    else { Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 16, weight: .medium)) }
                    Text(pinned ? "已置顶" : "置顶").font(.system(size: 10, weight: .medium))
                }.frame(width: 70, height: 43).contentShape(RoundedRectangle(cornerRadius: 9))
                    .background(accent.opacity(pinned ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(NavigationButtonStyle()).disabled(model.mirrorPinBusy.contains(device))
                .help(pinned ? "取消投屏置顶" : "让投屏窗口保持在其他窗口上方")
        }
    }
    func navigation(_ title: String, _ symbol: String, _ action: String, _ help: String) -> some View {
        Button { model.navigate(action, device: device) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                Text(title).font(.system(size: 10, weight: .medium))
            }.frame(width: 70, height: 43).contentShape(RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(NavigationButtonStyle()).help(help)
            .disabled(model.navigationFeedback[device]?.busy == true || !model.connectedPhones.contains { $0.id == device })
    }
}
struct NavigationButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(accent)
            .background(accent.opacity(configuration.isPressed ? 0.16 : 0.045), in: RoundedRectangle(cornerRadius: 9))
            .modifier(ButtonHitArea())
    }
}
@MainActor final class NavigationLayout: ObservableObject { @Published var vertical = false }
struct PhoneNavigationDock: View {
    @ObservedObject var model: DeskModel
    @ObservedObject var layout: NavigationLayout
    let device: String
    var body: some View {
        VStack(spacing: 5) {
            PhoneNavigationButtons(model: model, device: device, vertical: layout.vertical)
            let feedback = model.navigationFeedback[device]
            HStack(spacing: 4) {
                if feedback?.busy == true { ProgressView().controlSize(.mini) }
                Text(feedback?.text ?? "手机导航").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(feedback?.failed == true ? Color.orange : ink.opacity(0.55))
                    .lineLimit(1).help(feedback?.text ?? "跟随投屏窗口显示")
            }.frame(height: 12)
        }.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(paper, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.black.opacity(0.09)).allowsHitTesting(false))
    }
}

struct NavigationPlacement {
    let frame: CGRect
    let vertical: Bool
    static func beside(_ mirror: CGRect, screen: CGRect) -> NavigationPlacement {
        let horizontal = CGSize(width: 308, height: 76)
        let vertical = CGSize(width: 86, height: 222)
        let gap: CGFloat = 8
        let x = max(screen.minX, min(mirror.midX - horizontal.width / 2, screen.maxX - horizontal.width))
        if mirror.minY - gap - horizontal.height >= screen.minY {
            return Self(frame: CGRect(origin: CGPoint(x: x, y: mirror.minY - gap - horizontal.height), size: horizontal), vertical: false)
        }
        if mirror.maxY + gap + horizontal.height <= screen.maxY {
            return Self(frame: CGRect(origin: CGPoint(x: x, y: mirror.maxY + gap), size: horizontal), vertical: false)
        }
        let y = max(screen.minY, min(mirror.midY - vertical.height / 2, screen.maxY - vertical.height))
        if mirror.maxX + gap + vertical.width <= screen.maxX {
            return Self(frame: CGRect(origin: CGPoint(x: mirror.maxX + gap, y: y), size: vertical), vertical: true)
        }
        if mirror.minX - gap - vertical.width >= screen.minX {
            return Self(frame: CGRect(origin: CGPoint(x: mirror.minX - gap - vertical.width, y: y), size: vertical), vertical: true)
        }
        return Self(frame: CGRect(origin: CGPoint(x: x, y: screen.minY + 10), size: horizontal), vertical: false)
    }
    static func selfTest() {
        let screen = CGRect(x: 0, y: 25, width: 1200, height: 875)
        let below = beside(CGRect(x: 300, y: 180, width: 340, height: 680), screen: screen)
        precondition(!below.vertical && below.frame.maxY < 180 && screen.contains(below.frame))
        let above = beside(CGRect(x: 300, y: 25, width: 340, height: 680), screen: screen)
        precondition(!above.vertical && above.frame.minY > 705 && screen.contains(above.frame))
        let side = beside(CGRect(x: 300, y: 25, width: 340, height: 875), screen: screen)
        precondition(side.vertical && side.frame.minX > 640 && screen.contains(side.frame))
        let full = beside(screen, screen: screen)
        precondition(screen.contains(full.frame))
        let second = CGRect(x: -1440, y: -200, width: 1440, height: 900)
        precondition(second.contains(beside(CGRect(x: -1430, y: -180, width: 400, height: 850), screen: second).frame))
        print("PASS: navigation dock below / above / beside / fullscreen / secondary display stays visible")
    }
}

@MainActor final class MirrorControlsController {
    @MainActor private class Entry {
        let panel: FloatingPanel
        let layout = NavigationLayout()
        init(model: DeskModel, device: String) {
            panel = FloatingPanel(contentRect: CGRect(x: 0, y: 0, width: 308, height: 76), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "LinkDesk 手机导航"
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .floating
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.contentView = ActionHostingView(rootView: PhoneNavigationDock(model: model, layout: layout, device: device).firstClickActions().preferredColorScheme(.light))
        }
    }
    weak var model: DeskModel?
    private var sessions: [MirrorSession] = []
    private var entries: [String: Entry] = [:]
    private var timer: Timer?
    var windowNumbers: [Int] { entries.values.map { $0.panel.windowNumber } }
    init(model: DeskModel) { self.model = model }
    func update(_ current: [MirrorSession]) {
        sessions = current
        for id in Array(entries.keys) where !current.contains(where: { $0.id == id }) {
            entries[id]?.panel.orderOut(nil)
            entries[id]?.panel.contentView = nil
            entries[id]?.panel.close()
            entries.removeValue(forKey: id)
        }
        if current.isEmpty { timer?.invalidate(); timer = nil; return }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.followWindows() }
            }
        }
        followWindows()
    }
    private func followWindows() {
        guard let model else { return }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        for session in sessions {
            if entries[session.id] == nil { entries[session.id] = Entry(model: model, device: session.id) }
            guard let entry = entries[session.id] else { continue }
            guard session.pinned == true || activePID == session.pid || (activePID == ProcessInfo.processInfo.processIdentifier && entry.panel.isKeyWindow) else {
                entry.panel.orderOut(nil)
                continue
            }
            let candidate = windows.filter {
                let layer = ($0[kCGWindowLayer as String] as? NSNumber)?.intValue
                return ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == session.pid &&
                    (layer == 0 || layer == Int(NSWindow.Level.floating.rawValue))
            }.compactMap { info -> CGRect? in
                guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.width > 100, rect.height > 100 else { return nil }
                return CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
            }.max { $0.width * $0.height < $1.width * $1.height }
            // Window bounds and PID are available without reading screen contents.
            // No on-screen window means the mirror is minimized, closed or still starting.
            guard let candidate else { entry.panel.orderOut(nil); continue }
            guard let screen = NSScreen.screens.max(by: {
                $0.visibleFrame.intersection(candidate).area < $1.visibleFrame.intersection(candidate).area
            }) else { continue }
            let placement = NavigationPlacement.beside(candidate, screen: screen.visibleFrame)
            entry.layout.vertical = placement.vertical
            if entry.panel.frame != placement.frame { entry.panel.setFrame(placement.frame, display: true) }
            if !entry.panel.isVisible { entry.panel.orderFrontRegardless() }
        }
    }
    func stop() {
        timer?.invalidate(); timer = nil
        entries.values.forEach { $0.panel.orderOut(nil); $0.panel.contentView = nil; $0.panel.close() }
        entries.removeAll(); sessions.removeAll()
    }
}
