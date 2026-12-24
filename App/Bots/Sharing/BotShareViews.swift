import OrcaCore
import UIKit

/// The bot at the top of Share and of a shared link's review (MobileBotShareHero.tsx).
final class BotShareHeroView: UIView {
  private let name = TextLabel(size: 18, weight: .semibold, alignment: .center, lines: 2)
  private let purpose = TextLabel(size: 16, color: Palette.textSecondary, alignment: .center)
  private let byline = TextLabel(size: 13, color: Palette.textMuted, alignment: .center, lines: 2)

  init(avatar: BotAvatarView, purposeLines: Int) {
    super.init(frame: .zero)
    purpose.numberOfLines = purposeLines
    let stack = UIStackView(arrangedSubviews: [avatar, name, purpose, byline])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = Spacing.xs
    stack.setCustomSpacing(Spacing.md, after: avatar)
    addSubview(stack)
    stack.pin(to: self, insets: UIEdgeInsets(top: Spacing.sm, left: Spacing.lg, bottom: Spacing.sm, right: Spacing.lg))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(name: String, purpose: String?, byline: String? = nil) {
    self.name.text = name
    self.purpose.text = purpose
    self.purpose.isHidden = purpose?.isEmpty != false
    self.byline.text = byline
    self.byline.isHidden = byline == nil
  }
}

/// A page's last lines: why its next step waits, and the one button for it.
final class BotShareFootView: UIView {
  private let hint = TextLabel(size: 13, color: Palette.textMuted, alignment: .center, lines: 0)
  private let button = UIButton(configuration: .prominentGlass())
  private var action: () -> Void = {}

  init() {
    super.init(frame: .zero)
    button.addAction(UIAction { [weak self] _ in self?.action() }, for: .primaryActionTriggered)
    let stack = UIStackView(arrangedSubviews: [hint, button])
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    addSubview(stack)
    stack.pin(to: self, insets: UIEdgeInsets(top: Spacing.lg, left: 0, bottom: Spacing.md, right: 0))
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(
    hint text: String?, isError: Bool = false, button title: String?, icon: Lucide? = nil, enabled: Bool = true, busy: Bool = false,
    action: @escaping () -> Void = {}
  ) {
    hint.text = text
    hint.textColor = isError ? Palette.statusRed : Palette.textMuted
    hint.isHidden = text == nil
    self.action = action
    button.isHidden = title == nil
    button.configuration?.title = title
    button.configuration?.image = busy ? nil : icon?.image(size: 17, strokeWidth: 2)
    button.configuration?.imagePadding = 8
    button.configuration?.showsActivityIndicator = busy
    button.isEnabled = enabled && !busy
  }
}

/// One numbered line of a shared text; a flagged one is outlined in its colour.
final class BotShareLineCell: UITableViewCell {
  private let number = UILabel()
  private let body = TextLabel(size: 12, lineHeight: 18, lines: 0)
  private let outline = UIView()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    let mono = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    number.font = mono
    number.textColor = Palette.textMuted
    number.textAlignment = .right
    body.font = mono
    outline.layer.cornerRadius = Radius.mark
    outline.layer.borderWidth = 1
    for view in [outline, number, body] as [UIView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    NSLayoutConstraint.activate([
      number.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Spacing.sm),
      number.widthAnchor.constraint(equalToConstant: 30),
      number.firstBaselineAnchor.constraint(equalTo: body.firstBaselineAnchor),
      body.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: Spacing.sm),
      body.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Spacing.md),
      body.topAnchor.constraint(equalTo: contentView.topAnchor),
      body.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      body.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),
      outline.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: -3),
      outline.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: 3),
      outline.topAnchor.constraint(equalTo: body.topAnchor),
      outline.bottomAnchor.constraint(equalTo: body.bottomAnchor),
    ])
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: BotShareLineCell, _) in cell.drawOutline() }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var flag: BotShareFlag.Kind?

  func show(_ line: String, number: Int, flag: BotShareFlag.Kind?) {
    self.number.text = String(number)
    body.text = line.isEmpty ? " " : line
    self.flag = flag
    drawOutline()
    accessibilityLabel = flag.map { "\(BotShareText.flag($0)). \(line)" }
  }

  private func drawOutline() {
    outline.isHidden = flag == nil
    if let flag { outline.layer.borderColor = BotShareText.color(flag).resolvedColor(with: traitCollection).cgColor }
  }
}

