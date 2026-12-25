import AppKit
import Carbon.HIToolbox
import Foundation
import ModaAppCore

public enum HotKeyValidationError: LocalizedError, Equatable, Sendable {
    case missingModifier
    case unsupportedKey
    case reservedForEditing(KeyCombo)
    case reservedBySystem(KeyCombo)
    case alreadyAssigned(KeyCombo, actionTitle: String)

    public func localizedMessage(in locale: ModaLocale = .shared) -> String {
        switch self {
        case .missingModifier:
            return ModaHotKeyLocalization.localized(
                "请搭配 ⌘、⌥ 或 ⌃，也可以单独使用功能键。",
                in: locale
            )
        case .unsupportedKey:
            return ModaHotKeyLocalization.localized("请换一个按键。", in: locale)
        case .reservedForEditing:
            return ModaHotKeyLocalization.localized(
                "这个组合键用于编辑或窗口操作，请换一个。",
                in: locale
            )
        case .reservedBySystem(let combo):
            let display = combo.display(in: locale)
            return ModaHotKeyLocalization.format("%@ 已被系统占用，请换一个。", in: locale, display)
        case .alreadyAssigned(let combo, let actionTitle):
            let display = combo.display(in: locale)
            return ModaHotKeyLocalization.format("%@ 已用于「%@」。", in: locale, display, actionTitle)
        }
    }

    public var errorDescription: String? {
        localizedMessage(in: .shared)
    }
}

public struct HotKeyValidationPolicy: Equatable, Sendable {
    public var blockStandardEditingShortcuts: Bool
    public var allowFunctionKeysWithoutModifiers: Bool
    public var checkSystemReservedHotKeys: Bool
    public var additionalBlockedCombos: Set<KeyCombo>

    public init(
        blockStandardEditingShortcuts: Bool = true,
        allowFunctionKeysWithoutModifiers: Bool = true,
        checkSystemReservedHotKeys: Bool = true,
        additionalBlockedCombos: Set<KeyCombo> = []
    ) {
        self.blockStandardEditingShortcuts = blockStandardEditingShortcuts
        self.allowFunctionKeysWithoutModifiers = allowFunctionKeysWithoutModifiers
        self.checkSystemReservedHotKeys = checkSystemReservedHotKeys
        self.additionalBlockedCombos = additionalBlockedCombos
    }

    public static let standard = HotKeyValidationPolicy()

    public static let relaxed = HotKeyValidationPolicy(
        blockStandardEditingShortcuts: false,
        allowFunctionKeysWithoutModifiers: true,
        checkSystemReservedHotKeys: true,
        additionalBlockedCombos: []
    )

    public static let standardEditingCombos: Set<KeyCombo> = {
        let cmd = UInt32(cmdKey)
        let cmdShift = UInt32(cmdKey | shiftKey)
        let pairs: [(Int, UInt32, String)] = [
            (kVK_ANSI_C, cmd, "C"),
            (kVK_ANSI_V, cmd, "V"),
            (kVK_ANSI_X, cmd, "X"),
            (kVK_ANSI_Z, cmd, "Z"),
            (kVK_ANSI_A, cmd, "A"),
            (kVK_ANSI_S, cmd, "S"),
            (kVK_ANSI_O, cmd, "O"),
            (kVK_ANSI_W, cmd, "W"),
            (kVK_ANSI_Q, cmd, "Q"),
            (kVK_ANSI_Comma, cmd, ","),
            (kVK_ANSI_0, cmd, "0"),
            (kVK_ANSI_1, cmd, "1"),
            (kVK_ANSI_Equal, cmd, "="),
            (kVK_ANSI_Minus, cmd, "-"),
            (kVK_ANSI_Z, cmdShift, "Z"),
        ]
        return Set(pairs.map { KeyCombo(code: UInt32($0.0), modifiers: $0.1, name: $0.2) })
    }()

    public func isBlockedForEditing(_ combo: KeyCombo) -> Bool {
        if additionalBlockedCombos.contains(combo) {
            return true
        }
        return blockStandardEditingShortcuts && Self.standardEditingCombos.contains(combo)
    }

