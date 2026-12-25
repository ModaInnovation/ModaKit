import AppKit
import ModaAppCore
import SwiftUI

public struct ModaSearchField: View {
    @Binding public var text: String
    public let placeholder: String
    public let locale: ModaLocale
    public let onSubmit: (() -> Void)?
    public let onClear: (() -> Void)?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @FocusState private var isFocused: Bool

    public init(text: Binding<String>, placeholder: String? = nil, locale: ModaLocale = .shared, onSubmit: (() -> Void)? = nil, onClear: (() -> Void)? = nil) {
        self._text = text; self.placeholder = placeholder ?? ModaDesignLocalization.localized("搜索…", in: locale)
        self.locale = locale; self.onSubmit = onSubmit; self.onClear = onClear
    }

    internal static func handleEscape(text: inout String, isFocused: Bool, onClear: (() -> Void)? = nil) -> KeyPress.Result {
        guard isFocused, !text.isEmpty else { return .ignored }
        text = ""; onClear?(); return .handled
    }

    private var isSmall: Bool { controlSize == .mini || controlSize == .small }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
        HStack(spacing: ModaSpacing.xs) {
            ModaIcon(.search, size: 13.5, strokeWidth: 2, color: isFocused ? ModaTheme.accentText : ModaTheme.textSecondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: isSmall ? 12 : 13))
                .foregroundStyle(ModaTheme.textPrimary)
                .focused($isFocused)
                .onSubmit { onSubmit?() }
                .onKeyPress(.escape) { Self.handleEscape(text: &text, isFocused: isFocused, onClear: onClear) }
            if !text.isEmpty && enabled {
                Button { text = ""; onClear?() } label: {
                    ModaIcon(.x, size: 11.5, strokeWidth: 2.2, color: ModaTheme.textSecondary)
                        .frame(width: 18, height: 18).background(ModaTheme.surfaceWell, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(ModaDesignLocalization.localized("清除搜索", in: locale))
                .accessibilityLabel(ModaDesignLocalization.localized("清除搜索", in: locale))
            }
        }
        .padding(.horizontal, ModaSpacing.sm)
        .frame(height: isSmall ? 24 : 28)
        .background(ModaTheme.surfaceElevated, in: shape)
        .overlay(shape.strokeBorder(isFocused ? ModaTheme.accent : ModaTheme.separator, lineWidth: isFocused ? 1.25 : 0.75))
        .overlay { if isFocused { shape.inset(by: -1.5).strokeBorder(ModaTheme.selectedBorder, lineWidth: 1.5).allowsHitTesting(false) } }
        .opacity(enabled ? 1 : 0.45)
    }
}

public enum ModaCheckboxState: Equatable, Sendable { case off, on, indeterminate }

public struct ModaCheckbox<Label: View>: View {
    @Binding public var isOn: Bool
    public let isIndeterminate: Bool
    public let locale: ModaLocale
    public let accessibilityLabelText: String?
    @ViewBuilder public let label: () -> Label
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    public init(isOn: Binding<Bool>, isIndeterminate: Bool = false, locale: ModaLocale = .shared, accessibilityLabel: String? = nil, @ViewBuilder label: @escaping () -> Label) {
        self._isOn = isOn; self.isIndeterminate = isIndeterminate; self.locale = locale
        self.accessibilityLabelText = accessibilityLabel; self.label = label
    }

    public var visualState: ModaCheckboxState { isIndeterminate ? .indeterminate : (isOn ? .on : .off) }
    public var iconName: ModaIconName? { switch visualState { case .on: .check; case .indeterminate: .minus; case .off: nil } }
    private var valueKey: String { switch visualState { case .on: "已选中"; case .indeterminate: "部分选中"; case .off: "未选中" } }
    private var boxSize: CGFloat { (controlSize == .mini || controlSize == .small) ? 14 : 16 }

