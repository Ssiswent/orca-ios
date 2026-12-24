import OrcaCore
import UIKit

/// What was dictated or sent to a chat, to type into this terminal again (MobileTerminalHistorySheet.tsx).
/// An entry goes in like a paste, never with Enter.
final class TerminalHistoryViewController: UITableViewController {
  /// The picked text, once the sheet is gone, and whether its line breaks were accepted here.
  private let onSend: (_ text: String, _ confirmed: Bool) -> Void
  /// Whether the program keeps a paste together; one that does not runs each line.
  private let isBracketed: () -> Bool
  private let canSend: () -> Bool
  private var entries = TerminalInputHistory.shared.entries
  private var observer: NSObjectProtocol?

  static func sheet(
    isBracketed: @escaping () -> Bool, canSend: @escaping () -> Bool, onSend: @escaping (String, Bool) -> Void
  ) -> UIViewController {
    let navigation = UINavigationController(
      rootViewController: TerminalHistoryViewController(isBracketed: isBracketed, canSend: canSend, onSend: onSend))
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  private init(isBracketed: @escaping () -> Bool, canSend: @escaping () -> Bool, onSend: @escaping (String, Bool) -> Void) {
    self.isBracketed = isBracketed
    self.canSend = canSend
    self.onSend = onSend
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "session.terminalHistory.title", defaultValue: "History")
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    observer = NotificationCenter.default.addObserver(
      forName: TerminalInputHistory.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.entries != TerminalInputHistory.shared.entries else { return }
        self.entries = TerminalInputHistory.shared.entries
        self.tableView.reloadData()
        self.showEmpty()
      }
    }
    showEmpty()
  }

  private func showEmpty() {
    guard entries.isEmpty else {
      contentUnavailableConfiguration = nil
      return
    }
    var empty = UIContentUnavailableConfiguration.empty()
    empty.image = Lucide.fileClock.image(size: 32)
    empty.text = String(localized: "session.terminalHistory.emptyTitle", defaultValue: "No history yet")
    empty.secondaryText = String(
      localized: "session.terminalHistory.emptyMessage", defaultValue: "Dictation and sent chat messages will appear here.")
    contentUnavailableConfiguration = empty
  }

  override func numberOfSections(in tableView: UITableView) -> Int { entries.isEmpty ? 0 : 2 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? entries.count : 1 }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    section == 0
      ? String(localized: "session.terminalHistory.subtitle", defaultValue: "Tap an entry to send it directly to the terminal.")
      : nil
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    guard indexPath.section == 0 else {
      var content = UIListContentConfiguration.cell()
      content.text = String(localized: "session.terminalHistory.clear", defaultValue: "Clear history")
      content.textProperties.color = Palette.statusRed
      cell.contentConfiguration = content
      return cell
    }
    let entry = entries[indexPath.row]
    var content = UIListContentConfiguration.subtitleCell()
    content.text = Self.preview(entry.text)
    content.textProperties.numberOfLines = 2
    let source = entry.source == .dictation
      ? String(localized: "session.terminalHistory.dictation", defaultValue: "Dictation")
      : String(localized: "session.terminalHistory.chat", defaultValue: "Chat")
    content.secondaryText = [source, RelativeTime.short(entry.at.timeIntervalSince1970 * 1000)].compactMap { $0 }.joined(separator: " · ")
    content.secondaryTextProperties.color = Palette.textSecondary
    cell.contentConfiguration = content
    return cell
  }

  /// Every kind of line break shown as one.
  fileprivate static func preview(_ text: String) -> String {
    text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard indexPath.section == 0 else {
      TerminalInputHistory.shared.clear()
      return
    }
    guard canSend() else { return }
    let entry = entries[indexPath.row]
    if entry.hasLineBreaks, !isBracketed() {
      navigationController?.pushViewController(
        TerminalMultilineConfirmViewController(entry: entry) { [weak self] in self?.send(entry.text, confirmed: true) }, animated: true)
    } else {
      send(entry.text, confirmed: false)
    }
  }

  private func send(_ text: String, confirmed: Bool) {
    // The terminal takes the text once the sheet is gone, so the keyboard is back first.
    let onSend = onSend
    dismiss(animated: true) { onSend(text, confirmed) }
  }

  override func tableView(
    _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
  ) -> UISwipeActionsConfiguration? {
    guard indexPath.section == 0 else { return nil }
    let entry = entries[indexPath.row]
    let delete = UIContextualAction(
      style: .destructive, title: String(localized: "session.terminalHistory.delete", defaultValue: "Delete")
    ) { [weak self] _, _, done in
      guard let self, let row = self.entries.firstIndex(where: { $0.id == entry.id }) else { return done(false) }
      self.entries.remove(at: row)
      if self.entries.isEmpty {
        tableView.reloadData()
      } else {
        tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .automatic)
      }
      TerminalInputHistory.shared.remove(entry.id)
      self.showEmpty()
      done(true)
    }
    delete.image = Lucide.trash2.image(size: 18)
    return UISwipeActionsConfiguration(actions: [delete])
  }
}

/// Shown before an entry with line breaks goes to a program that would run each line.
private final class TerminalMultilineConfirmViewController: UIViewController {
  private let entry: TerminalInputHistory.Entry
  private let onConfirm: () -> Void

  init(entry: TerminalInputHistory.Entry, onConfirm: @escaping () -> Void) {
    self.entry = entry
    self.onConfirm = onConfirm
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "session.terminalHistory.multilineConfirmTitle", defaultValue: "Send multiline entry?")
    view.backgroundColor = .systemGroupedBackground
    let message = TextLabel(
      String(
        localized: "session.terminalHistory.multilineConfirmMessage",
        defaultValue: "This terminal may treat each line break as Enter and run lines as separate commands."),
      size: 15, color: Palette.textSecondary, lines: 0)
    let preview = UITextView()
    preview.text = TerminalHistoryViewController.preview(entry.text)
    preview.isEditable = false
    preview.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    preview.textColor = Palette.textPrimary
    preview.backgroundColor = .secondarySystemGroupedBackground
    preview.layer.cornerRadius = Radius.surface
    preview.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
    preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    let height = preview.sizeThatFits(CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)).height
    let fitted = preview.heightAnchor.constraint(equalToConstant: min(240, max(60, height)))
    fitted.priority = .defaultHigh
    let note = TextLabel(
      String(
        localized: "session.terminalHistory.multilineTrailingBreak", defaultValue: "Ends with a line break, which may press Enter."),
      size: 13, color: Palette.statusAmber, lines: 0)
    note.isHidden = !entry.endsWithLineBreak
    let send = UIButton(
      configuration: .orcaProminent(),
      primaryAction: UIAction(title: String(localized: "session.terminalHistory.multilineConfirmAction", defaultValue: "Send anyway")) {
        [weak self] _ in self?.onConfirm()
      })
    send.configuration?.buttonSize = .large
    let cancel = UIButton(
      configuration: .plain(),
      primaryAction: UIAction(title: String(localized: "common.cancel", defaultValue: "Cancel")) { [weak self] _ in
        self?.navigationController?.popViewController(animated: true)
      })
    let column = UIStackView(arrangedSubviews: [message, preview, note, send, cancel])
    column.axis = .vertical
    column.spacing = Spacing.md
    column.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(column)
    let guide = view.layoutMarginsGuide
    NSLayoutConstraint.activate([
      column.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Spacing.md),
      column.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Spacing.md),
      fitted,
    ])
  }
}