    public func validate(
        _ combo: KeyCombo,
        systemReservedChecker: ((KeyCombo) -> Bool)? = nil
    ) throws {
        let isFunction = KeyCombo.isFunctionKey(Int(combo.code))
        let hasPrimaryModifier = (combo.modifiers & UInt32(cmdKey | controlKey | optionKey)) != 0
        if !hasPrimaryModifier && !(allowFunctionKeysWithoutModifiers && isFunction) {
            throw HotKeyValidationError.missingModifier
        }
        if isBlockedForEditing(combo) {
            throw HotKeyValidationError.reservedForEditing(combo)
        }
        if checkSystemReservedHotKeys {
            let reserved = systemReservedChecker?(combo) ?? combo.isReservedBySystem
            if reserved {
                throw HotKeyValidationError.reservedBySystem(combo)
            }
        }
    }
}

public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public let code: UInt32
    public let modifiers: UInt32
    public let name: String

    public var id: UInt32 { (modifiers << 8) | code }

    public init(code: UInt32, modifiers: UInt32, name: String) {
        self.code = code
        self.modifiers = modifiers
        self.name = name
    }

    public init(keyCode: Int, modifiers: NSEvent.ModifierFlags, name: String? = nil) {
        let resolvedCode = UInt32(keyCode)
        self.code = resolvedCode
        self.modifiers = Self.carbonModifiers(from: modifiers)
        self.name = name ?? Self.defaultKeyName(for: keyCode) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case code
        case modifiers
        case name
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedCode = try container.decode(UInt32.self, forKey: .code)
        let decodedModifiers = try container.decode(UInt32.self, forKey: .modifiers)
        let decodedName = try container.decodeIfPresent(String.self, forKey: .name)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        self.code = decodedCode
        self.modifiers = decodedModifiers
        if let decodedName, !decodedName.isEmpty {
            self.name = decodedName
        } else {
            self.name = Self.defaultKeyName(for: Int(decodedCode)) ?? "Key \(decodedCode)"
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(modifiers, forKey: .modifiers)
        try container.encode(name, forKey: .name)
    }

    public static func == (lhs: KeyCombo, rhs: KeyCombo) -> Bool {
        lhs.code == rhs.code && lhs.modifiers == rhs.modifiers
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(code)
        hasher.combine(modifiers)
    }

    public var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let relevant = flags.intersection([.command, .control, .option, .shift])
        var result: UInt32 = 0
        if relevant.contains(.command) { result |= UInt32(cmdKey) }
        if relevant.contains(.control) { result |= UInt32(controlKey) }
        if relevant.contains(.option) { result |= UInt32(optionKey) }
        if relevant.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    public static func modifierLabels(for flags: NSEvent.ModifierFlags) -> [String] {
        var result: [String] = []
        if flags.contains(.control) { result.append("⌃") }
        if flags.contains(.option) { result.append("⌥") }
        if flags.contains(.shift) { result.append("⇧") }
        if flags.contains(.command) { result.append("⌘") }
        return result
    }

    public func labels(in locale: ModaLocale = .shared) -> [String] {
        var result: [String] = []
        for (mask, symbol) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] {
            if modifiers & UInt32(mask) != 0 {
                result.append(symbol)
            }
        }
        result.append(keyLabel(in: locale))
        return result
    }

    public var labels: [String] {
        labels(in: .shared)
    }

    public func display(in locale: ModaLocale = .shared) -> String {
        labels(in: locale).joined()
    }

    public var display: String {
        display(in: .shared)
    }

    private func keyLabel(in locale: ModaLocale) -> String {
        let intCode = Int(code)
        if intCode == kVK_Space {
            return ModaHotKeyLocalization.localized("空格", in: locale)
        }
        if let symbol = Self.specialKeySymbols[intCode] {
            return symbol
        }
        if !name.isEmpty {
            return name
        }
        return Self.defaultKeyName(for: intCode) ?? ""
    }

    public var isReservedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let items = list?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        return isReservedBySystem(in: items)
    }

    public func isReservedBySystem(in symbolicHotKeys: [[String: Any]]) -> Bool {
        symbolicHotKeys.contains { item in
            guard item[kHISymbolicHotKeyEnabled] as? Bool == true else { return false }
            let itemCode = (item[kHISymbolicHotKeyCode] as? NSNumber)?.uint32Value
            let itemModifiers = (item[kHISymbolicHotKeyModifiers] as? NSNumber)?.uint32Value
            return itemCode == code && itemModifiers == modifiers
        }
    }

    public static func from(
        event: NSEvent,
        policy: HotKeyValidationPolicy = .standard,
        systemReservedChecker: ((KeyCombo) -> Bool)? = nil
    ) throws -> KeyCombo {
        let keyCode = Int(event.keyCode)
        let mods = carbonModifiers(from: event.modifierFlags)
        let resolvedName: String

        if let functionName = functionKeyName(for: keyCode) {
            resolvedName = functionName
        } else {
            let hasPrimaryModifier = (mods & UInt32(cmdKey | controlKey | optionKey)) != 0
            guard hasPrimaryModifier else {
                throw HotKeyValidationError.missingModifier
            }
            if keyCode == kVK_Space {
                resolvedName = "Space"
            } else if let symbol = specialKeySymbols[keyCode] {
                resolvedName = symbol
            } else {
                guard let text = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
                      text.count == 1,
                      text.rangeOfCharacter(from: .controlCharacters) == nil else {
                    throw HotKeyValidationError.unsupportedKey
                }
                resolvedName = text.uppercased()
            }
        }

        let combo = KeyCombo(code: UInt32(keyCode), modifiers: mods, name: resolvedName)
        try policy.validate(combo, systemReservedChecker: systemReservedChecker)
        return combo
    }

    public static func read(
        _ event: NSEvent,
        policy: HotKeyValidationPolicy = .standard,
        systemReservedChecker: ((KeyCombo) -> Bool)? = nil
    ) throws -> KeyCombo {
        try from(event: event, policy: policy, systemReservedChecker: systemReservedChecker)
    }

    public static func isFunctionKey(_ keyCode: Int) -> Bool {
        functionKeyCodes.contains(keyCode)
    }

    public static func defaultKeyName(for keyCode: Int) -> String? {
        if keyCode == kVK_Space { return "Space" }
        if let functionName = functionKeyName(for: keyCode) { return functionName }
        if let symbol = specialKeySymbols[keyCode] { return symbol }
        return ansiKeyNames[keyCode]
    }

    @MainActor
    public static func translatedKeyName(for keyCode: Int) -> String? {
        guard let virtualKeyCode = UInt16(exactly: keyCode) else { return nil }
        if keyCode == kVK_Space { return "Space" }
        if let special = functionKeyName(for: keyCode) ?? specialKeySymbols[keyCode] { return special }
        func layoutData(for source: TISInputSource?) -> Data? {
            guard let source, let rawPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
            let cfObject = Unmanaged<CFTypeRef>.fromOpaque(rawPtr).takeUnretainedValue()
            guard CFGetTypeID(cfObject) == CFDataGetTypeID(),
                  let data = cfObject as? Data,
                  data.count >= MemoryLayout<UCKeyboardLayout>.size else { return nil }
            return data
        }
        let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        guard let data = layoutData(for: current) ?? layoutData(for: TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()) else {
            return ansiKeyNames[keyCode]
        }
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status: OSStatus = data.withUnsafeBytes { rawBuffer in
            guard let layout = rawBuffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, virtualKeyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, chars.count, &length, &chars)
        }
        if status == noErr, length > 0 {
            let text = String(utf16CodeUnits: chars, count: length)
            if text.count == 1, text.rangeOfCharacter(from: .controlCharacters) == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text.uppercased()
            }
        }
        return ansiKeyNames[keyCode]
    }

    private static let functionKeyCodes: [Int] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    private static func functionKeyName(for keyCode: Int) -> String? {
        guard let index = functionKeyCodes.firstIndex(of: keyCode) else { return nil }
        return "F\(index + 1)"
    }

    private static let specialKeySymbols: [Int: String] = [
        kVK_Return: "↩",
        kVK_ANSI_KeypadEnter: "↩",
        kVK_Tab: "⇥",
        kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←",
        kVK_RightArrow: "→",
        kVK_UpArrow: "↑",
        kVK_DownArrow: "↓",
        kVK_Home: "↖",
        kVK_End: "↘",
        kVK_PageUp: "⇞",
        kVK_PageDown: "⇟",
    ]

    private static let ansiKeyNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
        kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`",
    ]
}
