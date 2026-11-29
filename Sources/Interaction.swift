import AppKit
import SwiftUI

extension View {
    @ViewBuilder func firstClickActions() -> some View {
        if #available(macOS 15.0, *) { self.allowsWindowActivationEvents() }
        else { self }
    }
}

// Native windows and nonactivating panels must deliver the first click to
// SwiftUI, including when a different application currently owns keyboard focus.
final class ActionHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ButtonHitArea: ViewModifier {
    var cornerRadius: CGFloat = 9
    var outline: Color = accent
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(enabled && hovered ? outline.opacity(0.45) : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.45)
            .firstClickActions()
    }
}

struct PlainActionButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.black.opacity(configuration.isPressed ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
            .modifier(ButtonHitArea(cornerRadius: 7))
    }
}

struct TextActionButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal, 4).frame(minHeight: 24)
            .foregroundStyle(accent)
            .background(accent.opacity(configuration.isPressed ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .modifier(ButtonHitArea(cornerRadius: 6))
    }
}
