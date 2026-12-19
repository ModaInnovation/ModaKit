import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

public struct ActionStyle: ButtonStyle {
    public var prominent: Bool
    public var destructive: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var hovered = false

    public init(prominent: Bool = false, destructive: Bool = false) {
        self.prominent = prominent
        self.destructive = destructive
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fill: Color = if prominent {
            destructive ? ModaTheme.danger : ModaTheme.accent
        } else {
            ModaTheme.card
        }
        let foreground: Color = if prominent {
            .white
        } else if destructive {
            ModaTheme.danger
        } else {
            ModaTheme.ink
        }
        let border: Color = if prominent {
            Color.black.opacity(0.08)
        } else if destructive {
            ModaTheme.danger.opacity(0.28)
        } else {
            ModaTheme.line
        }

        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 15)
            .frame(height: 31)
            .foregroundStyle(foreground)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(border, lineWidth: 0.7))
            .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.11 : hovered ? 0.04 : 0)))
            .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reducedMotion ? 0.975 : 1)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
            .animation(reducedMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

public struct IconAction: View {
    public let title: String
    public let symbol: String
    public var active: Bool
    public let action: () -> Void
    @ViewState private var hovered = false

    public init(title: String, symbol: String, active: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.active = active
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? ModaTheme.accent : hovered ? ModaTheme.ink : ModaTheme.quiet)
                .frame(width: 28, height: 28)
                .background(hovered ? ModaTheme.well : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .onHover { hovered = $0 }
    }
}

public struct KeyCap: View {
    public let text: String
    public var compact: Bool

    public init(text: String, compact: Bool = false) {
        self.text = text
        self.compact = compact
    }

    public var body: some View {
        Text(verbatim: text)
            .font(.system(size: compact ? 11 : 15, weight: .medium, design: .rounded))
            .foregroundStyle(ModaTheme.ink)
            .lineLimit(1)
            .padding(.horizontal, compact ? 4 : 8)
            .frame(minWidth: compact ? 19 : 33, minHeight: compact ? 18 : 31)
            .background(ModaTheme.card, in: RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.13), lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(compact ? 0.04 : 0.10), radius: compact ? 0.5 : 1, y: compact ? 0.5 : 1.5)
    }
}
