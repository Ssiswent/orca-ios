//
//  LockableTerminalView.swift
//  iGhostVT
//

import GameController
import GhosttyTerminal
import UIKit

/// The app's terminal view: `TerminalView` plus the two locks.
///
/// The locks are for touch: a tab whose program takes taps of its own, or
/// one that is only being watched, should not have a stray touch raise the
/// software keyboard or move the focus. Hardware keys, paste and drops are
/// allowed under both; the program never notices a lock — output keeps
/// flowing, the surface keeps rendering, the session keeps running. The
/// blocking lives here, at the view — refuse hit testing and first
/// responder, or the software keyboard — instead of being scattered across
/// SwiftUI modifiers that each have to remember. Installed through
/// `TerminalViewState.makePlatformView` (see `TerminalTab`).
final class LockableTerminalView: TerminalView {
    /// When true touches never land (`hitTest` returns nil) and first
    /// responder is refused and released, so a tap cannot take the focus.
    /// Not an input barrier: with keyboard navigation on, the focus system
    /// still hands the view keys and the menu's Paste, which is allowed.
    var isInteractionLocked = false {
        didSet {
            updateAccessibility()
            guard isInteractionLocked, isFirstResponder else { return }
            resignFirstResponder()
        }
    }

    /// Keyboard lock: the software keyboard stays down. Touches, scrolling,
    /// selection, and hardware keys stay live — only the on-screen keyboard
    /// is refused.
    ///
    /// Swallowing the tap toggle is not enough on its own: the library
    /// becomes first responder from several other places — the long-press
    /// selection menu, a pointer click, the host's own `requestFocus` after a
    /// sheet dismisses — and each of those brought the keyboard back up. So
    /// the lock is enforced where every one of those paths ends instead, at
    /// the input view.
    var isSoftwareKeyboardLocked = false {
        didSet {
            guard isSoftwareKeyboardLocked != oldValue else { return }
            updateAccessibility()
            // The iPad shortcuts bar is not part of `inputAccessoryView`, and
            // an empty keyboard leaves it (and its dictation button) floating
            // over the terminal, stealing 40pt of grid. Empty its groups for
            // as long as the lock lasts.
            inputAssistantItem.leadingBarButtonGroups = []
            inputAssistantItem.trailingBarButtonGroups = []
            guard isFirstResponder else { return }
            // Already first responder: swap the input views in place, so
            // locking drops the keyboard that is up and unlocking brings it
            // back without the user having to tap again.
            reloadInputViews()
        }
    }

    /// Takes what a drop carries: the shell is on another device, so files
    /// are copied there first and their paths there are what gets pasted.
    var onDrop: (@MainActor ([NSItemProvider]) -> Void)?

    /// Takes a paste, from the menu, the edit action or ⌘V.
    var onPaste: (@MainActor () -> Void)?

    /// The keyboard came to this view, or left it.
    var onFocusChange: (@MainActor () -> Void)?

    var onBarVisibilityChange: (@MainActor () -> Void)?

    var onOpenURL: (@MainActor (URL) -> Void)?

    /// Whether a tap was for something other than the keyboard.
    var onTap: (@MainActor (CGPoint) -> Bool)?

    /// The terminal's width in columns, nil before the surface reported
    /// one. Copy as One Line reads where a row ends against it.
    var terminalColumns: (@MainActor () -> Int?)?

    var onFind: (@MainActor (String?) -> Void)?

    /// What the terminal offers UIKit as its keyboard while locked. An empty
    /// view keeps first-responder status — and with it the hardware key
    /// path — while leaving nothing to raise.
    private lazy var suppressedInputView = UIView(frame: .zero)

    override var canBecomeFirstResponder: Bool {
        !isInteractionLocked && super.canBecomeFirstResponder
    }

