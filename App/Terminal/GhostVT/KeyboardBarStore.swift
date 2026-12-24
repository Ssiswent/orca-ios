//
//  KeyboardBarStore.swift
//  iGhostVT
//

import Foundation
import OrcaCore
import UIKit

/// How a custom key is drawn on the bar, apart from what it sends: a label of
/// its own, an SF Symbol, or a picture filling the button (a file in
/// `KeyboardBarPictures`).
enum KeyboardBarKeyLook: Hashable {
    case label(String)
    case systemImage(String)
    case picture(String)
}

/// One key of the terminal's toolbar, as the settings editor sees it, with a
/// stable string code per case so the user's arrangement survives in
/// `UserDefaults`.
enum KeyboardBarKey: Hashable {
    /// Items that open or do something rather than send a key.
    enum Action: String, CaseIterable {
        case dpad, shortcuts, history, commands, photo, file
    }

    /// What the key shows.
    enum Glyph {
        case text(String)
        case image(UIImage)
        /// Fills the button.
        case picture(UIImage)
    }

    case action(Action)
    /// A key with its modifiers, such as Ctrl+C or ⇧Tab.
    case combo(TerminalKeyBytes)
    case esc
    case tab
    case ctrl
    case alt
    case command
    case arrowLeft
    case arrowUp
    case arrowDown
    case arrowRight
    case paste
    case divider
    case symbol(String)
    /// A key that sends `text` and is drawn as `look`. A custom key with
    /// neither a label nor a symbol is a plain `symbol`.
    case custom(text: String, look: KeyboardBarKeyLook)

    /// The persisted shape of a `custom` key, after `custom:` in its code.
    private struct CustomCode: Codable {
        var text: String
        var label: String? = nil
        var image: String? = nil
        var picture: String? = nil
    }

    var code: String {
        switch self {
        case .esc: "esc"
        case .tab: "tab"
        case .ctrl: "ctrl"
        case .alt: "alt"
        case .command: "command"
        case .arrowLeft: "left"
        case .arrowUp: "up"
        case .arrowDown: "down"
        case .arrowRight: "right"
        case .paste: "paste"
        case .divider: "divider"
        case let .action(action): "act:\(action.rawValue)"
        case let .combo(key): "combo:" + Self.encode(key)
        case let .symbol(symbol): "sym:\(symbol)"
        case let .custom(text, .label(label)):
            "custom:" + Self.encode(CustomCode(text: text, label: label))
        case let .custom(text, .systemImage(name)):
            "custom:" + Self.encode(CustomCode(text: text, image: name))
        case let .custom(text, .picture(name)):
            "custom:" + Self.encode(CustomCode(text: text, picture: name))
        }
    }

