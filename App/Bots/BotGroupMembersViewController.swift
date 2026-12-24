import OrcaCore
import UIKit

/// New group, and Manage members of one (bots/MobileBotGroupMembers.tsx): its picture made of the picked bots,
/// its name with one suggested from them, and the desktop's bots to pick from.
final class BotGroupMembersViewController: SettingsPageViewController, UITextFieldDelegate {
  private let session: HostSession
  private let group: BotGroup?
  private let onDone: (BotGroup) -> Void
  private var selected: [String]
  private var purposes: [String: String] = [:]
  private var busy = false
  private var error: String?
  private let stack = BotFaceStackView(size: 96)
  private let empty = LucideView(.users, size: 28, strokeWidth: 1.5, color: Palette.textMuted)
  private let field = UITextField()
  private lazy var nameCell = makeNameCell()

  static func sheet(session: HostSession, group: BotGroup?, onDone: @escaping (BotGroup) -> Void) -> UIViewController {
    let navigation = UINavigationController(
      rootViewController: BotGroupMembersViewController(session: session, group: group, onDone: onDone))
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  private init(session: HostSession, group: BotGroup?, onDone: @escaping (BotGroup) -> Void) {
    self.session = session
    self.group = group
    self.onDone = onDone
    selected = group?.members.map(\.botId) ?? []
    super.init()
    field.text = group?.name
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var saved: [String] { group?.members.map(\.botId) ?? [] }
  private var remote: [BotGroup.RemoteMember] { group?.remoteMembers ?? [] }
  private var picked: [Bot] { BotGroupDraft.order(saved: saved, selected: selected).compactMap { session.bot(id: $0) } }
  private var name: String { (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = group == nil
      ? String(localized: "bots.groups.newGroup", defaultValue: "New group")
      : String(localized: "bots.groups.manageMembers", defaultValue: "Manage members")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    let action = group == nil
      ? String(localized: "bots.groups.create", defaultValue: "Create") : String(localized: "bots.groups.save", defaultValue: "Save")
    navigationItem.rightBarButtonItem = UIBarButtonItem(title: action, style: .prominent, target: self, action: #selector(save))
    let header = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 124))
    for view in [stack, empty] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      header.addSubview(view)
      NSLayoutConstraint.activate([
        view.centerXAnchor.constraint(equalTo: header.safeAreaLayoutGuide.centerXAnchor), view.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      ])
    }
    tableView.tableHeaderView = header
    tableView.keyboardDismissMode = .onDrag
    rebuild()
    Task {
      purposes = await session.api.botPurposes()
      rebuild()
    }
  }

  override func updateProperties() {
    super.updateProperties()
    _ = session.bots.bots
    _ = session.connectionState
    rebuild()
  }

  private var missing: String? {
    if !remote.isEmpty, picked.isEmpty {
      return String(localized: "bots.groups.needsLocalBot", defaultValue: "This group needs at least one bot on this computer.")
    }
    return switch BotGroupDraft.missing(picked: picked.count + remote.count, name: name, existing: group != nil) {
    case .pickTwo: String(localized: "bots.groups.pickTwo", defaultValue: "Pick 2 or more bots")
    case .pickOne: String(localized: "bots.groups.pickOne", defaultValue: "Pick a bot")
    case .nameIt: String(localized: "bots.groups.nameIt", defaultValue: "Name the group")
    case nil: nil
    }
  }

  private var unchanged: Bool {
    guard let group else { return false }
    return name == group.name && picked.map(\.id) == saved
  }

  private var suggestion: String? {
    let names = picked.map(\.name) + remote.map(\.name)
    guard name.isEmpty, names.count >= 2 else { return nil }
    let text = switch names.count {
    case 2: String(localized: "bots.groups.suggestTwo", defaultValue: "\(names[0]) & \(names[1])")
    case 3: String(localized: "bots.groups.suggestThree", defaultValue: "\(names[0]), \(names[1]) & \(names[2])")
    default:
      String(localized: "bots.groups.suggestMore", defaultValue: "\(names[0]), \(names[1]) & \(names.count - 2) more")
    }
    return String(text.prefix(BotGroupDraft.nameLimit))
  }

  private func rebuild() {
    guard isViewLoaded else { return }
    stack.show(picked, session: session)
    empty.isHidden = !picked.isEmpty
    stack.isHidden = picked.isEmpty
    var form: [Row] = [.custom(nameCell)]
    if let suggestion {
      form.append(
        .button(title: String(localized: "bots.groups.useSuggestion", defaultValue: "Use “\(suggestion)”"), enabled: !busy) { [weak self] in
          self?.field.text = suggestion
          self?.rebuild()
        })
    }
    var sections = [Section(rows: form)]
    var notes = [missing].compactMap { $0 }
    if case .bot(let id)? = group?.replyMode, !selected.contains(id), let bot = session.bot(id: id) {
      notes.append(
        String(
          localized: "bots.groups.removingDefault",
          defaultValue: "Removing \(bot.name) changes Replies to Only when mentioned."))
    }
    let bots = session.bots.bots
    sections.append(
      Section(
        footer: notes.isEmpty ? nil : notes.joined(separator: "\n\n"),
        rows: bots.map { bot in
          .check(title: bot.name, subtitle: purposes[bot.id], checked: selected.contains(bot.id), enabled: !busy) { [weak self] in
            self?.toggle(bot.id)
          }
        }))
    botSection = sections.count - 1
    if !remote.isEmpty {
      sections.append(
        Section(
          footer: String(
            localized: "bots.groups.remoteOnComputer",
            defaultValue: "Add or remove bots from other computers in Orca on \(session.name)."),
          rows: remote.map { .value(title: $0.name, subtitle: $0.computer) }))
    }
    if let error {
      sections.append(Section(rows: [.status(icon: .circleAlert, color: Palette.statusRed, title: error, detail: nil)]))
    }
    self.sections = sections
    updateButtons()
  }

  private var botSection = 1

  private func updateButtons() {
    navigationItem.rightBarButtonItem?.isEnabled = !busy && missing == nil && !unchanged && session.connectionState == .connected
    navigationItem.leftBarButtonItem?.isEnabled = !busy
    isModalInPresentation = busy
    field.isEnabled = !busy
  }

  private func toggle(_ id: String) {
    UISelectionFeedbackGenerator().selectionChanged()
    if let index = selected.firstIndex(of: id) { selected.remove(at: index) } else { selected.append(id) }
    rebuild()
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = super.tableView(tableView, cellForRowAt: indexPath)
    if indexPath.section == botSection, session.bots.bots.indices.contains(indexPath.row),
      var content = cell.contentConfiguration as? UIListContentConfiguration {
      content.image = BotAvatarView.picture(of: session.bots.bots[indexPath.row], size: 32, circular: true, session: session)
      content.imageProperties.reservedLayoutSize = CGSize(width: 32, height: 32)
      cell.contentConfiguration = content
    }
    return cell
  }

  @objc private func save() {
    guard !busy, missing == nil, !unchanged else { return }
    field.resignFirstResponder()
    busy = true
    error = nil
    rebuild()
    let ids = picked.map(\.id)
    let name = name
    Task {
      do {
        let result = if let group {
          try await session.api.updateBotGroup(group, name: name, botIds: ids)
        } else {
          try await session.api.createBotGroup(name: name, botIds: ids)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        await session.refresh()
        dismiss(animated: true) { [onDone] in onDone(result) }
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        self.error = BotFailureText.text(error)
        busy = false
        rebuild()
      }
    }
  }

  private func makeNameCell() -> UITableViewCell {
    field.font = .systemFont(ofSize: 17)
    field.textColor = Palette.textPrimary
    field.placeholder = String(localized: "bots.groups.namePlaceholder", defaultValue: "Name your group")
    field.clearButtonMode = .whileEditing
    field.returnKeyType = .done
    field.delegate = self
    field.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        if self.field.markedTextRange == nil, let text = self.field.text, text.count > BotGroupDraft.nameLimit {
          self.field.text = String(text.prefix(BotGroupDraft.nameLimit))
        }
        self.updateButtons()
      }, for: .editingChanged)
    let cell = UITableViewCell()
    cell.backgroundColor = Palette.bgRaised
    cell.selectionStyle = .none
    cell.contentView.addSubview(field)
    field.pin(to: cell.contentView, insets: UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 12))
    field.heightAnchor.constraint(equalToConstant: 48).isActive = true
    return cell
  }

  func textFieldDidEndEditing(_ textField: UITextField) { rebuild() }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    textField.resignFirstResponder()
    return true
  }
}

