//
//  KeyboardBarSettingsView.swift
//  iGhostVT
//

import OrcaCore
import SwiftUI
import UIKit

// The bar it edits is a software-keyboard fixture the library defines only
// off Catalyst.
#if !targetEnvironment(macCatalyst)

    /// Old-Control-Center-style editor for the keyboard accessory bar: the keys
    /// on the bar sit in one reorderable list with red remove buttons, everything
    /// else waits below behind green add buttons, and a live preview mirrors the
    /// bar's own button styling.
    struct KeyboardBarSettingsView: View {
        @ObservedObject private var store = KeyboardBarStore.shared
        @State private var showsCustomKeySheet = false
        @State private var editedEntry: KeyboardBarStore.Entry?
        @State private var editedCustom: EditedKey?
        @AppStorage(KeyboardBarStore.smartRailKey) private var showsAgentKeys = true
        @AppStorage(KeyboardBarStore.hidesWithHardwareKeyboardKey) private var hidesWithHardwareKeyboard = false

        var body: some View {
            List {
                previewSection
                includedSection
                moreKeysSection
                yourKeysSection
                smartRailSection
                hardwareKeyboardSection
                resetSection
            }
            // Permanently in edit mode, the way the old Control Center editor
            // was: reorder handles always visible, no Edit button to find first.
            .environment(\.editMode, .constant(.active))
            .navigationTitle(String(localized: "app.terminalSettings.keyRow", defaultValue: "Key row"))
            .navigationBarTitleDisplayMode(.inline)
            // The same sheet as Add Custom Key… under More Keys, which sits
            // below every key on the bar and the whole spare list.
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { showsCustomKeySheet = true }) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Custom Key…")
                }
            }
            .sheet(isPresented: $showsCustomKeySheet) {
                CustomKeySheet(editing: nil) { key in
                    store.add(key)
                }
            }
            .background(Color.clear.sheet(item: $editedEntry) { entry in
                CustomKeySheet(editing: entry.key) { key in
                    store.replace(entry, with: key)
                }
            })
            .background(Color.clear.sheet(item: $editedCustom) { edited in
                CustomKeySheet(editing: edited.key) { key in
                    store.replaceCustom(edited.key, with: key)
                }
            })
        }

        // MARK: - Preview

        private var previewSection: some View {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DS.Padding.s) {
                        ForEach(store.entries) { entry in
                            KeyboardBarKeyGlyph(key: entry.key)
                        }
                    }
                    .padding(.horizontal, DS.Padding.xs)
                    .frame(minHeight: 52)
                }
                .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
            } header: {
                Text("Preview")
                    .font(DS.Font.caption)
            } footer: {
                Text(String(
                    localized: "orcaios.terminalKeys.previewFooter",
                    defaultValue: "The toolbar shows these keys in this order.\nMic and keyboard stay at the end."))
                .font(DS.Font.detail)
            }
        }

        // MARK: - Included keys

        private var includedSection: some View {
            Section {
                ForEach(store.entries) { entry in
                    HStack(spacing: DS.Padding.m) {
                        Button(action: { remove(entry) }) {
                            Image(systemName: "minus.circle.fill")
                                .font(DS.Font.symbol)
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Remove \(entry.key.displayName)"))

                        if entry.key.isCustom || entry.key.sentText != nil {
                            // A symbol or custom key opens the key editor.
                            Button(action: { editedEntry = entry }) {
                                HStack(spacing: DS.Padding.m) {
                                    rowGlyph(entry.key)
                                    entryLabel(entry.key)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(DS.Font.detail)
                                        .foregroundColor(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.primary)
                            .accessibilityHint(Text("Edit Key"))
                        } else {
                            rowGlyph(entry.key)
                            Text(entry.key.displayName)
                        }
                    }
                }
                .onMove { source, destination in
                    store.move(fromOffsets: source, toOffset: destination)
                }
            } header: {
                Text("On the Bar")
                    .font(DS.Font.caption)
            } footer: {
                Text(String(
                    localized: "orcaios.terminalKeys.barFooter",
                    defaultValue: "Drag to reorder.\nTap a key you made, or a character key, to edit it."))
                    .font(DS.Font.detail)
            }
        }

        // MARK: - More keys

        private var moreKeysSection: some View {
            Section {
                ForEach(store.availableKeys, id: \.self) { key in
                    HStack(spacing: DS.Padding.m) {
                        addButton { store.add(key) }
                            .accessibilityLabel(Text("Add \(key.displayName)"))
                        rowGlyph(key)
                        Text(key.displayName)
                    }
                }

                HStack(spacing: DS.Padding.m) {
                    addButton { store.add(.divider) }
                        .accessibilityLabel(Text("Add Divider"))
                    KeyboardBarKeyGlyph(key: .divider, size: 28)
                    Text("Divider")
                    Spacer()
                    Text("Multiple allowed")
                        .font(DS.Font.detail)
                        .foregroundColor(.secondary)
                }
            } header: {
                Text("More Keys")
                    .font(DS.Font.caption)
            }
        }

        // MARK: - Your keys

        private struct EditedKey: Identifiable {
            let key: KeyboardBarKey
            var id: String { key.code }
        }

        /// Keys the reader made. They are in the Shortcuts panel whether or
        /// not they are on the bar.
        private var yourKeysSection: some View {
            Section {
                ForEach(store.customKeys, id: \.self) { key in
                    let name = CustomKeySheet.name(of: key)
                    HStack(spacing: DS.Padding.m) {
                        Button(action: { withAnimation { store.deleteCustom(key) } }) {
                            Image(systemName: "minus.circle.fill")
                                .font(DS.Font.symbol)
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(String(
                            localized: "components.terminalShortcutSettings.deleteKey", defaultValue: "Delete \(name)"))
                        Button(action: { editedCustom = EditedKey(key: key) }) {
                            HStack(spacing: DS.Padding.m) {
                                rowGlyph(key)
                                entryLabel(key)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.primary)
                        .accessibilityHint(Text("Edit Key"))
                        if !store.entries.contains(where: { $0.key == key }) {
                            addButton { store.add(key) }
                                .accessibilityLabel(Text("Add \(name)"))
                        }
                    }
                }
                Button(action: { showsCustomKeySheet = true }) {
                    HStack(spacing: DS.Padding.m) {
                        Image(systemName: "plus.circle.fill")
                            .font(DS.Font.symbol)
                            .foregroundColor(.green)
                        Text(String(localized: "components.terminalShortcutSettings.newKey", defaultValue: "New key…"))
                            .foregroundColor(.primary)
                    }
                }
                .buttonStyle(.borderless)
            } header: {
                Text(String(localized: "components.terminalShortcutSettings.yourKeys", defaultValue: "Your keys"))
                    .font(DS.Font.caption)
            }
        }

        private var smartRailSection: some View {
            Section {
                Toggle(String(localized: "components.smartRailRow.title", defaultValue: "Smart rail"), isOn: $showsAgentKeys)
            } footer: {
                Text(String(localized: "components.smartRailRow.subtitle", defaultValue: "Shows keys for what your agent is doing"))
                    .font(DS.Font.detail)
            }
        }

        private var resetSection: some View {
            Section {
                Button(String(localized: "components.terminalShortcutSettings.resetKeys", defaultValue: "Reset keys"), role: .destructive) {
                    withAnimation { store.reset() }
                }
                .disabled(store.isDefaultArrangement)
            }
        }

        private var hardwareKeyboardSection: some View {
            Section {
                Toggle("Hide with Hardware Keyboard", isOn: $hidesWithHardwareKeyboard)
            } footer: {
                Text(
                    """
                    The bar stays down while you type on a hardware keyboard. It \
                    comes back with the onscreen keyboard, such as when a \
                    keyboard case is folded back.
                    """,
                )
                    .font(DS.Font.detail)
            }
        }

        private func addButton(action: @escaping () -> Void) -> some View {
            Button(action: { withAnimation { action() } }) {
                Image(systemName: "plus.circle.fill")
                    .font(DS.Font.symbol)
                    .foregroundColor(.green)
            }
            .buttonStyle(.borderless)
        }

        /// A list row's picture of a key. A plain symbol key — one with no
        /// nickname — shows its first character in the circle; the row's
        /// name spells the rest.
        @ViewBuilder
        private func rowGlyph(_ key: KeyboardBarKey) -> some View {
            if case let .symbol(text) = key {
                Text(verbatim: text.first.map(String.init) ?? "")
                    .font(.system(size: 28 * 0.42, weight: .semibold, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle().fill(Color(uiColor: .systemGray5).opacity(0.92)),
                    )
                    .accessibilityHidden(true)
            } else {
                KeyboardBarKeyGlyph(key: key, size: 28, maxCharacters: 8)
            }
        }

        /// A custom key drawn as something other than its text names what it
        /// sends underneath.
        @ViewBuilder
        private func entryLabel(_ key: KeyboardBarKey) -> some View {
            if key.look != nil, let text = key.sentText?.trimmingCharacters(in: .newlines) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(key.displayName)
                        .multilineTextAlignment(.leading)
                    Text(String(
                        format: NSLocalizedString("Sends “%@”", comment: "What a custom accessory key types"),
                        text,
                    ))
                    .font(DS.Font.detail)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }
            } else {
                Text(key.displayName)
                    .multilineTextAlignment(.leading)
            }
        }

        private func remove(_ entry: KeyboardBarStore.Entry) {
            withAnimation { store.remove(entry) }
        }
    }

    /// One key rendered the way the accessory bar itself renders it: the same
    /// circular backdrop — a capsule around a label wider than the circle —
    /// the same SF Symbol or monospaced label, and the same small dot for a
    /// divider.
    struct KeyboardBarKeyGlyph: View {
        let key: KeyboardBarKey
        var size: CGFloat = 36
        /// A list row's glyph shows at most this many characters of a label,
        /// so a long key leaves room for its name; the preview shows it whole.
        var maxCharacters: Int?

        var body: some View {
            Group {
                if key == .divider {
                    Circle()
                        .fill(Color.secondary.opacity(0.28))
                        .frame(width: 6, height: 6)
                        .frame(width: size, height: size)
                } else {
                    switch key.glyph {
                    case let .picture(picture):
                        // The bar fills the circle with it, cropped to the edge.
                        Image(uiImage: picture)
                            .resizable()
                            .scaledToFill()
                            .frame(width: size, height: size)
                            .clipShape(Circle())
                    case let .image(image):
                        Image(uiImage: image)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .foregroundColor(.primary)
                            .frame(width: size * 0.5, height: size * 0.5)
                            .frame(width: size, height: size)
                            .background(
                                Circle().fill(Color(uiColor: .systemGray5).opacity(0.92)),
                            )
                    case let .text(label):
                        // The bar's own label: all of it, on one line.
                        Text(shortened(label))
                            .font(.system(size: size * 0.36, weight: .semibold, design: .monospaced))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, size * 0.22)
                            .frame(minWidth: size, minHeight: size, maxHeight: size)
                            .background(
                                Capsule().fill(Color(uiColor: .systemGray5).opacity(0.92)),
                            )
                    }
                }
            }
            .accessibilityHidden(true)
        }

        private func shortened(_ label: String) -> String {
            guard let maxCharacters, label.count > maxCharacters else { return label }
            return label.prefix(maxCharacters - 1) + "…"
        }
    }

    /// A key of the reader's own (CustomKeyModal.tsx), new or edited: a combination built from switches, or
    /// text to type with a name for the key.
    ///
    /// Not mentioned on the sheet: an image dropped on it fills the key, and a button throws it away.
    struct CustomKeySheet: View {
        private enum Kind { case combo, text }

        let isEditing: Bool
        /// A key drawn as an SF Symbol keeps it while no name is given;
        /// the editor itself does not offer symbols.
        private let symbolLook: KeyboardBarKeyLook?
        let onSave: (KeyboardBarKey) -> Void
        @Environment(\.dismiss) private var dismiss
        @State private var kind = Kind.combo
        @State private var modifiers: TerminalKeyModifiers = .control
        @State private var key = TerminalKeyBytes.Key.character("c")
        @State private var text = ""
        @State private var name = ""
        @State private var pressesEnter = true
        /// The key's saved picture, until a drop replaces it or it is deleted.
        @State private var pictureName: String?
        @State private var droppedPicture: UIImage?
        @State private var fillsWithPicture = false

        init(editing key: KeyboardBarKey?, onSave: @escaping (KeyboardBarKey) -> Void) {
            isEditing = key != nil
            self.onSave = onSave
            var symbol: KeyboardBarKeyLook?
            if case let .combo(bytes) = key {
                _modifiers = State(initialValue: bytes.modifiers)
                _key = State(initialValue: bytes.key)
            } else if let sent = key?.sentText {
                _kind = State(initialValue: .text)
                _pressesEnter = State(initialValue: sent.hasSuffix("\r"))
                _text = State(initialValue: sent.hasSuffix("\r") ? String(sent.dropLast()) : sent)
                switch key?.look {
                case let .label(label): _name = State(initialValue: label)
                case let .picture(file):
                    _pictureName = State(initialValue: file)
                    _fillsWithPicture = State(initialValue: true)
                case let look?: symbol = look
                case nil: break
                }
            }
            symbolLook = symbol
        }

        /// What a key is called where there is room for a word.
        static func name(of key: KeyboardBarKey) -> String {
            switch key {
            case let .combo(bytes): bytes.label
            case let .custom(_, .label(label)): label
            default: key.sentText?.trimmingCharacters(in: .newlines) ?? key.displayName
            }
        }

        private var combo: TerminalKeyBytes? { TerminalKeyBytes(key, modifiers) }

        private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

        /// The start of the text, for a key given no name.
        private var fallbackName: String { String(trimmed.prefix(12)) }

        private var shownName: String {
            let own = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return own.isEmpty ? fallbackName : own
        }

        private var hasPicture: Bool { droppedPicture != nil || pictureName != nil }

        /// A dropped picture is written only here, on Save.
        private func makeKey() -> KeyboardBarKey? {
            guard kind == .text else { return combo.map(KeyboardBarKey.combo) }
            guard !trimmed.isEmpty else { return nil }
            let sent = pressesEnter ? text + "\r" : text
            if fillsWithPicture, let file = droppedPicture.flatMap(KeyboardBarPictures.save) ?? pictureName {
                return .custom(text: sent, look: .picture(file))
            }
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let symbolLook { return .custom(text: sent, look: symbolLook) }
                if !pressesEnter, text.count == 1 { return .symbol(text) }
            }
            return .custom(text: sent, look: .label(shownName))
        }

        var body: some View {
            NavigationStack {
                Form {
                    Picker("", selection: $kind) {
                        Text(String(localized: "components.customKeyModal.keyCombo", defaultValue: "Key combo")).tag(Kind.combo)
                        Text(String(localized: "components.customKeyModal.text", defaultValue: "Text")).tag(Kind.text)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    if kind == .combo { comboSection } else { textSections }
                }
                .onImageDrop { image in
                    droppedPicture = image
                    fillsWithPicture = true
                    kind = .text
                }
                .navigationTitle(isEditing
                    ? String(localized: "Edit Key") : String(localized: "components.customKeyModal.title", defaultValue: "Add a key"))
                .navigationSubtitle(kind == .combo ? combo?.label ?? "" : shownName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "common.cancel", defaultValue: "Cancel")) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isEditing
                            ? String(localized: "Save") : String(localized: "components.customKeyModal.add", defaultValue: "Add")
                        ) {
                            guard let made = makeKey() else { return }
                            onSave(made)
                            dismiss()
                        }
                        .disabled(kind == .combo ? combo == nil : trimmed.isEmpty)
                    }
                }
            }
        }

        private var comboSection: some View {
            Section {
                Toggle("Ctrl", isOn: held(.control))
                Toggle("Alt", isOn: held(.alt))
                Toggle("Shift", isOn: held(.shift))
                NavigationLink {
                    KeyPicker(key: $key)
                } label: {
                    LabeledContent(String(localized: "components.customKeyModal.key", defaultValue: "Key"), value: Self.label(key))
                }
            }
        }

        private func held(_ modifier: TerminalKeyModifiers) -> Binding<Bool> {
            Binding(
                get: { modifiers.contains(modifier) },
                set: { on in if on { modifiers.insert(modifier) } else { modifiers.remove(modifier) } })
        }

        fileprivate static func label(_ key: TerminalKeyBytes.Key) -> String {
            switch key {
            case let .named(name): name.label
            case let .character(text): text.uppercased()
            }
        }

        @ViewBuilder
        private var textSections: some View {
            Section {
                LiteralTextField(
                    placeholder: String(localized: "components.customKeyModal.commandPlaceholder", defaultValue: "e.g. pnpm build"),
                    text: $text,
                    accessibilityLabel: String(localized: "components.customKeyModal.text", defaultValue: "Text"),
                )
            } header: {
                Text(String(localized: "components.customKeyModal.text", defaultValue: "Text"))
            }
            Section {
                LiteralTextField(
                    placeholder: fallbackName.isEmpty
                        ? String(localized: "components.customKeyModal.labelPlaceholder", defaultValue: "e.g. Build") : fallbackName,
                    text: $name,
                    accessibilityLabel: String(localized: "components.customKeyModal.name", defaultValue: "Name on the key"),
                )
                if hasPicture {
                    Toggle("Fill with Image", isOn: $fillsWithPicture)
                    Button("Delete Image", role: .destructive) {
                        droppedPicture = nil
                        pictureName = nil
                        fillsWithPicture = false
                    }
                }
            } header: {
                Text(String(localized: "components.customKeyModal.name", defaultValue: "Name on the key"))
            }
            Section {
                Toggle(String(localized: "components.customKeyModal.pressEnter", defaultValue: "Press Enter"), isOn: $pressesEnter)
            }
        }
    }

    /// The key of a combination: any character, or one from the grids.
    private struct KeyPicker: View {
        @Binding var key: TerminalKeyBytes.Key
        @State private var typed = ""
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            Form {
                Section {
                    // Empty, with the current key as its placeholder, so any
                    // typed character picks a new one.
                    LiteralTextField(
                        placeholder: placeholder,
                        text: $typed,
                        accessibilityLabel: String(
                            localized: "components.customKeyModal.letterOrSymbol", defaultValue: "Letter, number or symbol"),
                    )
                    .onChange(of: typed) { _, next in
                        guard let character = next.last.map({ String($0).lowercased() }), TerminalKeyBytes(.character(character)) != nil else {
                            typed = ""
                            return
                        }
                        pick(.character(character))
                    }
                } header: {
                    Text(String(localized: "components.customKeyModal.letterOrSymbol", defaultValue: "Letter, number or symbol"))
                }
                grid(String(localized: "components.customKeyModal.editing", defaultValue: "Editing"), TerminalKeyBytes.Name.editing, columns: 4)
                grid(
                    String(localized: "components.customKeyModal.navigation", defaultValue: "Navigation"), TerminalKeyBytes.Name.navigation,
                    columns: 4)
                grid(String(localized: "components.customKeyModal.function", defaultValue: "Function"), TerminalKeyBytes.Name.function, columns: 6)
            }
            .navigationTitle(String(localized: "components.customKeyModal.key", defaultValue: "Key"))
            .navigationBarTitleDisplayMode(.inline)
        }

        private var placeholder: String {
            if case .character = key { CustomKeySheet.label(key) } else { "C" }
        }

        private func pick(_ next: TerminalKeyBytes.Key) {
            key = next
            dismiss()
        }

        private func grid(_ title: String, _ names: [TerminalKeyBytes.Name], columns: Int) -> some View {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    ForEach(names, id: \.self) { name in
                        let selected = key == .named(name)
                        Button { pick(.named(name)) } label: {
                            Text(verbatim: name.label)
                                .font(.system(size: 15, design: .monospaced))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .foregroundColor(selected ? Color(uiColor: Palette.onAccent) : .primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(Color(uiColor: selected ? Palette.accentBlue : Palette.translucentFill)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                Text(verbatim: title)
            }
        }
    }

#endif
