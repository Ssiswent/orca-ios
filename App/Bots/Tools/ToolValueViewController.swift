import UIKit

/// One value of a tool or server on a page of its own: a name, an address, an argument, or a header or variable with
/// its masked value (tools/MobileBotToolValuePage.tsx).
final class ToolValueViewController: SettingsPageViewController {
  struct Field {
    var label: String
    var placeholder: String?
    /// Masked until shown; a saved one never reaches the phone.
    var secret = false
    var url = false
    var required = false
    var limit: Int?
  }

  struct Problem {
    var text: String
    var fix: (label: String, values: [String])?
  }

  private let initial: [String]
  private let fields: ([String]) -> [Field]
  private let problem: ([String]) -> Problem?
  private let remove: (label: String, run: () -> Void)?
  private let onDone: ([String]) -> Void
  private var cells: [BotFieldCell] = []
  private var shown = false
  private var shownState: [AnyHashable] = []
  /// Saves from this page, which then closes its sheet; false stays, having said why.
  var onSave: (([String]) async -> Bool)?
  private var saving = false

  init(
    title: String, initial: [String], fields: @escaping ([String]) -> [Field], problem: @escaping ([String]) -> Problem? = { _ in nil },
    remove: (label: String, run: () -> Void)? = nil, onDone: @escaping ([String]) -> Void
  ) {
    self.initial = initial
    self.fields = fields
    self.problem = problem
    self.remove = remove
    self.onDone = onDone
    super.init()
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var values: [String] { cells.map(\.text) }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.done() })
    cells = fields(initial).enumerated().map { index, field in
      let cell = BotFieldCell(placeholder: field.placeholder ?? field.label, label: field.label, code: true, secure: field.secret)
      cell.text = initial[index]
      if field.url { cell.field.keyboardType = .URL }
      cell.onChange = { [weak self, weak cell] text in
        if let limit = field.limit, text.count > limit { cell?.text = String(text.prefix(limit)) }
        self?.update()
      }
      cell.onReturn = { [weak self] in self?.done() }
      return cell
    }
    update()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    cells.first?.field.becomeFirstResponder()
  }

  private var ready: Bool {
    let values = values
    return problem(values) == nil
      && zip(fields(values), values).allSatisfy { field, value in
        // A secret may be only spaces; a name may not.
        !field.required || !(field.secret ? value : value.trimmingCharacters(in: .whitespacesAndNewlines)).isEmpty
      }
  }

  private func update() {
    let values = values
    navigationItem.rightBarButtonItem?.isEnabled = ready && !saving
    navigationItem.leftBarButtonItem?.isEnabled = !saving
    for (cell, field) in zip(cells, fields(values)) {
      cell.field.placeholder = field.placeholder ?? field.label
      guard field.secret else { continue }
      cell.field.isSecureTextEntry = !shown
      cell.setButton(
        cell.text.isEmpty
          ? nil
          : shown
            ? String(localized: "bots.tools.hide", defaultValue: "Hide") : String(localized: "bots.tools.show", defaultValue: "Show")
      ) { [weak self] in
        self?.shown.toggle()
        self?.update()
      }
    }
    let wrong = problem(values)
    let state: [AnyHashable] = [wrong?.text, wrong?.fix?.label]
    // Rows change only with the problem, so typing keeps its keyboard.
    guard sections.isEmpty || state != shownState else { return }
    shownState = state
    let focused = cells.first { $0.field.isFirstResponder }
    var next: [Section] = cells.count == 1
      ? [Section(rows: [.custom(cells[0])])]
      : zip(cells, fields(values)).map { Section(header: $1.label, rows: [.custom($0)]) }
    if let wrong {
      next.append(
        Section(
          rows: [.status(icon: .triangleAlert, color: Palette.statusRed, title: wrong.text, detail: nil)]
            + (wrong.fix.map { fix in
              [
                Row.button(title: fix.label) { [weak self] in
                  guard let self else { return }
                  zip(self.cells, fix.values).forEach { $0.text = $1 }
                  self.update()
                }
              ]
            } ?? [])))
    }
    if let remove {
      next.append(
        Section(rows: [
          .button(title: remove.label, destructive: true) { [weak self] in
            remove.run()
            self?.navigationController?.popViewController(animated: true)
          }
        ]))
    }
    sections = next
    focused?.field.becomeFirstResponder()
  }

  private func done() {
    guard ready, !saving else { return }
    if let onSave {
      saving = true
      update()
      let values = values
      Task {
        if await onSave(values) { return dismiss(animated: true) }
        saving = false
        update()
      }
      return
    }
    onDone(values)
    navigationController?.popViewController(animated: true)
  }
}
