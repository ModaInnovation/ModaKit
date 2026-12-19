import AppKit
import Carbon.HIToolbox
import Combine
import ModaAppCore
import ModaDesign
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

public struct ShortcutRecorder: View {
    private enum Mode {
        case standalone(
            combo: Binding<KeyCombo?>,
            isFailed: Bool,
            policy: HotKeyValidationPolicy,
            validate: ((KeyCombo) -> String?)?,
            onError: ((String) -> Void)?
        )
        case managed(
            combo: () -> KeyCombo?,
            isFailed: () -> Bool,
            isRecording: () -> Bool,
            begin: () -> Void,
            cancel: () -> Void,
            clear: () -> Void,
            errorMessage: () -> String,
            changes: AnyPublisher<Void, Never>
        )
    }

    private let mode: Mode
    private let title: String
    private let allowClear: Bool
    private let showsInlineError: Bool
    private let locale: ModaLocale

    @ViewState private var localRecording = false
    @ViewState private var localError = ""
    @ViewState private var monitor = LocalKeyEventMonitor()
    @ViewState private var managedRevision: UInt64 = 0

    public init(
        combo: Binding<KeyCombo?>,
        title: String = "",
        isFailed: Bool = false,
        allowClear: Bool = true,
        showsInlineError: Bool = true,
        policy: HotKeyValidationPolicy = .standard,
        locale: ModaLocale = .shared,
        validate: ((KeyCombo) -> String?)? = nil,
        onError: ((String) -> Void)? = nil
    ) {
        self.mode = .standalone(
            combo: combo,
            isFailed: isFailed,
            policy: policy,
            validate: validate,
            onError: onError
        )
        self.title = title
        self.allowClear = allowClear
        self.showsInlineError = showsInlineError
        self.locale = locale
    }

    @MainActor
    public init<Action: HotKeyAction>(
        action: Action,
        center: HotKeyCenter<Action>,
        allowClear: Bool = true,
        showsInlineError: Bool = false
    ) {
        self.mode = .managed(
            combo: { center.bindings[action] },
            isFailed: { center.failed.contains(action) },
            isRecording: { center.editing == action },
            begin: { center.beginRecording(action) },
            cancel: { center.cancelRecording() },
            clear: { center.assign(nil, to: action) },
            errorMessage: { center.editing == action ? center.message : "" },
            changes: center.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        )
        self.title = action.title
        self.allowClear = allowClear
        self.showsInlineError = showsInlineError
        self.locale = center.locale
    }

    private var currentCombo: KeyCombo? {
        switch mode {
        case .standalone(let combo, _, _, _, _):
            return combo.wrappedValue
        case .managed(let combo, _, _, _, _, _, _, _):
            return combo()
        }
    }

    private var isFailed: Bool {
        switch mode {
        case .standalone(_, let isFailed, _, _, _):
            return isFailed
        case .managed(_, let isFailed, _, _, _, _, _, _):
            return isFailed()
        }
    }

    private var isRecording: Bool {
        switch mode {
        case .standalone:
            return localRecording
        case .managed(_, _, let isRecording, _, _, _, _, _):
            return isRecording()
        }
    }

    private var activeError: String {
        switch mode {
        case .standalone:
            return localError
        case .managed(_, _, _, _, _, _, let errorMessage, _):
            return errorMessage()
        }
    }

    private var changePublisher: AnyPublisher<Void, Never> {
        switch mode {
        case .standalone:
            return Empty<Void, Never>(completeImmediately: false).eraseToAnyPublisher()
        case .managed(_, _, _, _, _, _, _, let changes):
            return changes
        }
    }

