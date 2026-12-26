import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

// 系统的分段控件、开关和下拉框不使用品牌色，窗口不在前台时还会全部变灰，看不出选中了什么。
// 这里的控件始终使用品牌色，并通过 accessibilityRepresentation 保留原生控件的读屏语义。

/// 品牌色分段选择器，用于 2 到 4 个互斥选项。`.controlSize(.large)` 用于工具条，`.small` 用于检查器。
public struct ModaSegmentedPicker<Value: Hashable>: View {
    public let title: String
    @Binding public var selection: Value
    public let options: [Value]
    /// 放在胶囊形工具条里时设为 true，和周围形状一致。
    public let capsule: Bool
    public let label: (Value) -> String
    public let accessibilityLabel: (Value) -> String

    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var hovered: Value?

    private var metrics: (font: CGFloat, height: CGFloat, padding: CGFloat) {
        switch controlSize {
        case .mini, .small: (11.5, 19, 8)
        case .large, .extraLarge: (13, 26, 12)
        default: (12.5, 22, 11)
        }
    }

    public init(
        _ title: String,
        selection: Binding<Value>,
        options: [Value],
        capsule: Bool = false,
        label: @escaping (Value) -> String,
        accessibilityLabel: ((Value) -> String)? = nil
    ) {
        self.title = title
        self._selection = selection
        self.options = options
        self.capsule = capsule
        self.label = label
        self.accessibilityLabel = accessibilityLabel ?? label
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                segment(option)
            }
        }
        .padding(2)
        .background(ModaTheme.surfaceWell, in: RoundedRectangle(cornerRadius: capsule ? metrics.height : ModaRadius.control, style: .continuous))
        .opacity(enabled ? 1 : 0.45)
        .fixedSize()
        // 和系统按钮一致：只有用键盘切换时才拿焦点，鼠标点击不会留下焦点框。
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: capsule ? metrics.height : ModaRadius.control, style: .continuous))
        .focusable(enabled, interactions: .activate)
        .onKeyPress(.leftArrow) { move(by: -1) }
        .onKeyPress(.rightArrow) { move(by: 1) }
        .animation(ModaMotion.animation(ModaMotion.quick, reducedMotion: reducedMotion), value: selection)
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(accessibilityLabel($0)).tag($0) }
            }
            .pickerStyle(.radioGroup)
        }
    }

    private func segment(_ option: Value) -> some View {
        let selected = option == selection
        let shape = RoundedRectangle(cornerRadius: capsule ? metrics.height : ModaRadius.control - 2, style: .continuous)
        return Button { selection = option } label: {
            // 隐藏的粗体撑住宽度，切换选中项时控件不会抖动。
            Text(label(option)).fontWeight(.semibold).hidden()
                .overlay {
                    Text(label(option))
                        .fontWeight(selected ? .semibold : .medium)
                        .foregroundStyle(selected ? ModaTheme.selectedText : hovered == option ? ModaTheme.textPrimary : ModaTheme.textSecondary)
                }
                .font(.system(size: metrics.font))
                .lineLimit(1)
                .padding(.horizontal, metrics.padding)
                .frame(height: metrics.height)
                .background {
                    if selected {
                        shape.fill(ModaTheme.surfaceElevated)
                        shape.fill(ModaTheme.selectedFill)
                    }
                }
                .overlay { if selected { shape.strokeBorder(ModaTheme.selectedBorder, lineWidth: 0.75) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { inside in
            if inside { hovered = option } else if hovered == option { hovered = nil }
        }
    }

    private func move(by delta: Int) -> KeyPress.Result {
        guard let next = Self.neighbor(of: selection, in: options, delta: delta) else { return .ignored }
        selection = next
        return .handled
    }

    nonisolated static func neighbor(of value: Value, in options: [Value], delta: Int) -> Value? {
        guard let index = options.firstIndex(of: value), options.indices.contains(index + delta) else { return nil }
        return options[index + delta]
    }
}

/// 品牌色下拉选择，用于选项较多或文字较长的设置。
public struct ModaMenuPicker<Value: Hashable>: View {
    public let title: String
    @Binding public var selection: Value
    public let options: [Value]
    /// 选项名过长时从中间截断，不撑破所在的行。
    public let maxLabelWidth: CGFloat
    public let label: (Value) -> String

    public init(
        _ title: String, selection: Binding<Value>, options: [Value], maxLabelWidth: CGFloat = 180,
        label: @escaping (Value) -> String
    ) {
        self.title = title
        self._selection = selection
        self.options = options
        self.maxLabelWidth = maxLabelWidth
        self.label = label
    }

    public var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            // `ModaSettingRow` sets `.toggleStyle(.modaSwitch)`; reset to `.automatic`
            // so SwiftUI renders native menu items with visible titles instead of blank switches.
            .toggleStyle(.automatic)
        } label: {
            HStack(spacing: 6) {
                CappedWidth(limit: maxLabelWidth) { Text(label(selection)).lineLimit(1).truncationMode(.middle) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ModaTheme.accentText)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(ActionStyle(size: .small))
        .fixedSize()
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
    }
}

/// 内容按自身宽度显示，超过上限才压缩。`frame(maxWidth:)` 会占满可用空间，做不到这一点。
struct CappedWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        return ideal.width <= limit ? ideal : content.sizeThatFits(ProposedViewSize(width: limit, height: ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// 品牌色开关。`ModaSettingRow` 默认使用。
public struct ModaSwitchStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        SwitchBody(configuration: configuration)
    }

    private struct SwitchBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.labelsVisibility) private var labelsVisibility
        @Environment(\.accessibilityReduceMotion) private var reducedMotion

        var body: some View {
            let height: CGFloat = controlSize == .small || controlSize == .mini ? 17 : 21
            HStack(spacing: ModaSpacing.sm) {
                if labelsVisibility != .hidden { configuration.label }
                Button { configuration.isOn.toggle() } label: {
                    Capsule()
                        .fill(configuration.isOn ? ModaTheme.accentFill : ModaTheme.switchOff)
                        .frame(width: (height * 12 / 7).rounded(), height: height)
                        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                            Circle().fill(.white).shadow(color: .black.opacity(0.22), radius: 1, y: 0.5).padding(2)
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            // 先合成再变淡，否则停用时滑块和底色会混在一起看不清。
            .compositingGroup()
            .opacity(enabled ? 1 : 0.45)
            .animation(ModaMotion.animation(ModaMotion.quick, reducedMotion: reducedMotion), value: configuration.isOn)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
        }
    }
}

public extension ToggleStyle where Self == ModaSwitchStyle {
    static var modaSwitch: ModaSwitchStyle { ModaSwitchStyle() }
}
