import OrcaCore
import UIKit

/// Repos: which of the project's repositories the new workspace checks out, and where each branch starts
/// (WorkspaceRepoPicker.tsx). Read when first opened; edits apply as they're made.
final class ProjectMembersViewController: UITableViewController, UITextFieldDelegate {
  private let session: HostSession
  private let repo: Repo
  private let anchorHasBase: Bool
  private var choices: ProjectMemberChoices?
  private var failed = false
  private let onChange: (ProjectMemberChoices) -> Void

  init(
    session: HostSession, repo: Repo, choices: ProjectMemberChoices?, anchorHasBase: Bool,
    onChange: @escaping (ProjectMemberChoices) -> Void
  ) {
    self.session = session
    self.repo = repo
    self.choices = choices
    self.anchorHasBase = anchorHasBase
    self.onChange = onChange
    super.init(style: .insetGrouped)
    title = String(localized: "workspaceRepos.title", defaultValue: "Repos")
    navigationItem.subtitle = repo.displayName
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "member")
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "base")
    tableView.keyboardDismissMode = .interactive
    if choices == nil { load() }
  }

  private func load() {
    failed = false
    contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
    Task { [weak self, session, repo] in
      let members = try? await session.api.projectMembers(of: repo)
      guard let self else { return }
      if let members {
        let choices = ProjectMemberChoices(members)
        self.choices = choices
        onChange(choices)
      } else {
        failed = true
      }
      show()
    }
  }

  private func show() {
    var content: UIContentUnavailableConfiguration?
    if failed {
      content = .empty()
      content?.text = String(
        localized: "workspaceRepos.load", defaultValue: "Could not load repos. Creating uses project defaults.")
      content?.button = .bordered()
      content?.button.title = String(localized: "workspaceRepos.retry", defaultValue: "Retry")
      content?.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
    } else if choices?.members.isEmpty == true {
      content = .empty()
      content?.text = String(localized: "workspaceRepos.defaults", defaultValue: "Project defaults")
    }
    contentUnavailableConfiguration = content
    tableView.reloadData()
  }

  private func edit(_ body: (inout ProjectMemberChoices) -> Void) {
    guard var next = choices else { return }
    body(&next)
    choices = next
    onChange(next)
  }

  private func takesBase(_ member: ProjectMember) -> Bool {
    choices?.includes(member) == true && !(member.isAnchor && anchorHasBase)
  }

  override func numberOfSections(in tableView: UITableView) -> Int { choices?.members.count ?? 0 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    choices.map { takesBase($0.members[section]) ? 2 : 1 } ?? 0
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard let choices else { return UITableViewCell() }
    let member = choices.members[indexPath.section]
    let cell = tableView.dequeueReusableCell(withIdentifier: indexPath.row == 0 ? "member" : "base", for: indexPath)
    cell.selectionStyle = .none
    var content = UIListContentConfiguration.valueCell()
    if indexPath.row == 0 {
      content.text = member.name
      content.image = Lucide.gitFork.image(size: 18)
      content.imageProperties.tintColor = Palette.textSecondary
      cell.contentConfiguration = content
      guard !member.isAnchor else {
        cell.accessoryView = nil
        return cell
      }
      let toggle = UISwitch()
      toggle.isOn = choices.includes(member)
      toggle.isEnabled = choices.canLeave(member)
      toggle.accessibilityLabel = member.name
      toggle.addAction(
        UIAction { [weak self, weak toggle] _ in
          guard let self, let toggle else { return }
          Haptics.select()
          view.endEditing(true)
          edit { $0.include(member, toggle.isOn) }
          tableView.reloadData()
        }, for: .valueChanged)
      cell.accessoryView = toggle
      return cell
    }
    content.text = String(localized: "workspaceRepos.baseLabel", defaultValue: "Base")
    content.textProperties.color = Palette.textSecondary
    cell.contentConfiguration = content
    let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 34))
    field.text = choices.base(of: member)
    field.placeholder = member.defaultBase ?? String(localized: "workspaceRepos.default", defaultValue: "Default branch")
    field.textAlignment = .right
    field.font = .preferredFont(forTextStyle: .body)
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.spellCheckingType = .no
    field.returnKeyType = .done
    field.delegate = self
    field.accessibilityLabel = String(
      format: String(localized: "workspaceRepos.base", defaultValue: "Base branch for %1$@"), member.name)
    field.addAction(
      UIAction { [weak self, weak field] _ in
        let text = String((field?.text ?? "").prefix(256))
        if field?.markedTextRange == nil, field?.text != text { field?.text = text }
        self?.edit { $0.setBase(text, of: member) }
      }, for: .editingChanged)
    cell.accessoryView = field
    return cell
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    textField.resignFirstResponder()
    return true
  }
}