    public var body: some View {
        let _ = managedRevision
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 8) {
                if isFailed && !isRecording {
                    Text(locale.string("已占用", "In use"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ModaTheme.warning)
                }

                Button(action: toggleRecording) {
                    recorderLabel
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityText)
                .help(helpText)

                if allowClear {
                    let canClear = currentCombo != nil || isRecording
                    IconAction(
                        title: clearActionTitle,
                        symbol: "xmark.circle.fill",
                        action: handleClear
                    )
                    .disabled(!canClear)
                    .opacity(canClear ? 1 : 0)
                }
            }

            if showsInlineError && !activeError.isEmpty {
                Label(activeError, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(ModaTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onReceive(changePublisher) { _ in
            managedRevision &+= 1
        }
        .onDisappear {
            handleDisappear()
        }
    }

    @MainActor
    internal func handleDisappear() {
        switch mode {
        case .standalone:
            stopStandaloneRecording(clearError: false)
        case .managed(_, _, let isRecording, _, let cancel, _, _, _):
            if isRecording() {
                cancel()
            }
        }
    }

    @ViewBuilder
    private var recorderLabel: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if isRecording {
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                    .font(.system(size: 12, weight: .medium))
                    .accessibilityHidden(true)
                Text(locale.string("录制中", "Recording"))
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(ModaTheme.accent)
            .padding(.horizontal, 12)
            .frame(height: 31)
            .background(ModaTheme.selectedFill, in: shape)
            .overlay(shape.strokeBorder(ModaTheme.accent, lineWidth: 1.2))
            .contentShape(shape)
        } else if let combo = currentCombo {
            HStack(spacing: 4) {
                ForEach(Array(combo.labels(in: locale).enumerated()), id: \.offset) { _, label in
                    KeyCap(text: label)
                }
            }
            .padding(2)
            .background(ModaTheme.card, in: shape)
            .overlay(
                shape.strokeBorder(
                    isFailed ? ModaTheme.warning.opacity(0.45) : ModaTheme.line,
                    lineWidth: 0.75
                )
            )
            .contentShape(shape)
        } else {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
                Text(locale.string("录制快捷键", "Record shortcut"))
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(ModaTheme.quiet)
            .padding(.horizontal, 10)
            .frame(height: 31)
            .background(ModaTheme.card, in: shape)
            .overlay(shape.strokeBorder(ModaTheme.line, lineWidth: 0.75))
            .contentShape(shape)
        }
    }

    private var accessibilityText: String {
        let stateText: String = if isRecording {
            locale.string("录制中", "Recording")
        } else if let combo = currentCombo {
            combo.display(in: locale)
        } else {
            locale.string("未设置", "Not set")
        }
        if title.isEmpty {
            return stateText
        }
        let separator = locale.string("，", ", ")
        return "\(title)\(separator)\(stateText)"
    }

    private var helpText: String {
        if isRecording {
            return locale.string("取消录制（Esc）", "Cancel recording (Esc)")
        }
        return locale.string("录制快捷键", "Record shortcut")
    }

    private var clearActionTitle: String {
        if isRecording {
            return locale.string("取消录制", "Cancel recording")
        }
        if title.isEmpty {
            return locale.string("清除快捷键", "Clear shortcut")
        }
        return locale.string("清除\(title)快捷键", "Clear \(title) shortcut")
    }

    private func toggleRecording() {
        switch mode {
        case .standalone:
            if localRecording {
                stopStandaloneRecording(clearError: true)
            } else {
                startStandaloneRecording()
            }
        case .managed(_, _, let isRecording, let begin, let cancel, _, _, _):
            if isRecording() {
                cancel()
            } else {
                begin()
            }
        }
    }

    private func handleClear() {
        switch mode {
        case .standalone(let combo, _, _, _, _):
            if localRecording {
                stopStandaloneRecording(clearError: true)
            } else {
                combo.wrappedValue = nil
                localError = ""
            }
        case .managed(_, _, let isRecording, _, let cancel, let clear, _, _):
            if isRecording() {
                cancel()
            } else {
                clear()
            }
        }
    }

    private func startStandaloneRecording() {
        guard case .standalone(let comboBinding, _, let policy, let validate, let onError) = mode else { return }
        localRecording = true
        localError = ""
        monitor.start { event in
            guard !event.isARepeat else { return nil }
            let keyCode = Int(event.keyCode)
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

            if keyCode == kVK_Escape {
                stopStandaloneRecording(clearError: true)
                return nil
            }
            if allowClear && (keyCode == kVK_Delete || keyCode == kVK_ForwardDelete) && mods.isEmpty {
                comboBinding.wrappedValue = nil
                stopStandaloneRecording(clearError: true)
                return nil
            }

            do {
                let candidate = try KeyCombo.from(event: event, policy: policy)
                if let conflictMessage = validate?(candidate), !conflictMessage.isEmpty {
                    localError = conflictMessage
                    onError?(conflictMessage)
                    return nil
                }
                comboBinding.wrappedValue = candidate
                stopStandaloneRecording(clearError: true)
            } catch let error as HotKeyValidationError {
                let message = error.localizedMessage(in: locale)
                localError = message
                onError?(message)
            } catch {
                let message = error.localizedDescription
                localError = message
                onError?(message)
            }
            return nil
        }
    }

    private func stopStandaloneRecording(clearError: Bool) {
        monitor.stop()
        localRecording = false
        if clearError {
            localError = ""
        }
    }
}

public struct ModaHotKeyRow<Action: HotKeyAction>: View {
    public let action: Action
    public let symbol: String
    public let detail: String?
    public let allowClear: Bool
    public let showsInlineError: Bool
    @ObservedObject public var center: HotKeyCenter<Action>

    public init(
        action: Action,
        symbol: String = "command",
        detail: String? = nil,
        center: HotKeyCenter<Action>,
        allowClear: Bool = true,
        showsInlineError: Bool = false
    ) {
        self.action = action
        self.symbol = symbol
        self.detail = detail
        self.center = center
        self.allowClear = allowClear
        self.showsInlineError = showsInlineError
    }

    public var body: some View {
        ModaSettingRow(action.title, symbol, detail: detail) {
            ShortcutRecorder(
                action: action,
                center: center,
                allowClear: allowClear,
                showsInlineError: showsInlineError
            )
        }
    }
}
