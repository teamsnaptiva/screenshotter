import Carbon.HIToolbox
import Foundation

/// Modifier keys of a keystroke.
public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let shift = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)
    public static let function = KeyModifiers(rawValue: 1 << 4)
}

/// Turns key presses into the labels shown on keystroke badges, such as "⌘⇧4", "⌥←" or "Return".
public enum KeystrokeFormatter {
    /// Symbols of keys that have no printable character, by virtual key code.
    static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "␣", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞",
        kVK_PageDown: "⇟", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_Help: "?⃝",
    ]

    /// Keys that are worth showing on their own even without modifiers (navigation and editing keys).
    static let standaloneKeys: Set<Int> = [
        kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape, kVK_Delete, kVK_ForwardDelete, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow,
        kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9,
        kVK_F10, kVK_F11, kVK_F12,
    ]

    /// The badge label for a key press, or nil when `filter` hides it.
    ///
    /// - Parameter characters: the characters the key produces without modifiers (`charactersIgnoringModifiers`).
    public static func label(keyCode: Int, characters: String?, modifiers: KeyModifiers, filter: KeystrokeFilter) -> String? {
        let special = specialKeys[keyCode]
        let isShortcut = !modifiers.intersection([.command, .control, .option]).isEmpty
        switch filter {
        case .shortcutsOnly:
            guard isShortcut || standaloneKeys.contains(keyCode) else { return nil }
        case .allKeys:
            break
        }
        let key: String
        if let special {
            key = special
        } else if let characters, let first = characters.first, !first.isWhitespace,
            first.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        {
            key = String(first).uppercased()
        } else {
            return nil
        }
        // A plain typed character (or a shifted one) shows as itself, without ⇧.
        if !isShortcut, special == nil {
            return modifiers.contains(.shift) ? key : key.lowercased()
        }
        return symbols(for: modifiers) + key
    }

    /// Modifier symbols in Apple's canonical order: ⌃ ⌥ ⇧ ⌘.
    public static func symbols(for modifiers: KeyModifiers) -> String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result
    }

    /// Whether typing is happening in a password field (secure input), when no keys may be recorded.
    public static var isSecureInputActive: Bool {
        IsSecureEventInputEnabled()
    }
}