/// A flag's line under a text: red for a secret, amber otherwise.
final class BotShareFlagLines: UIView {
  init(_ kinds: [BotShareFlag.Kind]) {
    super.init(frame: .zero)
    let rows = kinds.map { kind -> UIView in
      let icon = UIImageView(image: BotShareText.icon(kind).image(size: 12, strokeWidth: 2).withRenderingMode(.alwaysTemplate))
      icon.tintColor = BotShareText.color(kind)
      icon.setContentHuggingPriority(.required, for: .horizontal)
      let row = UIStackView(arrangedSubviews: [icon, TextLabel(BotShareText.flag(kind), size: 13, color: BotShareText.color(kind))])
      row.alignment = .center
      row.spacing = Spacing.xs
      return row
    }
    let stack = UIStackView(arrangedSubviews: rows)
    stack.axis = .vertical
    stack.spacing = 2
    addSubview(stack)
    stack.pin(to: self, insets: UIEdgeInsets(top: Spacing.xs, left: Spacing.xs, bottom: 0, right: Spacing.xs))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A part's files exactly as they go out, numbered, their flagged lines marked (MobileBotShareFiles.tsx).
final class BotShareFilesViewController: UITableViewController {
  private let page: BotSharePartPage
  private let read: () async throws -> [BotShareFile]
  private var files: [(file: BotShareFile, lines: [String], flags: [Int: BotShareFlag.Kind])] = []

  init(page: BotSharePartPage, read: @escaping () async throws -> [BotShareFile]) {
    self.page = page
    self.read = read
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = page.title
    navigationItem.subtitle = page.detail
    navigationItem.largeTitleDisplayMode = .never
    navigationItem.backButtonDisplayMode = .minimal
    SettingsList.style(tableView)
    tableView.separatorStyle = .none
    tableView.register(BotShareLineCell.self, forCellReuseIdentifier: "line")
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "binary")
    load()
  }

  private func load() {
    var loading = UIContentUnavailableConfiguration.loading()
    loading.text = nil
    contentUnavailableConfiguration = loading
    Task {
      do {
        files = try await read().map { file in
          (file, file.lines, Dictionary(file.flags.map { ($0.line, $0.kind) }) { a, b in a == .secret ? a : b })
        }
        contentUnavailableConfiguration = nil
        tableView.reloadData()
      } catch {
        var failed = UIContentUnavailableConfiguration.empty()
        failed.secondaryText = BotShareText.error(error)
        failed.button = .plain()
        failed.button.title = BotShareText.retry
        failed.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
        contentUnavailableConfiguration = failed
      }
    }
  }

  override func numberOfSections(in tableView: UITableView) -> Int { files.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    files[section].file.text == nil ? 1 : files[section].lines.count
  }

  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    page.showsNames ? SettingsList.header(files[section].file.path, first: section == 0) : nil
  }

  override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
    page.showsNames ? UITableView.automaticDimension : SettingsList.gap(before: section)
  }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    let kinds = files[section].file.flags.map(\.kind)
    return kinds.isEmpty ? nil : BotShareFlagLines(BotShareFlag.Kind.allCases.filter(kinds.contains))
  }

  override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
    files[section].file.flags.isEmpty ? .leastNonzeroMagnitude : UITableView.automaticDimension
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let entry = files[indexPath.section]
    guard entry.file.text != nil else {
      let cell = tableView.dequeueReusableCell(withIdentifier: "binary", for: indexPath)
      var content = UIListContentConfiguration.cell()
      content.text = String(localized: "bots.share.binaryFile", defaultValue: "Not text, so it isn’t shown.")
      content.textProperties.color = Palette.textMuted
      content.textProperties.font = .systemFont(ofSize: 13)
      cell.contentConfiguration = content
      cell.backgroundColor = Palette.bgRaised
      cell.selectionStyle = .none
      return cell
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "line", for: indexPath) as! BotShareLineCell
    cell.show(entry.lines[indexPath.row], number: indexPath.row + 1, flag: entry.flags[indexPath.row + 1])
    return cell
  }
}

extension SettingsActionPageController {
  /// One flag of the safety check: what it is and where, opening its text when a page shows it.
  func flagRow(_ spot: BotShareFlagSpot, open: (() -> Void)?) -> Styled {
    (
      .value(
        icon: BotShareText.icon(spot.flag.kind), title: BotShareText.flag(spot.flag.kind), subtitle: BotShareText.place(spot),
        navigates: open != nil, action: open),
      Decor(image: BotShareText.icon(spot.flag.kind).tinted(BotShareText.color(spot.flag.kind)))
    )
  }

  /// One item of a part: its tick, which the row toggles, and an eye to read its text.
  func tickRow(
    _ title: String, subtitle: String? = nil, subtitleColor: UIColor? = nil, code: Bool = false, on: Bool, enabled: Bool = true,
    toggle: ((Bool) -> Void)? = nil, preview: (() -> Void)? = nil
  ) -> Styled {
    var eye: UIButton?
    if let preview {
      var look = UIButton.Configuration.plain()
      look.image = Lucide.eye.image(size: 18)
      look.baseForegroundColor = Palette.textMuted
      look.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 0)
      let button = UIButton(configuration: look, primaryAction: UIAction { _ in preview() })
      button.accessibilityLabel = String(localized: "bots.share.previewFile", defaultValue: "Preview \(title)")
      button.sizeToFit()
      eye = button
    }
    let live = enabled && toggle != nil
    return (
      .value(title: title, subtitle: subtitle, enabled: live, action: toggle.map { toggle in { toggle(!on) } }),
      Decor(
        image: (on ? Lucide.squareCheck : .square).tinted(on ? Palette.textPrimary : Palette.textMuted), lineColor: subtitleColor,
        code: code,
        fill: { cell in
          cell.accessibilityTraits = live ? .button : .staticText
          if on { cell.accessibilityTraits.insert(.selected) }
        }, accessory: eye)
    )
  }
}

extension Lucide {
  func tinted(_ color: UIColor) -> UIImage { image(size: 18).withTintColor(color, renderingMode: .alwaysOriginal) }
}
