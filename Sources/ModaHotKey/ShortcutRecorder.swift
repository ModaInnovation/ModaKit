import AppKit
import Carbon.HIToolbox
import ModaAppCore
import ModaDesign
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

internal final class RecorderAnchorBox {
    weak var view: NSView?
}

private final class RecordingSessionGuard {
    private var sessionID: UUID?

    @MainActor
    func begin() {
        end()
        sessionID = HotKeyRecordingCoordinator.shared.beginSession()
    }

    @MainActor
    func end() {
        guard let session = sessionID else { return }
        sessionID = nil
        HotKeyRecordingCoordinator.shared.endSession(session)
    }

    deinit {
        guard let session = sessionID else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                HotKeyRecordingCoordinator.shared.endSession(session)
            }
        } else {
            DispatchQueue.main.async {
                HotKeyRecordingCoordinator.shared.endSession(session)
            }
        }
    }
}

private struct RecorderAnchorView: NSViewRepresentable {
    let box: RecorderAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

private struct CompactRecorderIconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovered ? ModaTheme.textPrimary : ModaTheme.textSecondary)
                .frame(width: 22, height: 22)
                .background(hovered ? ModaTheme.surfaceWell : .clear, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .onHover { hovered = $0 }
    }
}

private struct RecorderControlContent: View {
    let title: String
    let currentCombo: KeyCombo?
    let defaultCombo: KeyCombo?
    let isFailed: Bool
    let isRecording: Bool
    let activeModifiers: NSEvent.ModifierFlags
    let activeError: String
    let allowClear: Bool
    let allowReset: Bool
    let showsInlineError: Bool
    let locale: ModaLocale
    let anchorBox: RecorderAnchorBox
    let onToggleRecording: () -> Void
    let onClear: () -> Void
    let onReset: (() -> Void)?

    @ViewState private var hovered = false

    private var canReset: Bool {
        allowReset && onReset != nil && currentCombo != defaultCombo
    }

    private var showsInlineResetButton: Bool {
        allowReset && onReset != nil && !isRecording && currentCombo != nil && currentCombo != defaultCombo
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 4) {
                if isFailed && !isRecording {
                    Text(ModaHotKeyLocalization.localized("已占用", in: locale))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ModaTheme.warning)
                        .padding(.trailing, 2)
                }

                Button(action: onToggleRecording) {
                    recorderLabel
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .accessibilityLabel(accessibilityText)
                .help(helpText)
                .contextMenu {
                    Button(
                        isRecording
                            ? ModaHotKeyLocalization.localized("取消录制", in: locale)
                            : ModaHotKeyLocalization.localized("录制快捷键", in: locale),
                        action: onToggleRecording
                    )

                    if canReset, let onReset {
                        Button(ModaHotKeyLocalization.localized("恢复默认", in: locale), action: onReset)
                    }

                    if allowClear && currentCombo != nil && !isRecording {
                        Button(ModaHotKeyLocalization.localized("清除快捷键", in: locale), action: onClear)
                    }
                }

                if showsInlineResetButton, let onReset {
                    CompactRecorderIconButton(
                        title: ModaHotKeyLocalization.localized("恢复默认快捷键", in: locale),
                        symbol: "arrow.counterclockwise",
                        action: onReset
                    )
                }

                // Omit rather than hide the button so an empty recorder still ends flush right.
                if allowClear, currentCombo != nil || isRecording {
                    CompactRecorderIconButton(
                        title: clearActionTitle,
                        symbol: "xmark.circle.fill",
                        action: onClear
                    )
                }
            }
            .background(RecorderAnchorView(box: anchorBox).allowsHitTesting(false))

