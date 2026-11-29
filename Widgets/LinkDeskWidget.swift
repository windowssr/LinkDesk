import SwiftUI
import WidgetKit

struct ShortcutEntry: TimelineEntry { let date: Date }
struct ShortcutProvider: TimelineProvider {
    func placeholder(in context: Context) -> ShortcutEntry { ShortcutEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (ShortcutEntry) -> Void) { completion(placeholder(in: context)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ShortcutEntry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .never))
    }
}

struct ShortcutWidgetView: View {
    @Environment(\.colorScheme) private var colorScheme
    private var teal: Color {
        colorScheme == .dark ? Color(red: 0.30, green: 0.80, blue: 0.69) : Color(red: 0.04, green: 0.48, blue: 0.42)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(teal)
                Text("LinkDesk").font(.system(size: 14, weight: .semibold))
                Spacer()
                Link(destination: LaunchAction.main.url) {
                    Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }.foregroundStyle(.secondary).accessibilityLabel("打开 LinkDesk")
            }
            HStack(spacing: 9) {
                shortcut("扫码", symbol: "qrcode.viewfinder", action: .scan)
                shortcut("投屏", symbol: "iphone.gen3", action: .mirror)
                shortcut("传文件", symbol: "arrow.left.arrow.right", action: .files)
            }
            Text("屏幕扫码 · 安卓投屏 · 文件互传")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }
            .containerBackground(for: .widget) {
                if colorScheme == .dark { Color(red: 0.10, green: 0.14, blue: 0.15) }
                else { Color(red: 0.97, green: 0.98, blue: 0.975) }
            }
    }
    private func shortcut(_ title: String, symbol: String, action: LaunchAction) -> some View {
        Link(destination: action.url) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 21, weight: .regular))
                Text(title).font(.system(size: 12, weight: .medium))
            }.frame(maxWidth: .infinity).frame(height: 66)
                .foregroundStyle(teal)
                .background(teal.opacity(0.075), in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
    }
}

#if !SCREENSHOT_EXPORT
@main struct LinkDeskWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "local.linkdesk.shortcuts", provider: ShortcutProvider()) { _ in ShortcutWidgetView() }
            .configurationDisplayName("LinkDesk 快捷入口")
            .description("从桌面打开屏幕扫码、安卓投屏和文件互传。")
            .supportedFamilies([.systemMedium])
    }
}
#endif