    #if !targetEnvironment(macCatalyst)
        @discardableResult
        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became {
                installCursorAccessories()
                updateCursorAccessories()
                onFocusChange?()
            }
            return became
        }

        @discardableResult
        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { onFocusChange?() }
            return resigned
        }
    #endif

    #if targetEnvironment(macCatalyst)
        /// Only the key window's terminal takes the keyboard. Every Mac
        /// window's scene is active at once, and each window hands its
        /// focus out on events of its own — its scene turning active, a tab
        /// whose shell exited, a session reconnecting, the helper's status
        /// — so a window behind took first responder and the keys left the
        /// window in front. Refused here, where every path ends (the host's
        /// `requestFocus`, the focus binding, a click); the window takes it
        /// back as it becomes key (`TerminalWindow.becomeKey`).
        @discardableResult
        override func becomeFirstResponder() -> Bool {
            guard window?.isKeyWindow == true else { return false }
            return super.becomeFirstResponder()
        }
    #endif

    override var inputView: UIView? {
        isSoftwareKeyboardLocked ? suppressedInputView : super.inputView
    }

    override var inputAccessoryView: UIView? {
        // The bar belongs to the keyboard; leaving it floating over a
        // keyboard that is not there reads as a half-open keyboard. Typing
        // on a hardware keyboard the user may not want it at all.
        if isSoftwareKeyboardLocked || barHiddenForHardwareKeyboard {
            return nil
        }
        return super.inputAccessoryView
    }

    /// Whether the onscreen keys are up, from the frame UIKit last announced
    /// for the keyboard. Connected is not the same as in use: a keyboard
    /// folio folded behind an iPad stays connected (`GCKeyboard` says so)
    /// while the person types on the onscreen keyboard, and the bar is what
    /// gives that keyboard Esc, Tab and the arrows — hiding it on the
    /// connection alone took them away. App-wide, like the keyboard: a
    /// terminal that joins a window while the keys are up knows they are.
    private static var softwareKeysOnScreen = false

    /// Taller than the strip a hardware keyboard leaves (the bar alone, or
    /// iPadOS's shortcuts bar, about 40–70 pt), shorter than any onscreen
    /// keyboard.
    private static let softwareKeysMinimumHeight: CGFloat = 120

    /// Settings ▸ Accessory Keys ▸ Hide with Hardware Keyboard, decided.
    /// Only the events that can change the answer — a keyboard connecting
    /// or going away, the keys coming up or going down, the setting flipping
    /// — move it (`updateHardwareKeyboardBar`). UIKit asks for the bar on
    /// every reload, and reloads come from everywhere: the library's
    /// geometry refreshes, and every `UserDefaults` write in the process,
    /// the app's own records of recent directories and remote tabs among
    /// them. When each of those recomputed the answer, a stale reading of
    /// the keys took the bar out from under the onscreen keyboard
    /// mid-sentence, at the moment some unrelated default was written.
    private(set) var barHiddenForHardwareKeyboard = false

    private var observesHardwareKeyboard = false

    private func observeHardwareKeyboard() {
        observesHardwareKeyboard = true
        let center = NotificationCenter.default
        for name in [.GCKeyboardDidConnect, .GCKeyboardDidDisconnect, UserDefaults.didChangeNotification] {
            center.addObserver(self, selector: #selector(hardwareKeyboardChanged), name: name, object: nil)
        }
        center.addObserver(
            self,
            selector: #selector(keyboardFrameWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(keyboardFrameDidChange),
            name: UIResponder.keyboardDidChangeFrameNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(sceneDidActivate(_:)),
            name: UIScene.didActivateNotification,
            object: nil,
        )
        updateHardwareKeyboardBar(reason: "window")
    }

    /// Frames announced while the window is not in front — Control Center,
    /// the app switcher, a notification pulled down — are the system
    /// putting the keyboard away for a moment, not the person putting the
    /// keys away. Taken at their word they left the keys "gone" under a
    /// keyboard that came straight back, and the next decision hid the bar.
    private var isInFront: Bool {
        window?.windowScene?.activationState == .foregroundActive
    }

    /// The on-screen height of the frame UIKit last announced for the
    /// keyboard. Zero means the keys are hidden or undocked — floating or
    /// split, which announce a zero frame — and only then is the layout
    /// guide asked.
    private static var dockedKeyboardHeight: CGFloat = 0

    /// A docked keyboard: the frame UIKit announces, in screen coordinates,
    /// as the keyboard starts to move — early enough that the bar comes up
    /// with the keys. A zero frame decides nothing yet: hidden and undocked
    /// read the same here, and the guide tells them apart once settled.
    @objc private nonisolated func keyboardFrameWillChange(_ notification: Notification) {
        let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        Task { @MainActor [weak self] in
            guard let self, let frame, isInFront, let screen = window?.screen else { return }
            let visible = frame.intersection(screen.bounds)
            let height = visible.isNull ? 0 : visible.height
            Self.dockedKeyboardHeight = height
            guard height > 0 else { return }
            noteKeyboardHeight(height, reason: "keyboard frame")
        }
    }

    /// An undocked keyboard only a layout guide that follows it can find.
    /// The window's guide, not this view's: SwiftUI moves the terminal above
    /// a docked keyboard, so this view's guide overlaps almost nothing. Read
    /// once the keyboard has settled, when the guide has too — and never
    /// over a docked frame: with a keyboard folio connected, iPadOS 26 puts
    /// the guide at the bar alone (0–60 pt) under 400 pt of onscreen keys,
    /// and each reading hid the bar the frame had just shown, dozens of
    /// times a second, the grid resizing with it.
    @objc private nonisolated func keyboardFrameDidChange() {
        Task { @MainActor [weak self] in
            guard let self, isInFront, Self.dockedKeyboardHeight == 0 else { return }
            measureUndockedKeyboard(reason: "keyboard settled")
        }
    }

    /// Back in front, an undocked keyboard is wherever the system put it
    /// back, and it may not announce that.
    @objc private nonisolated func sceneDidActivate(_ notification: Notification) {
        guard let scene = notification.object as AnyObject? else { return }
        let sceneID = ObjectIdentifier(scene)
        Task { @MainActor [weak self] in
            guard let self, Self.dockedKeyboardHeight == 0,
                  let windowScene = window?.windowScene, ObjectIdentifier(windowScene) == sceneID
            else { return }
            measureUndockedKeyboard(reason: "scene active")
        }
    }

    /// iOS 17 on; an older system has no guide that follows an undocked
    /// keyboard and takes the zero frame at its word.
    private func measureUndockedKeyboard(reason: String) {
        guard let window else { return }
        guard #available(iOS 17.0, *) else {
            noteKeyboardHeight(0, reason: reason)
            return
        }
        let guide = window.keyboardLayoutGuide
        guide.followsUndockedKeyboard = true
        window.layoutIfNeeded()
        noteKeyboardHeight(guide.layoutFrame.intersection(window.bounds).height, reason: reason)
    }

    /// The keyboard's height includes the bar when the bar is up; only
    /// what is left above it are keys.
    private func noteKeyboardHeight(_ height: CGFloat, reason: String) {
        var keysHeight = height
        if let bar = super.inputAccessoryView, bar.window != nil {
            keysHeight -= bar.bounds.height
        }
        Self.softwareKeysOnScreen = keysHeight >= Self.softwareKeysMinimumHeight
        updateHardwareKeyboardBar(reason: "\(reason), keys \(Int(keysHeight)) pt")
    }

    /// Nonisolated: `UserDefaults.didChangeNotification` is posted on
    /// whatever thread wrote the default (PencilKit's `registerDefaults`
    /// from a background queue was the first), and a main-actor method
    /// called there traps before it can hop.
    @objc private nonisolated func hardwareKeyboardChanged() {
        Task { @MainActor [weak self] in
            self?.updateHardwareKeyboardBar(reason: "keyboard or setting")
        }
    }

    /// Decides the bar afresh and reloads only when the decision moved, so
    /// a reload never takes the bar away on its own.
    private func updateHardwareKeyboardBar(reason: String) {
        let hides = KeyboardBarStore.hidesWithHardwareKeyboard
            && GCKeyboard.coalesced != nil
            && !Self.softwareKeysOnScreen
        guard hides != barHiddenForHardwareKeyboard else { return }
        barHiddenForHardwareKeyboard = hides
        onBarVisibilityChange?()
        guard isFirstResponder else { return }
        AppLog.info(.keyboard, "accessory bar \(hides ? "hidden" : "shown") (\(reason))")
        reloadInputViews()
    }

    /// A touch landed on a locked terminal — a tap or drag under the
    /// interaction lock, a tap that will raise no keyboard under the
    /// keyboard lock. The pane shows the lock's caption again, so a touch
    /// that does nothing says why. Hardware keys pass both locks and never
    /// call this.
    var onLockedTouch: (() -> Void)?
    /// UIKit hit-tests one touch several times; one notice per touch. Only
    /// a touch (or, under the interaction lock, a scroll) counts — a
    /// pointer hovering, a drag passing over, or an accessibility query
    /// hit-tests too, with another event type or none.
    private var lastLockedTouch: TimeInterval = 0

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isInteractionLocked || isSoftwareKeyboardLocked, let event,
           event.type == .touches || (isInteractionLocked && event.type == .scroll),
           self.point(inside: point, with: event),
           event.timestamp - lastLockedTouch > 0.3
        {
            lastLockedTouch = event.timestamp
            // Never from inside hit testing: the caption is SwiftUI state,
            // and UIKit is midway through routing this very touch.
            DispatchQueue.main.async { [weak self] in
                self?.onLockedTouch?()
            }
        }
        return isInteractionLocked ? nil : super.hitTest(point, with: event)
    }

    // MARK: - Accessibility

    /// The surface is one VoiceOver element: it draws its own grid, so there
    /// is nothing underneath for assistive technology to walk into. An
    /// interaction-locked view is no element at all — it refuses hit testing
    /// and first responder there, and an element would be a way back in;
    /// the pane's lock capsule still announces that state beside it.
    private func updateAccessibility() {
        isAccessibilityElement = !isInteractionLocked
        accessibilityLabel = String(localized: "session.terminal.inputLabel", defaultValue: "Terminal input")
        // Only the keyboard lock can be read here — the interaction lock
        // removes the element above. `TabLock` owns the wording the badge
        // and the capsule already speak.
        accessibilityValue = isSoftwareKeyboardLocked ? TabLock.keyboard.badgeTitle : nil
        // Output arrives without the user doing anything to prompt it.
        accessibilityTraits.insert(.updatesFrequently)
    }

    // MARK: - The app's shortcuts

    /// Presses taken by the app; their release must not reach the surface
    /// either, or ghostty sees a key go up that never came down.
    private var interceptedPresses: Set<UIPress> = []

    /// The app's chords (`KeyShortcuts`) go to the responder chain — the
    /// window answers, through `canPerformAction`, so a chord a menu item
    /// would grey out does nothing rather than reaching the shell. Every
    /// other press is the library's: the terminal's `pressesBegan` never
    /// calls `super`, so UIKit sees each key as handled and the menu's key
    /// commands never fire while a terminal has focus — which is why the
    /// claim has to be made here, before the library. Escape is never in
    /// the list: it always reaches the terminal.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = presses
        for press in presses {
            #if !targetEnvironment(macCatalyst)
                if let key = press.key, Self.switchesInputSource(key) {
                    updateCursorAccessories()
                    remaining.remove(press)
                    inputSourcePresses.insert(press)
                    UIApplication.shared.pressesBegan([press], with: event)
                    continue
                }
            #endif
            if let key = press.key, isPaste(key) {
                remaining.remove(press)
                interceptedPresses.insert(press)
                onPaste?()
                continue
            }
        }
        if !remaining.isEmpty {
            super.pressesBegan(remaining, with: event)
            holdQuickReleases(of: remaining)
        }
    }

    /// Presses that went down in the current run-loop turn, while a
    /// composing input mode (Pinyin, Kana, Hangul) is active.
    private var pressesThisTurn: Set<UIPress> = []

    /// Under a composing input mode the library loans a printable key to
    /// the input method and, for the process's first such key, finds out at
    /// the next run-loop turn whether the system handed it over. If the key
    /// is already up by then (a quick tap, or synthetic typing), it is
    /// passed on without its event, the input method never takes it, and
    /// the claim of the next key discards it: "echo" arrived as "cho".
    /// Holding a release that lands in the same turn as its press until
    /// after that check keeps the press down for it.
    private func holdQuickReleases(of presses: Set<UIPress>) {
        let language = textInputMode?.primaryLanguage?.lowercased() ?? ""
        guard language.hasPrefix("zh") || language.hasPrefix("ja") || language.hasPrefix("ko") else { return }
        if pressesThisTurn.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.pressesThisTurn.removeAll() }
        }
        pressesThisTurn.formUnion(presses)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let system = takeInputSourcePresses(from: presses)
        if !system.isEmpty {
            UIApplication.shared.pressesEnded(system, with: event)
        }
        let remaining = presses.subtracting(interceptedPresses).subtracting(system)
        interceptedPresses.subtract(presses)
        guard !remaining.isEmpty else { return }
        guard !pressesThisTurn.isDisjoint(with: remaining) else {
            super.pressesEnded(remaining, with: event)
            return
        }
        // Queued after the library's own check, which pressesBegan queued first.
        DispatchQueue.main.async { super.pressesEnded(remaining, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let system = takeInputSourcePresses(from: presses)
        if !system.isEmpty {
            UIApplication.shared.pressesCancelled(system, with: event)
        }
        let remaining = presses.subtracting(interceptedPresses).subtracting(system)
        interceptedPresses.subtract(presses)
        if !remaining.isEmpty {
            super.pressesCancelled(remaining, with: event)
        }
    }

    private var inputSourcePresses: Set<UIPress> = []

    private func takeInputSourcePresses(from presses: Set<UIPress>) -> Set<UIPress> {
        let taken = presses.intersection(inputSourcePresses)
        inputSourcePresses.subtract(taken)
        return taken
    }

    #if !targetEnvironment(macCatalyst)
        private var cursorAccessories: (any UIInteraction)?

        private func installCursorAccessories() {
            guard #available(iOS 17.0, *), cursorAccessories == nil else { return }
            let interaction = UITextSelectionDisplayInteraction(textInput: self, delegate: CursorAccessoryDelegate.shared)
            interaction.cursorView = ClearTextCursorView()
            addInteraction(interaction)
            cursorAccessories = interaction
        }

        private func updateCursorAccessories() {
            guard #available(iOS 17.0, *),
                  let interaction = cursorAccessories as? UITextSelectionDisplayInteraction
            else { return }
            interaction.isActivated = true
            interaction.setNeedsSelectionUpdate()
            interaction.layoutManagedSubviews()
        }

        private static var hasSeveralInputSources: Bool {
            UITextInputMode.activeInputModes.filter { mode in
                guard let language = mode.primaryLanguage else { return false }
                return language != "emoji" && language != "dictation"
            }.count > 1
        }

        /// Control-Space (or Control-Shift-Space) is the system's to switch
        /// the keyboard language with — unless Settings handed it back to
        /// the terminal (`InputSourceSwitch`).
        private static func switchesInputSource(_ key: UIKey) -> Bool {
            guard key.keyCode == .keyboardSpacebar else { return false }
            let modifiers = key.modifierFlags.intersection([.control, .shift, .alternate, .command])
            return (modifiers == .control || modifiers == [.control, .shift])
                && InputSourceSwitch.isEnabled
                && hasSeveralInputSources
        }

        override var keyCommands: [UIKeyCommand]? {
            guard InputSourceSwitch.isEnabled, Self.hasSeveralInputSources else { return super.keyCommands }
            return super.keyCommands?.filter { $0.input != " " || !$0.modifierFlags.contains(.control) }
        }
    #endif

    // MARK: - Paste

    /// What a copied selection is put on the pasteboard as.
    var copies: (@MainActor (String) -> String)?

    /// The library copies; what it wrote is then put right, and the reader told.
    override func copySelectedTextToPasteboard() -> Bool {
        guard super.copySelectedTextToPasteboard(), let text = UIPasteboard.general.string else {
            Toast.shared.show(
                String(localized: "session.useAccessorySelection.copyFailed", defaultValue: "Couldn't copy"), kind: .error)
            return false
        }
        if let copied = copies?(text), copied != text { UIPasteboard.general.string = copied }
        Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
        return true
    }

    /// The library would stage a copied file here and paste a path on this
    /// device, which the shell over there cannot open.
    override func paste(_ sender: Any?) {
        guard let onPaste else { return super.paste(sender) }
        onPaste()
    }

    private func isPaste(_ key: UIKey) -> Bool {
        onPaste != nil
            && key.modifierFlags.intersection([.command, .control, .alternate, .shift]) == .command
            && key.charactersIgnoringModifiers.lowercased() == "v"
    }

    #if !targetEnvironment(macCatalyst)
        /// The touch menu's Copy and Paste call the library's own directly;
        /// on a remote tab they are swapped for ones that go through the
        /// overrides.
        override func touchMenuItems(for context: TerminalTouchMenuContext) -> [UIMenuElement] {
            var items = routingClipboard(super.touchMenuItems(for: context))
            let find = UIAction(
                title: String(localized: "Find…"),
                image: UIImage(systemName: "magnifyingglass"),
                identifier: UIAction.Identifier("ighostvt.find"),
            ) { [weak self] _ in
                self?.onFind?(nil)
            }
            let selectAll = items.firstIndex { ($0 as? UIAction)?.identifier.rawValue == "terminal.selectAll" }
            let beforeSystemItems = max(0, items.count - context.systemMenuItems.count)
            items.insert(find, at: selectAll.map { $0 + 1 } ?? beforeSystemItems)
            return items
        }

        /// A selection over more than one row gets Copy as One Line right
        /// after Copy, and one that is a web link, and nothing else, gets
        /// Open Link after that.
        override func touchSelectionMenuItems(for context: TerminalTouchSelectionMenuContext) -> [UIMenuElement] {
            var items = routingClipboard(super.touchSelectionMenuItems(for: context))
            var extras: [UIMenuElement] = []
            if let line = OneLineText.join(context.selectedText, columns: terminalColumns?()) {
                extras.append(UIAction(
                    title: String(localized: "Copy as One Line"),
                    image: UIImage(systemName: "arrow.right.to.line"),
                    identifier: UIAction.Identifier("ighostvt.copyOneLine"),
                ) { _ in
                    UIPasteboard.general.string = line
                })
            }
            if let url = Self.link(in: context.selectedText) {
                extras.append(UIAction(
                    title: String(localized: "Open Link"),
                    image: UIImage(systemName: "safari"),
                    identifier: UIAction.Identifier("ighostvt.openLink"),
                ) { [weak self] _ in
                    self?.onOpenURL?(url)
                })
            }
            let selection = context.selectedText
            if !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                extras.append(UIAction(
                    title: String(localized: "Find Selection"),
                    image: UIImage(systemName: "magnifyingglass"),
                    identifier: UIAction.Identifier("ighostvt.findSelection"),
                ) { [weak self] _ in
                    self?.onFind?(selection)
                })
            }
            guard !extras.isEmpty else { return items }
            let copy = items.firstIndex { ($0 as? UIAction)?.identifier.rawValue == "terminal.copy" }
            items.insert(contentsOf: extras, at: copy.map { $0 + 1 } ?? 0)
            return items
        }

        /// The selection as one http(s) link, or nil. The whitespace around
        /// it goes, and a link a program broke over rows — Claude Code
        /// prints each row as a line of its own — is put back together,
        /// each row's indent dropped. The whole selection has to be the
        /// link: one inside a sentence is not what was selected, and two
        /// rows of links are two links, not one. A selection longer than any
        /// link (Select All) is turned away before it is searched, since the
        /// menu is built on the main thread.
        static func link(in text: String) -> URL? {
            guard text.utf16.count <= 4096 else { return nil }
            let rows = text
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let candidate = rows.joined()
            guard !candidate.isEmpty,
                  !candidate.contains(where: \.isWhitespace),
                  !rows.dropFirst().contains(where: { $0.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil }),
                  let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
                  let match = detector.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)),
                  match.range.length == (candidate as NSString).length,
                  let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { return nil }
            return url
        }

        private func routingClipboard(_ items: [UIMenuElement]) -> [UIMenuElement] {
            guard onPaste != nil else { return items }
            return items.map { element in
                if let menu = element as? UIMenu {
                    return menu.replacingChildren(routingClipboard(menu.children))
                }
                guard let action = element as? UIAction,
                      ["terminal.paste", "terminal.copy"].contains(action.identifier.rawValue)
                else { return element }
                let copies = action.identifier.rawValue == "terminal.copy"
                return UIAction(
                    title: action.title,
                    image: action.image,
                    identifier: action.identifier,
                ) { [weak self] _ in
                    if copies { _ = self?.copySelectedTextToPasteboard() } else { self?.paste(nil) }
                }
            }
        }
    #endif

    #if !targetEnvironment(macCatalyst)
        /// A tap on a link opens it, and is not a click or a tap for the
        /// keyboard. Asked as the tap is recognised, before the library acts.
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let tap = gestureRecognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired == 1, tap.view === self,
               surface?.hasSelection() != true, onTap?(tap.location(in: self)) == true
            {
                return false
            }
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }

        /// The library's tap path calls this after the tap's click has been
        /// sent. A tap raises the keyboard and never lowers it; the toolbar
        /// has a key for that. On Catalyst there is no software keyboard and
        /// no such member.
        override func toggleSoftwareKeyboard() {
            guard !isSoftwareKeyboardLocked, !isFirstResponder else { return }
            super.toggleSoftwareKeyboard()
        }
    #endif

    /// Retains the drop delegate: `UIDropInteraction` holds its delegate
    /// weakly, and non-nil is also the flag that the swap already happened.
    private var dropDelegate: TerminalDropDelegate?

    /// Swaps the library's drop handling for the app's
    /// (`TerminalDropDelegate`): a real path on the Mac, a staged copy on
    /// iOS, folders on both, and named-by-type files for data that has no
    /// file behind it.
    ///
    /// The library's `dropInteraction(_:performDrop:)` is `public`, not
    /// `open`, so a subclass cannot override it — replacing the whole
    /// interaction is what a host can do. The library installs its
    /// interaction from `setupPlatformInput()` during init, so by the time
    /// there is a window it is there to remove.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAccessibility()
        // With keyboard navigation on (the Mac's setting, Full Keyboard
        // Access) the focus system rings its focused item, and the terminal
        // is a whole pane: a grey or tinted frame around every terminal,
        // saying nothing the cursor does not. The view stays focusable.
        focusEffect = nil
        if !observesHardwareKeyboard {
            observeHardwareKeyboard()
        }
        guard window != nil, dropDelegate == nil else { return }
        for interaction in interactions where interaction is UIDropInteraction {
            removeInteraction(interaction)
        }
        let delegate = TerminalDropDelegate(terminal: self)
        dropDelegate = delegate
        addInteraction(UIDropInteraction(delegate: delegate))
    }
}

#if !targetEnvironment(macCatalyst)
    @available(iOS 17.0, *)
    @MainActor
    private final class CursorAccessoryDelegate: NSObject, UITextSelectionDisplayInteractionDelegate {
        static let shared = CursorAccessoryDelegate()
    }

    @available(iOS 17.0, *)
    private final class ClearTextCursorView: UIView, UITextCursorView {
        var isBlinking = false

        func resetBlinkAnimation() {}

        override func hitTest(_: CGPoint, with _: UIEvent?) -> UIView? {
            nil
        }
    }
#endif