            if showsInlineError && !activeError.isEmpty {
                ModaInlineBanner(
                    tone: .warning,
                    message: activeError,
                    locale: locale
                )
                .frame(maxWidth: 320, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private var recorderLabel: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
        if isRecording {
            let modifierSymbols = KeyCombo.modifierLabels(for: activeModifiers)
            HStack(spacing: 3) {
                if !modifierSymbols.isEmpty {
                    ForEach(Array(modifierSymbols.enumerated()), id: \.offset) { _, symbol in
                        KeyCap(text: symbol, compact: true, highlighted: true)
                    }
                    Text(verbatim: "…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ModaTheme.selectedText)
                        .padding(.leading, 1)
                } else {
                    Text(ModaHotKeyLocalization.localized("按下快捷键…", in: locale))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ModaTheme.selectedText)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .frame(minWidth: 96, minHeight: 26, maxHeight: 26)
            .background(ModaTheme.selectedFill, in: shape)
            .overlay(shape.strokeBorder(ModaTheme.selectedBorder, lineWidth: 1))
            .contentShape(shape)
        } else if let combo = currentCombo {
            HStack(spacing: 3) {
                ForEach(Array(combo.labels(in: locale).enumerated()), id: \.offset) { _, label in
                    KeyCap(text: label)
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 26)
            .background(hovered ? ModaTheme.surfaceWell.opacity(0.65) : .clear, in: shape)
            .overlay(
                shape.strokeBorder(
                    isFailed ? ModaTheme.warning.opacity(0.55) : hovered ? ModaTheme.separator : .clear,
                    lineWidth: 0.75
                )
            )
            .contentShape(shape)
        } else {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .accessibilityHidden(true)
                Text(ModaHotKeyLocalization.localized("录制快捷键", in: locale))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(hovered ? ModaTheme.textPrimary : ModaTheme.textSecondary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(ModaTheme.surfaceWell, in: shape)
            .overlay(shape.strokeBorder(ModaTheme.separator, lineWidth: 0.75))
            .contentShape(shape)
        }
    }

    private var accessibilityText: String {
        let stateText: String = if isRecording {
            ModaHotKeyLocalization.localized("录制中", in: locale)
        } else if let combo = currentCombo {
            combo.display(in: locale)
        } else {
            ModaHotKeyLocalization.localized("未设置", in: locale)
        }
        if title.isEmpty {
            return stateText
        }
        let separator = ModaHotKeyLocalization.localized("，", in: locale)
        return "\(title)\(separator)\(stateText)"
    }

    private var helpText: String {
        if isRecording {
            return ModaHotKeyLocalization.localized("取消录制（Esc）", in: locale)
        }
        return ModaHotKeyLocalization.localized("录制快捷键", in: locale)
    }

    private var clearActionTitle: String {
        if isRecording {
            return ModaHotKeyLocalization.localized("取消录制", in: locale)
        }
        if title.isEmpty {
            return ModaHotKeyLocalization.localized("清除快捷键", in: locale)
        }
        return ModaHotKeyLocalization.format("清除%@快捷键", in: locale, title)
    }
}

private struct ManagedShortcutRecorderView<Action: HotKeyAction>: View {
    let action: Action
    @ObservedObject var center: HotKeyCenter<Action>
    let allowClear: Bool
    let allowReset: Bool
    let showsInlineError: Bool

    @ViewState private var anchorBox = RecorderAnchorBox()

    var body: some View {
        let isRecording = center.editing == action
        Group {
            if isRecording {
                ActiveManagedShortcutRecorderView(
                    action: action,
                    center: center,
                    recordingState: center.recordingState,
                    allowClear: allowClear,
                    allowReset: allowReset,
                    showsInlineError: showsInlineError,
                    anchorBox: anchorBox
                )
            } else {
                managedRecorderContent(
                    isRecording: false,
                    activeModifiers: []
                )
            }
        }
        .onDisappear {
            if center.editing == action {
                center.cancelRecording()
            }
        }
    }

    private func managedRecorderContent(
        isRecording: Bool,
        activeModifiers: NSEvent.ModifierFlags
    ) -> RecorderControlContent {
        let showsActionMessage = (isRecording || center.messageAction == action) && !center.message.isEmpty
        return RecorderControlContent(
            title: action.title,
            currentCombo: center.bindings[action],
            defaultCombo: center.defaultCombo(for: action),
            isFailed: center.failed.contains(action),
            isRecording: isRecording,
            activeModifiers: activeModifiers,
            activeError: showsActionMessage ? center.message : "",
            allowClear: allowClear,
            allowReset: allowReset,
            showsInlineError: showsInlineError,
            locale: center.locale,
            anchorBox: anchorBox,
            onToggleRecording: {
                if center.editing == action {
                    center.cancelRecording()
                } else {
                    center.beginRecording(action, anchorView: anchorBox.view)
                }
            },
            onClear: {
                if center.editing == action {
                    center.cancelRecording()
                } else {
                    center.assign(nil, to: action)
                }
            },
            onReset: {
                _ = center.reset(action)
            }
        )
    }
}

/// Observes live modifier updates only while this action is the active recorder.
private struct ActiveManagedShortcutRecorderView<Action: HotKeyAction>: View {
    let action: Action
    @ObservedObject var center: HotKeyCenter<Action>
    @ObservedObject var recordingState: HotKeyRecordingSessionState
    let allowClear: Bool
    let allowReset: Bool
    let showsInlineError: Bool
    let anchorBox: RecorderAnchorBox

    var body: some View {
        let showsActionMessage = (center.editing == action || center.messageAction == action) && !center.message.isEmpty
        RecorderControlContent(
            title: action.title,
            currentCombo: center.bindings[action],
            defaultCombo: center.defaultCombo(for: action),
            isFailed: center.failed.contains(action),
            isRecording: true,
            activeModifiers: recordingState.modifiers,
            activeError: showsActionMessage ? center.message : "",
            allowClear: allowClear,
            allowReset: allowReset,
            showsInlineError: showsInlineError,
            locale: center.locale,
            anchorBox: anchorBox,
            onToggleRecording: {
                if center.editing == action {
                    center.cancelRecording()
                } else {
                    center.beginRecording(action, anchorView: anchorBox.view)
                }
            },
            onClear: {
                if center.editing == action {
                    center.cancelRecording()
                } else {
                    center.assign(nil, to: action)
                }
            },
            onReset: {
                _ = center.reset(action)
            }
        )
    }
}

/// Type-erases the generic `Action` of a managed recorder while keeping `ShortcutRecorder`
/// a non-generic public type. The erased body is a concrete `ManagedShortcutRecorderView`.
@MainActor
private class ManagedRecorderBox {
    func makeView() -> AnyView {
        AnyView(EmptyView())
    }
}

@MainActor
private final class ConcreteManagedRecorderBox<Action: HotKeyAction>: ManagedRecorderBox {
    let action: Action
    let center: HotKeyCenter<Action>
    let allowClear: Bool
    let allowReset: Bool
    let showsInlineError: Bool

    init(
        action: Action,
        center: HotKeyCenter<Action>,
        allowClear: Bool,
        allowReset: Bool,
        showsInlineError: Bool
    ) {
        self.action = action
        self.center = center
        self.allowClear = allowClear
        self.allowReset = allowReset
        self.showsInlineError = showsInlineError
    }

    override func makeView() -> AnyView {
        AnyView(
            ManagedShortcutRecorderView(
                action: action,
                center: center,
                allowClear: allowClear,
                allowReset: allowReset,
                showsInlineError: showsInlineError
            )
        )
    }
}

private struct ManagedRecorderHost: View {
    let box: ManagedRecorderBox

    var body: some View {
        box.makeView()
    }
}

@MainActor
internal final class StandaloneRecorderController: ObservableObject {
    @Published var isRecording = false
    @Published var activeModifiers: NSEvent.ModifierFlags = []
    @Published var errorMessage = ""

    let anchorBox = RecorderAnchorBox()
    private let monitor: LocalKeyEventMonitor
    private let sessionGuard = RecordingSessionGuard()

    private var allowClear = true
    private var policy: HotKeyValidationPolicy = .standard
    private var locale: ModaLocale = .shared
    private var onComboChanged: ((KeyCombo?) -> Void)?
    private var validate: ((KeyCombo) -> String?)?
    private var onError: ((String) -> Void)?

    internal var isMonitoringLocalEvents: Bool {
        monitor.isActive
    }

    init(notificationCenter: NotificationCenter = .default) {
        self.monitor = LocalKeyEventMonitor(notificationCenter: notificationCenter)
    }

    deinit {
        // monitor and sessionGuard clean up their own resources deterministically in deinit.
    }

    func startRecording(
        allowClear: Bool,
        policy: HotKeyValidationPolicy,
        locale: ModaLocale,
        onComboChanged: @escaping (KeyCombo?) -> Void,
        validate: ((KeyCombo) -> String?)?,
        onError: ((String) -> Void)?
    ) {
        stopRecording(clearError: true)
        self.allowClear = allowClear
        self.policy = policy
        self.locale = locale
        self.onComboChanged = onComboChanged
        self.validate = validate
        self.onError = onError
        isRecording = true
        activeModifiers = []
        errorMessage = ""
        sessionGuard.begin()

        monitor.start(
            onFocusLost: { [weak self] in
                self?.stopRecording(clearError: true)
            },
            handler: { [weak self] event in
                self?.handleMonitoredEvent(event) ?? event
            }
        )
    }

    @discardableResult
    internal func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
        guard isRecording else { return event }
        switch event.type {
        case .flagsChanged:
            activeModifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            return event
        case .leftMouseDown, .rightMouseDown:
            if isMouseEventInsideAnchor(event, anchorView: anchorBox.view) {
                return event
            }
            stopRecording(clearError: true)
            return event
        case .keyDown:
            guard !event.isARepeat else { return nil }
            let keyCode = Int(event.keyCode)
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

            if keyCode == kVK_Escape {
                stopRecording(clearError: true)
                return nil
            }
            if allowClear && (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) && mods.isEmpty {
                onComboChanged?(nil)
                stopRecording(clearError: true)
                return nil
            }

            do {
                let candidate = try KeyCombo.from(event: event, policy: policy)
                if let conflictMessage = validate?(candidate), !conflictMessage.isEmpty {
                    errorMessage = conflictMessage
                    onError?(conflictMessage)
                    return nil
                }
                onComboChanged?(candidate)
                stopRecording(clearError: true)
            } catch let error as HotKeyValidationError {
                let message = error.localizedMessage(in: locale)
                errorMessage = message
                onError?(message)
            } catch {
                let message = error.localizedDescription
                errorMessage = message
                onError?(message)
            }
            return nil
        default:
            return event
        }
    }

    func stopRecording(clearError: Bool) {
        monitor.stop()
        isRecording = false
        activeModifiers = []
        if clearError {
            errorMessage = ""
        }
        onComboChanged = nil
        validate = nil
        onError = nil
        sessionGuard.end()
    }
}

private struct StandaloneShortcutRecorderView: View {
    @Binding var combo: KeyCombo?
    let title: String
    let defaultCombo: KeyCombo?
    let isFailed: Bool
    let allowClear: Bool
    let allowReset: Bool
    let showsInlineError: Bool
    let policy: HotKeyValidationPolicy
    let locale: ModaLocale
    let validate: ((KeyCombo) -> String?)?
    let onError: ((String) -> Void)?

    @StateObject private var controller = StandaloneRecorderController()

    var body: some View {
        RecorderControlContent(
            title: title,
            currentCombo: combo,
            defaultCombo: defaultCombo,
            isFailed: isFailed,
            isRecording: controller.isRecording,
            activeModifiers: controller.activeModifiers,
            activeError: controller.errorMessage,
            allowClear: allowClear,
            allowReset: allowReset && defaultCombo != nil,
            showsInlineError: showsInlineError,
            locale: locale,
            anchorBox: controller.anchorBox,
            onToggleRecording: {
                if controller.isRecording {
                    controller.stopRecording(clearError: true)
                } else {
                    let comboBinding = $combo
                    controller.startRecording(
                        allowClear: allowClear,
                        policy: policy,
                        locale: locale,
                        onComboChanged: { comboBinding.wrappedValue = $0 },
                        validate: validate,
                        onError: onError
                    )
                }
            },
            onClear: {
                if controller.isRecording {
                    controller.stopRecording(clearError: true)
                } else {
                    combo = nil
                    controller.errorMessage = ""
                }
            },
            onReset: defaultCombo.map { fallback in
                {
                    if controller.isRecording {
                        controller.stopRecording(clearError: true)
                    }
                    if let conflictMessage = validate?(fallback), !conflictMessage.isEmpty {
                        controller.errorMessage = conflictMessage
                        onError?(conflictMessage)
                        return
                    }
                    combo = fallback
                    controller.errorMessage = ""
                }
            }
        )
        .onDisappear {
            controller.stopRecording(clearError: false)
        }
    }
}

public struct ShortcutRecorder: View {
    private enum Content {
        case standalone(StandaloneShortcutRecorderView)
        case managed(ManagedRecorderHost)
    }

    private let content: Content
    private let disappearHandler: @MainActor () -> Void

    public init(
        combo: Binding<KeyCombo?>,
        title: String = "",
        defaultCombo: KeyCombo? = nil,
        isFailed: Bool = false,
        allowClear: Bool = true,
        allowReset: Bool = true,
        showsInlineError: Bool = true,
        policy: HotKeyValidationPolicy = .standard,
        locale: ModaLocale = .shared,
        validate: ((KeyCombo) -> String?)? = nil,
        onError: ((String) -> Void)? = nil
    ) {
        ModaHotKeyLocalization.register()
        self.content = .standalone(
            StandaloneShortcutRecorderView(
                combo: combo,
                title: title,
                defaultCombo: defaultCombo,
                isFailed: isFailed,
                allowClear: allowClear,
                allowReset: allowReset,
                showsInlineError: showsInlineError,
                policy: policy,
                locale: locale,
                validate: validate,
                onError: onError
            )
        )
        self.disappearHandler = {}
    }

    @MainActor
    public init<Action: HotKeyAction>(
        action: Action,
        center: HotKeyCenter<Action>,
        allowClear: Bool = true,
        allowReset: Bool = true,
        showsInlineError: Bool = true
    ) {
        ModaHotKeyLocalization.register()
        self.content = .managed(
            ManagedRecorderHost(
                box: ConcreteManagedRecorderBox(
                    action: action,
                    center: center,
                    allowClear: allowClear,
                    allowReset: allowReset,
                    showsInlineError: showsInlineError
                )
            )
        )
        self.disappearHandler = {
            if center.editing == action {
                center.cancelRecording()
            }
        }
    }

    @ViewBuilder
    public var body: some View {
        switch content {
        case .standalone(let view):
            view
        case .managed(let host):
            host
        }
    }

    @MainActor
    internal func handleDisappear() {
        disappearHandler()
    }
}

public struct ModaHotKeyRow<Action: HotKeyAction>: View {
    public let action: Action
    public let symbol: String?
    public let detail: String?
    public let allowClear: Bool
    public let allowReset: Bool
    public let showsInlineError: Bool
    @ObservedObject public var center: HotKeyCenter<Action>

    public init(
        action: Action,
        symbol: String? = "command",
        detail: String? = nil,
        center: HotKeyCenter<Action>,
        allowClear: Bool = true,
        allowReset: Bool = true,
        showsInlineError: Bool = true
    ) {
        self.action = action
        self.symbol = symbol
        self.detail = detail
        self.center = center
        self.allowClear = allowClear
        self.allowReset = allowReset
        self.showsInlineError = showsInlineError
    }

    private var rowError: String {
        guard showsInlineError,
              (center.editing == action || center.messageAction == action),
              !center.message.isEmpty else {
            return ""
        }
        return center.message
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ModaSettingRow(action.title, symbol, detail: detail) {
                ShortcutRecorder(
                    action: action,
                    center: center,
                    allowClear: allowClear,
                    allowReset: allowReset,
                    showsInlineError: false
                )
            }

            if !rowError.isEmpty {
                ModaInlineBanner(
                    tone: .warning,
                    message: rowError,
                    locale: center.locale,
                    onDismiss: { center.clearMessage() }
                )
                .padding(.bottom, 6)
            }
        }
    }
}
