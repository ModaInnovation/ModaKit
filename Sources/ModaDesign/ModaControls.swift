import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

public typealias ModaButtonStyle = ActionStyle

public struct ActionStyle: ButtonStyle {
    public enum Size: Sendable, Hashable {
        case regular
        case small
    }

    public var prominent: Bool
    public var destructive: Bool
    public var size: Size?

    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var environmentControlSize
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var hovered = false

    public nonisolated init(
        prominent: Bool = false,
        destructive: Bool = false,
        size: Size? = nil
    ) {
        self.prominent = prominent
        self.destructive = destructive
        self.size = size
    }

    private var effectiveSize: Size {
        if let size {
            return size
        }
        switch environmentControlSize {
        case .small, .mini:
            return .small
        default:
            return .regular
        }
    }

    public func makeBody(configuration: Configuration) -> some View {
        let isSmall = effectiveSize == .small
        let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)

        let fill: Color = if prominent {
            destructive ? ModaTheme.dangerFill : ModaTheme.accentFill
        } else {
            ModaTheme.surfaceElevated
        }

        let foreground: Color = if prominent {
            .white
        } else if destructive {
            ModaTheme.danger
        } else {
            ModaTheme.textPrimary
        }

        let border: Color = if prominent {
            Color.white.opacity(0.14)
        } else if destructive {
            ModaTheme.danger.opacity(0.35)
        } else {
            ModaTheme.separator
        }

        let interactionOverlay: Color = if prominent {
            Color.black.opacity(configuration.isPressed ? 0.14 : hovered ? 0.06 : 0)
        } else {
            Color.primary.opacity(configuration.isPressed ? 0.10 : hovered ? 0.045 : 0)
        }

        return configuration.label
            .font(.system(size: isSmall ? 12 : 13, weight: .medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, isSmall ? 10 : 12)
            .frame(height: isSmall ? 24 : 28)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 0.75))
            .overlay(shape.fill(interactionOverlay))
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
            .animation(ModaMotion.animation(ModaMotion.hover, reducedMotion: reducedMotion), value: configuration.isPressed)
            .animation(ModaMotion.animation(ModaMotion.hover, reducedMotion: reducedMotion), value: hovered)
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
        let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? ModaTheme.accentText : hovered ? ModaTheme.textPrimary : ModaTheme.textSecondary)
                .frame(width: 28, height: 28)
                .background(hovered ? ModaTheme.surfaceWell : .clear, in: shape)
                .contentShape(shape)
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
    public var highlighted: Bool

    public init(text: String, compact: Bool = false, highlighted: Bool = false) {
        self.text = text
        self.compact = compact
        self.highlighted = highlighted
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 4.5 : 5, style: .continuous)
        Text(verbatim: text)
            .font(.system(size: compact ? 11 : 12, weight: .medium, design: .rounded))
            .foregroundStyle(highlighted ? ModaTheme.selectedText : ModaTheme.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, compact ? 4.5 : 6)
            .frame(minWidth: compact ? 18 : 22, minHeight: compact ? 18 : 22)
            .background(highlighted ? ModaTheme.selectedFill : ModaTheme.surfaceWell, in: shape)
            .overlay(
                shape.strokeBorder(
                    highlighted ? ModaTheme.selectedBorder : ModaTheme.separator,
                    lineWidth: 0.5
                )
            )
    }
}