    public var body: some View {
        let filled = visualState != .off
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        let row = HStack(spacing: ModaSpacing.sm) {
            ZStack {
                shape.fill(filled ? ModaTheme.accentFill : ModaTheme.surfaceElevated)
                shape.strokeBorder(filled ? ModaTheme.accentFill : ModaTheme.separator, lineWidth: 0.75)
                if let iconName { ModaIcon(iconName, size: boxSize - 5, strokeWidth: 2.6, color: .white) }
            }
            .frame(width: boxSize, height: boxSize)
            if Label.self != EmptyView.self { label().font(ModaTypography.body).foregroundStyle(ModaTheme.textPrimary) }
        }
        .contentShape(Rectangle())
        .onTapGesture { if enabled { isOn.toggle() } }
        .compositingGroup().opacity(enabled ? 1 : 0.45)
        .animation(ModaMotion.animation(ModaMotion.quick, reducedMotion: reducedMotion), value: visualState)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityValue(ModaDesignLocalization.localized(valueKey, in: locale))
        .accessibilityAction { if enabled { isOn.toggle() } }
        if let accessibilityLabelText { row.accessibilityLabel(accessibilityLabelText) } else { row }
    }
}

public extension ModaCheckbox where Label == Text {
    init(_ title: String, isOn: Binding<Bool>, isIndeterminate: Bool = false, locale: ModaLocale = .shared) {
        self.init(isOn: isOn, isIndeterminate: isIndeterminate, locale: locale, accessibilityLabel: nil) { Text(title) }
    }
}

public extension ModaCheckbox where Label == EmptyView {
    init(isOn: Binding<Bool>, isIndeterminate: Bool = false, locale: ModaLocale = .shared, accessibilityLabel: String) {
        self.init(isOn: isOn, isIndeterminate: isIndeterminate, locale: locale, accessibilityLabel: accessibilityLabel) { EmptyView() }
    }
}

public struct ModaSlider: View {
    @Binding public var value: Double
    public let bounds: ClosedRange<Double>
    public let step: Double?
    public let accessibilityLabelText: String
    public let valueFormatter: (Double) -> String
    public let onEditingChanged: ((Bool) -> Void)?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @SwiftUI.State private var isDragging = false

    public init(value: Binding<Double>, in bounds: ClosedRange<Double> = 0...1, step: Double? = nil, accessibilityLabel: String = "Slider", valueFormatter: ((Double) -> String)? = nil, onEditingChanged: ((Bool) -> Void)? = nil) {
        self._value = value; self.bounds = bounds; self.step = step; self.accessibilityLabelText = accessibilityLabel
        self.valueFormatter = valueFormatter ?? { $0.rounded() == $0 ? String(Int($0)) : String(format: "%.2f", $0) }
        self.onEditingChanged = onEditingChanged
    }

    public static func clampedValue(_ raw: Double, in bounds: ClosedRange<Double>, step: Double?) -> Double {
        guard raw.isFinite else { return bounds.lowerBound }
        let clamped = min(max(raw, bounds.lowerBound), bounds.upperBound)
        guard let step, step.isFinite, step > 0 else { return clamped }
        return min(max(bounds.lowerBound + ((clamped - bounds.lowerBound) / step).rounded() * step, bounds.lowerBound), bounds.upperBound)
    }

    public static func fraction(for value: Double, in bounds: ClosedRange<Double>) -> Double {
        let span = bounds.upperBound - bounds.lowerBound
        guard span > 0, value.isFinite else { return 0 }
        return min(max((value - bounds.lowerBound) / span, 0), 1)
    }

    public static func value(forFraction fraction: Double, in bounds: ClosedRange<Double>, step: Double?) -> Double {
        let f = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        return clampedValue(bounds.lowerBound + f * (bounds.upperBound - bounds.lowerBound), in: bounds, step: step)
    }

    private var isSmall: Bool { controlSize == .small || controlSize == .mini }

    public var body: some View {
        let clamped = Self.clampedValue(value, in: bounds, step: step), ratio = Self.fraction(for: clamped, in: bounds)
        let thumb: CGFloat = isSmall ? 12 : 14
        GeometryReader { proxy in
            let usable = max(proxy.size.width - thumb, 0)
            ZStack(alignment: .leading) {
                Capsule().fill(ModaTheme.surfaceWell).overlay(Capsule().strokeBorder(ModaTheme.separator, lineWidth: 0.5)).frame(height: 4)
                Capsule().fill(ModaTheme.accentFill).frame(width: min(max(usable * ratio + thumb / 2, 0), proxy.size.width), height: 4)
                Circle().fill(Color.white).overlay(Circle().strokeBorder(ModaTheme.accentFill, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.75)
                    .frame(width: thumb, height: thumb).offset(x: usable * ratio)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard enabled, usable > 0 else { return }
                    if !isDragging { isDragging = true; onEditingChanged?(true) }
                    value = Self.value(forFraction: (g.location.x - thumb / 2) / usable, in: bounds, step: step)
                }
                .onEnded { _ in guard isDragging else { return }; isDragging = false; onEditingChanged?(false) })
        }
        .frame(height: isSmall ? 16 : 20).compositingGroup().opacity(enabled ? 1 : 0.45)
        .focusable(enabled, interactions: .activate)
        .onKeyPress(.leftArrow) { adjust(-1) }.onKeyPress(.rightArrow) { adjust(1) }
        .accessibilityElement(children: .ignore).accessibilityLabel(accessibilityLabelText).accessibilityValue(valueFormatter(clamped))
        .accessibilityAdjustableAction { d in switch d { case .increment: _ = adjust(1); case .decrement: _ = adjust(-1); @unknown default: break } }
    }