/// A room's own actions, wherever it is listed.
@MainActor
enum BotGroupActions {
  static func menu(
    for group: BotGroup, session: HostSession, from presenter: UIViewController,
    onSaved: @escaping (BotGroup) -> Void = { _ in }, onDeleted: @escaping () -> Void = {}
  ) -> [UIMenuElement] {
    guard session.connectionState == .connected else { return [] }
    return [
      UIAction(
        title: String(localized: "bots.groups.manageMembersMenu", defaultValue: "Manage members…"), image: Lucide.users.image(size: 18)
      ) { [weak presenter] _ in
        presenter?.present(BotGroupMembersViewController.sheet(session: session, group: group, onDone: onSaved), animated: true)
      },
      UIAction(
        title: String(localized: "bots.groups.deleteGroupMenu", defaultValue: "Delete group…"), image: Lucide.trash2.image(size: 18),
        attributes: .destructive
      ) { [weak presenter] _ in
        guard let presenter else { return }
        let alert = UIAlertController(
          title: String(localized: "bots.groups.deleteTitle", defaultValue: "Delete \(group.name)?"),
          message: String(localized: "bots.groups.deleteDescription", defaultValue: "Its bots are not deleted."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
        alert.addAction(
          UIAlertAction(title: String(localized: "bots.groups.deleteConfirm", defaultValue: "Delete group"), style: .destructive) { _ in
            Task {
              do {
                try await session.api.deleteBotGroup(id: group.id)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDeleted()
                await session.refresh()
              } catch {
                Toast.shared.show(BotFailureText.text(error), kind: .error)
              }
            }
          })
        presenter.present(alert, animated: true)
      },
    ]
  }
}
