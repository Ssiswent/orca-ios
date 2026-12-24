import OrcaCore
import UIKit

/// Connects Linear or Jira on the host from a few fields (MobileTasksJiraConnectDrawer.tsx,
/// mobile-tasks-create-drawers.tsx): what the host said stays under them, and nothing typed is kept.
final class TaskConnectViewController: UITableViewController, UITextFieldDelegate {
  private let provider: TaskProvider
  private let connect: ([String]) async throws -> Void
  private let onConnected: () -> Void
  private let fields: [UITextField]
  private var connecting = false
  private var failure: String?

  /// `connect` gets the fields in order: a Linear key, or a Jira site, email and token.
  init(provider: TaskProvider, connect: @escaping ([String]) async throws -> Void, onConnected: @escaping () -> Void) {
    self.provider = provider
    self.connect = connect
    self.onConnected = onConnected
    let count = provider == .jira ? 3 : 1
    fields = (0..<count).map { _ in UITextField() }
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(
    provider: TaskProvider, connect: @escaping ([String]) async throws -> Void, onConnected: @escaping () -> Void
  ) -> UIViewController {
    let navigation = UINavigationController(
      rootViewController: TaskConnectViewController(provider: provider, connect: connect, onConnected: onConnected))
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title =
      provider == .jira
      ? String(localized: "tasks.jiraConnect.title", defaultValue: "Connect Jira")
      : String(localized: "tasks.tasksCreateDrawers.connectLinear", defaultValue: "Connect Linear")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "tasks.tasksCreateDrawers.connect", defaultValue: "Connect"), style: .prominent, target: nil, action: nil)
    navigationItem.rightBarButtonItem?.primaryAction = UIAction(
      title: String(localized: "tasks.tasksCreateDrawers.connect", defaultValue: "Connect")
    ) { [weak self] _ in self?.submit() }
    tableView.backgroundColor = Palette.bgBase
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    for field in fields {
      field.font = .systemFont(ofSize: 17)
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.returnKeyType = field === fields.last ? .done : .next
      field.delegate = self
      field.addAction(UIAction { [weak self] _ in self?.edited() }, for: .editingChanged)
    }
    if provider == .jira {
      fields[0].placeholder = String(localized: "tasks.jiraConnect.siteUrl", defaultValue: "your-team.atlassian.net")
      fields[0].keyboardType = .URL
      fields[1].placeholder = String(localized: "tasks.jiraConnect.email", defaultValue: "Atlassian email")
      fields[1].keyboardType = .emailAddress
      fields[1].textContentType = .emailAddress
      fields[2].placeholder = String(localized: "tasks.jiraConnect.apiToken", defaultValue: "API token")
    } else {
      fields[0].placeholder = String(localized: "tasks.tasksCreateDrawers.personalApiKey", defaultValue: "Personal API key")
    }
    fields.last?.isSecureTextEntry = true
    updateButtons()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    fields[0].becomeFirstResponder()
  }

  private var values: [String] { fields.map { ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) } }

  private func edited() {
    if failure != nil {
      failure = nil
      tableView.reloadSections([0], with: .none)
    }
    updateButtons()
  }

  private func updateButtons() {
    navigationItem.leftBarButtonItem?.isEnabled = !connecting
    navigationItem.rightBarButtonItem?.isEnabled = !connecting && !values.contains("")
    fields.forEach { $0.isEnabled = !connecting }
    navigationController?.isModalInPresentation = connecting
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if let index = fields.firstIndex(of: textField), index + 1 < fields.count {
      fields[index + 1].becomeFirstResponder()
    } else {
      submit()
    }
    return false
  }

  private func submit() {
    guard !connecting, !values.contains("") else { return }
    connecting = true
    updateButtons()
    let values = values
    Task {
      do {
        try await connect(values)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss(animated: true)
        onConnected()
      } catch {
        connecting = false
        updateButtons()
        if (error as? RPCError)?.isUnsupportedMethod == true, provider == .jira {
          failure = String(
            localized: "tasks.jiraConnect.serverNeedsUpdate",
            defaultValue: "This server needs an Orca update first. Connect Jira in Orca desktop instead.")
        } else {
          failure = TaskActions.message(
            error,
            fallback: provider == .jira
              ? String(localized: "tasks.jiraConnect.failed", defaultValue: "Connection failed")
              : String(localized: "tasks.listErrors.connectLinearFailed", defaultValue: "Failed to connect Linear"))
        }
        tableView.reloadSections([0], with: .none)
      }
    }
  }

  override func numberOfSections(in tableView: UITableView) -> Int { 2 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    section == 0 ? fields.count : 1
  }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    guard section == 0 else { return nil }
    let hint =
      provider == .jira
      ? String(
        localized: "tasks.jiraConnect.storageHint",
        defaultValue: "Your token is stored on this host, encrypted where its OS supports it.")
      : String(
        localized: "tasks.tasksCreateDrawers.keySecurityHint",
        defaultValue: "Your key is encrypted via the host OS keychain and stored locally.")
    var content = UIListContentConfiguration.footer()
    content.text = failure ?? hint
    content.textProperties.color = failure == nil ? Palette.textSecondary : Palette.statusRed
    let view = UITableViewHeaderFooterView()
    view.contentConfiguration = content
    return view
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    cell.backgroundColor = Palette.bgPanel
    if indexPath.section == 1 {
      var content = UIListContentConfiguration.cell()
      content.text =
        provider == .jira
        ? String(localized: "tasks.jiraConnect.createToken", defaultValue: "Create an API token")
        : String(localized: "tasks.tasksCreateDrawers.linearSettingsLink", defaultValue: "Open Linear settings")
      content.textProperties.color = Palette.accentBlue
      cell.contentConfiguration = content
      return cell
    }
    let field = fields[indexPath.row]
    cell.selectionStyle = .none
    cell.contentConfiguration = nil
    field.translatesAutoresizingMaskIntoConstraints = false
    cell.contentView.addSubview(field)
    NSLayoutConstraint.activate([
      field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
      field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
      field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
      field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
    ])
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard indexPath.section == 1,
      let url = URL(
        string: provider == .jira
          ? "https://id.atlassian.com/manage-profile/security/api-tokens" : "https://linear.app/settings/account/security")
    else { return }
    UIApplication.shared.open(url)
  }
}