    private func adjust(_ dir: Double) -> KeyPress.Result {
        guard enabled else { return .ignored }
        value = Self.clampedValue(value + (step ?? ((bounds.upperBound - bounds.lowerBound) / 20)) * dir, in: bounds, step: step)
        return .handled
    }
}

public enum ModaBadgeTone: String, CaseIterable, Equatable, Hashable, Sendable {
    case neutral, accent, success, warning, danger
    private static func rgba(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    private static func toneColor(_ name: String, light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1, lightHC: UInt32? = nil, darkHC: UInt32? = nil) -> NSColor {
        ModaTheme.dynamicNSColor(name: "ModaBadge.\(name)", light: rgba(light, lightAlpha), dark: rgba(dark, darkAlpha), lightHighContrast: lightHC.map { rgba($0) }, darkHighContrast: darkHC.map { rgba($0) })
    }
    private var palette: (fg: NSColor, bg: NSColor, border: NSColor) {
        switch self {
        case .neutral: (ModaTheme.nsQuiet, ModaTheme.nsWell, ModaTheme.nsLine)
        case .accent: (ModaTheme.nsAccentText, Self.toneColor("accent.bg", light: 0x515ADD, dark: 0x6E78FF, lightAlpha: 0.09, darkAlpha: 0.16), ModaTheme.nsSelectedBorder)
        case .success: (ModaTheme.nsSuccess, Self.toneColor("success.bg", light: 0x0D7A54, dark: 0x3CD08F, lightAlpha: 0.08, darkAlpha: 0.14), Self.toneColor("success.border", light: 0x0D7A54, dark: 0x3CD08F, lightAlpha: 0.28, darkAlpha: 0.34))
        case .warning: (Self.toneColor("warning.fg", light: 0x9A4E06, dark: 0xF5A623, lightHC: 0x7A3C00, darkHC: 0xFFC14D), Self.toneColor("warning.bg", light: 0xB25C0A, dark: 0xF5A623, lightAlpha: 0.08, darkAlpha: 0.14), Self.toneColor("warning.border", light: 0xB25C0A, dark: 0xF5A623, lightAlpha: 0.28, darkAlpha: 0.34))
        case .danger: (Self.toneColor("danger.fg", light: 0xC73333, dark: 0xFF8080, lightHC: 0xA11A1A, darkHC: 0xFFA3A3), Self.toneColor("danger.bg", light: 0xC73333, dark: 0xFF6B6B, lightAlpha: 0.08, darkAlpha: 0.14), Self.toneColor("danger.border", light: 0xC73333, dark: 0xFF6B6B, lightAlpha: 0.28, darkAlpha: 0.34))
        }
    }
    public var nsForeground: NSColor { palette.fg }
    public var nsBackground: NSColor { palette.bg }
    public var nsBorder: NSColor { palette.border }
    public var foregroundColor: Color { Color(nsColor: nsForeground) }
    public var backgroundColor: Color { Color(nsColor: nsBackground) }
    public var borderColor: Color { Color(nsColor: nsBorder) }
}

public struct ModaBadge: View {
    public let title: String
    public let tone: ModaBadgeTone
    public let icon: ModaIconName?

    public init(_ title: String, tone: ModaBadgeTone = .neutral, icon: ModaIconName? = nil) {
        self.title = title; self.tone = tone; self.icon = icon
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        HStack(spacing: 4) {
            if let icon { ModaIcon(icon, size: 11, strokeWidth: 2, color: tone.foregroundColor) }
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(tone.foregroundColor).lineLimit(1)
        }
        .padding(.horizontal, 6.5).padding(.vertical, 2.5)
        .background(tone.backgroundColor, in: shape)
        .overlay(shape.strokeBorder(tone.borderColor, lineWidth: 0.75))
    }
}