    private static func encode(_ custom: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(custom)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// What the key types, for keys the editor can change; `nil` for the
    /// standard keys.
    var sentText: String? {
        switch self {
        case let .symbol(symbol): symbol
        case let .custom(text, _): text
        default: nil
        }
    }

    var look: KeyboardBarKeyLook? {
        if case let .custom(_, look) = self { look } else { nil }
    }

    init?(code: String) {
        switch code {
        case "esc": self = .esc
        case "tab": self = .tab
        case "ctrl": self = .ctrl
        case "alt": self = .alt
        case "command": self = .command
        case "left": self = .arrowLeft
        case "up": self = .arrowUp
        case "down": self = .arrowDown
        case "right": self = .arrowRight
        case "paste": self = .paste
        case "divider": self = .divider
        default:
            if code.hasPrefix("act:") {
                guard let action = Action(rawValue: String(code.dropFirst(4))) else { return nil }
                self = .action(action)
                return
            }
            if code.hasPrefix("combo:") {
                guard let key = try? JSONDecoder().decode(TerminalKeyBytes.self, from: Data(code.dropFirst(6).utf8)) else { return nil }
                self = .combo(key)
                return
            }
            if code.hasPrefix("custom:") {
                let data = Data(code.dropFirst(7).utf8)
                guard let custom = try? JSONDecoder().decode(CustomCode.self, from: data),
                      !custom.text.isEmpty
                else { return nil }
                if let picture = custom.picture, !picture.isEmpty {
                    self = .custom(text: custom.text, look: .picture(picture))
                } else if let image = custom.image, !image.isEmpty {
                    self = .custom(text: custom.text, look: .systemImage(image))
                } else if let label = custom.label, !label.isEmpty {
                    self = .custom(text: custom.text, look: .label(label))
                } else {
                    self = .symbol(custom.text)
                }
                return
            }
            guard code.hasPrefix("sym:") else { return nil }
            let symbol = String(code.dropFirst(4))
            guard !symbol.isEmpty else { return nil }
            self = .symbol(symbol)
        }
    }

    /// The named key this stands for, when it is one: held modifiers join it.
    var bytes: TerminalKeyBytes? {
        switch self {
        case .esc: TerminalKeyBytes(.escape)
        case .tab: TerminalKeyBytes(.tab)
        case .arrowLeft: TerminalKeyBytes(.arrowLeft)
        case .arrowUp: TerminalKeyBytes(.arrowUp)
        case .arrowDown: TerminalKeyBytes(.arrowDown)
        case .arrowRight: TerminalKeyBytes(.arrowRight)
        case let .combo(key): key
        case let .symbol(text): TerminalKeyBytes(.character(text))
        case let .custom(text, _): TerminalKeyBytes(.character(text))
        default: nil
        }
    }

    /// One the reader made, rather than one of the catalog's.
    var isCustom: Bool {
        switch self {
        case .custom: true
        case .symbol, .combo: !KeyboardBarStore.isInCatalog(self)
        default: false
        }
    }

    @MainActor
    var glyph: Glyph {
        switch self {
        case .esc: .text("Esc")
        case .tab: .text("Tab")
        case .ctrl: .text("Ctrl")
        case .alt: .text("Alt")
        case .command: .text("⌘")
        case .arrowLeft: .text("←")
        case .arrowUp: .text("↑")
        case .arrowDown: .text("↓")
        case .arrowRight: .text("→")
        case .paste: .image(Lucide.clipboard.image(size: 20))
        case .divider: .text("")
        case .action(.dpad): .image(Lucide.gamepadDirectional.image(size: 20))
        case .action(.shortcuts): .image(Lucide.listTree.image(size: 20))
        case .action(.history): .image(Lucide.history.image(size: 20))
        case .action(.commands): .image(Lucide.squareChevronRight.image(size: 20))
        case .action(.photo): .image(Lucide.image.image(size: 20))
        case .action(.file): .image(Lucide.paperclip.image(size: 20))
        case .combo(TerminalKeyBytes(.backspace)): .image(Lucide.delete.image(size: 20))
        case let .combo(key): .text(key.barLabel)
        case let .symbol(text): .text(text)
        case let .custom(_, .label(label)): .text(label)
        case let .custom(text, .systemImage(name)):
            // A name no SF Symbol answers to (one from a newer system)
            // shows the text instead of an empty button.
            UIImage(systemName: name).map(Glyph.image) ?? .text(text)
        case let .custom(text, .picture(name)):
            KeyboardBarPictures.image(named: name).map(Glyph.picture) ?? .text(text)
        }
    }

    var displayName: String {
        switch self {
        case .esc: String(localized: "Escape")
        case .tab: String(localized: "Tab")
        case .ctrl: String(localized: "Control")
        case .alt: String(localized: "Option")
        case .command: String(localized: "Command")
        case .arrowLeft: String(localized: "Left Arrow")
        case .arrowUp: String(localized: "Up Arrow")
        case .arrowDown: String(localized: "Down Arrow")
        case .arrowRight: String(localized: "Right Arrow")
        case .paste: String(localized: "Paste")
        case .divider: String(localized: "Divider")
        case .action(.dpad): String(localized: "session.terminalToolbar.directionPad", defaultValue: "D-pad")
        case .action(.shortcuts): String(localized: "session.terminalToolbar.shortcuts", defaultValue: "Shortcuts")
        case .action(.history): String(localized: "session.terminalToolbar.history", defaultValue: "History")
        case .action(.commands): String(localized: "session.quickCommandsSheet.title", defaultValue: "Quick Commands")
        case .action(.photo): String(localized: "session.terminalMoreKeys.photo", defaultValue: "Photo")
        case .action(.file): String(localized: "session.terminalMoreKeys.file", defaultValue: "File")
        case let .combo(key): key.barLabel
        case let .symbol(symbol), let .custom(_, .label(symbol)), let .custom(symbol, .systemImage), let .custom(symbol, .picture):
            String(
                format: NSLocalizedString("Key “%@”", comment: "A symbol key of the accessory bar"),
                symbol,
            )
        }
    }
}

/// App-wide arrangement of the keyboard accessory bar: which keys it shows
/// and in what order. Every window's tabs follow it live.
@MainActor
final class KeyboardBarStore: ObservableObject {
    static let shared = KeyboardBarStore()

    /// Settings ▸ Accessory Keys ▸ Hide with Hardware Keyboard: the bar
    /// stays down while a hardware keyboard is connected and the onscreen
    /// keys are not up (`LockableTerminalView.inputAccessoryView`) — a
    /// folio folded back is connected, and its owner types on the screen.
    static let hidesWithHardwareKeyboardKey = "KeyboardBar.hidesWithHardwareKeyboard"

    static var hidesWithHardwareKeyboard: Bool {
        UserDefaults.standard.bool(forKey: hidesWithHardwareKeyboardKey)
    }

    /// One row of the arrangement. The identity is per instance, not per key,
    /// so repeated dividers reorder independently.
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let key: KeyboardBarKey
    }

    @Published private(set) var entries: [Entry]

    private static let defaultsKey = "KeyboardBar.enabledKeys"

    private static let customKey = "KeyboardBar.customKeys"

    private static let defaultCodes = ["ctrl", "esc", "tab", "act:dpad", "act:shortcuts", "paste", "act:history"]

    private nonisolated static let namedKeys: [TerminalKeyBytes.Name] = [
        .enter, .space, .backspace, .delete, .insert, .home, .end, .pageUp, .pageDown,
    ]

    /// Every non-divider key the editor offers, in the order the "more keys"
    /// list presents them. Keys already on the bar are filtered out.
    private nonisolated static let catalog: [KeyboardBarKey] =
        [.ctrl, .esc, .tab, .action(.dpad), .action(.shortcuts), .paste, .action(.history), .action(.commands),
         .action(.photo), .action(.file), .alt, .command,
         .arrowLeft, .arrowUp, .arrowDown, .arrowRight, .combo(TerminalKeyBytes(.tab, .shift))]
        + namedKeys.map { .combo(TerminalKeyBytes($0)) }
        + ["c", "d", "l", "z", "r", "a", "e", "w", "u"].compactMap {
            TerminalKeyBytes(.character($0), .control).map(KeyboardBarKey.combo)
        }
        + TerminalKeyBytes.Name.function.map { .combo(TerminalKeyBytes($0)) }
        + [
            "|", "/", "~", "-", "_", "`", "'", "\"",
            ";", ":", ",", ".", "=", "+", "*", "&",
            "[", "]", "{", "}", "(", ")", "<", ">",
            "?", "!", "@", "#", "$", "%", "^", "\\",
        ].map(KeyboardBarKey.symbol)

    nonisolated static func isInCatalog(_ key: KeyboardBarKey) -> Bool {
        catalog.contains(key)
    }

    /// The keys the reader made, on the bar or not.
    @Published private(set) var customKeys: [KeyboardBarKey]

    private init() {
        let codes = UserDefaults.standard.stringArray(forKey: Self.defaultsKey)
            ?? Self.defaultCodes
        let bar = codes.compactMap(KeyboardBarKey.init(code:))
        entries = bar.map(Entry.init(key:))
        var custom = (UserDefaults.standard.stringArray(forKey: Self.customKey) ?? []).compactMap(KeyboardBarKey.init(code:))
        for key in bar where key.isCustom && !custom.contains(key) { custom.append(key) }
        customKeys = custom
    }

    /// Whether the agent's keys for what it is doing join the toolbar.
    static let smartRailKey = "KeyboardBar.agentKeys"

    static var showsAgentKeys: Bool {
        UserDefaults.standard.object(forKey: smartRailKey) as? Bool ?? true
    }

    /// Keeps a key the reader made, off the bar until it is added there.
    func addCustom(_ key: KeyboardBarKey) {
        guard !customKeys.contains(key) else { return }
        customKeys.append(key)
        persist()
    }

    /// Deletes a key the reader made, from the bar too.
    func deleteCustom(_ key: KeyboardBarKey) {
        customKeys.removeAll { $0 == key }
        entries.removeAll { $0.key == key }
        persist()
    }

    /// Catalog keys not currently on the bar. Dividers are added through
    /// their own control and simply disappear when removed.
    var availableKeys: [KeyboardBarKey] {
        let enabled = Set(entries.map(\.key))
        return Self.catalog.filter { !enabled.contains($0) }
    }

    var isDefaultArrangement: Bool {
        entries.map(\.key.code) == Self.defaultCodes
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        entries.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    func remove(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        persist()
    }

    func add(_ key: KeyboardBarKey) {
        guard key == .divider || !entries.contains(where: { $0.key == key }) else { return }
        entries.append(Entry(key: key))
        if key.isCustom, !customKeys.contains(key) { customKeys.append(key) }
        persist()
    }

    /// Puts `key` where `entry` is, keeping its place on the bar — the key
    /// editor's Save.
    func replace(_ entry: Entry, with key: KeyboardBarKey) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index] = Entry(key: key)
        if let old = customKeys.firstIndex(of: entry.key) {
            if key.isCustom { customKeys[old] = key } else { customKeys.remove(at: old) }
        } else if key.isCustom {
            customKeys.append(key)
        }
        persist()
    }

    /// The same for a key that is not on the bar.
    func replaceCustom(_ key: KeyboardBarKey, with next: KeyboardBarKey) {
        guard let index = customKeys.firstIndex(of: key) else { return }
        customKeys[index] = next
        persist()
    }

    func reset() {
        entries = Self.defaultCodes
            .compactMap(KeyboardBarKey.init(code:))
            .map(Entry.init(key:))
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(entries.map(\.key.code), forKey: Self.defaultsKey)
        UserDefaults.standard.set(customKeys.map(\.code), forKey: Self.customKey)
        KeyboardBarPictures.removeAll(except: Set((entries.map(\.key) + customKeys).compactMap { key in
            if case let .custom(_, .picture(name)) = key { name } else { nil }
        }))
    }
}

extension TerminalKeyBytes {
    /// The label a narrow key has room for: `⌃C`, `⇧Tab`.
    var barLabel: String {
        if modifiers == .control, case .character = key { return "⌃" + String(label.dropFirst(5)) }
        if modifiers == .shift { return "⇧" + String(label.dropFirst(6)) }
        return label
    }
}
