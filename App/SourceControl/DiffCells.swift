import OrcaCore
import UIKit

/// One diff line: its line number, a +/- sign and the text, wrapped, on the added/removed tint.
final class DiffLineCell: UITableViewCell {
  static let reuseIdentifier = "diffLine"

  private let numberLabel = UILabel()
  private let signLabel = UILabel()
  private let textLine = UILabel()
  private let gutter = UIView()
  private let noteButton = UIButton(configuration: .plain())
  private let selectionTint = UIView()
  private var numberWidthConstraint: NSLayoutConstraint!
  private var textTrailing: NSLayoutConstraint!
  private var onNote: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    let font = Typography.mono(12)
    numberLabel.font = font
    numberLabel.textColor = Palette.diffLineNumber
    numberLabel.textAlignment = .right
    signLabel.font = font
    signLabel.textAlignment = .center
    textLine.font = font
    textLine.numberOfLines = 0
    textLine.lineBreakMode = .byCharWrapping
    selectionTint.backgroundColor = Palette.accentBlue.withAlphaComponent(0.18)
    selectionTint.isUserInteractionEnabled = false
    noteButton.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Spacing.sm, bottom: 0, trailing: Spacing.sm)
    noteButton.addAction(UIAction { [weak self] _ in self?.onNote?() }, for: .touchUpInside)
    for view in [gutter, numberLabel, signLabel, textLine, selectionTint, noteButton] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    let digit = ("0" as NSString).size(withAttributes: [.font: font]).width
    numberWidthConstraint = numberLabel.widthAnchor.constraint(equalToConstant: digit * 3)
    textTrailing = textLine.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Spacing.sm)
    selectionTint.pin(to: contentView)
    NSLayoutConstraint.activate([
      noteButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      noteButton.topAnchor.constraint(equalTo: contentView.topAnchor),
      noteButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      noteButton.widthAnchor.constraint(equalToConstant: 40),
      gutter.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      gutter.topAnchor.constraint(equalTo: contentView.topAnchor),
      gutter.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      gutter.trailingAnchor.constraint(equalTo: numberLabel.trailingAnchor, constant: Spacing.xs),
      numberLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Spacing.sm),
      numberLabel.firstBaselineAnchor.constraint(equalTo: textLine.firstBaselineAnchor),
      numberWidthConstraint,
      signLabel.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
      signLabel.widthAnchor.constraint(equalToConstant: digit * 2),
      signLabel.firstBaselineAnchor.constraint(equalTo: textLine.firstBaselineAnchor),
      textLine.leadingAnchor.constraint(equalTo: signLabel.trailingAnchor),
      textTrailing,
      textLine.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
      textLine.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  enum Note { case current, stale }

  /// A line of a diff in the chat. Without known numbers the gutter closes.
  func configure(_ kind: ChatEdit.Line.Kind, number: Int?, text: NSAttributedString, numberWidth: Int) {
    configure(
      LineDiff.Line(
        kind: kind == .added ? .added : kind == .removed ? .removed : .context, oldNumber: number, newNumber: number, text: text.string),
      numberWidth: numberWidth, note: nil, selected: false, onNote: {})
    accessibilityTraits = .staticText
    if kind == .gap {
      textLine.text = "⋯"
      textLine.textColor = Palette.textMuted
      accessibilityLabel = String(localized: "chat.diffCard.diffGap", defaultValue: "Lines not shown")
    } else if text.length > 0 {
      textLine.attributedText = text
    }
  }

  /// `code`: the line in its syntax colours, once they are worked out.
  func configure(
    _ line: LineDiff.Line, code: NSAttributedString? = nil, numberWidth: Int, note: Note?, selected: Bool, onNote: @escaping () -> Void
  ) {
    self.onNote = onNote
    noteButton.isHidden = note == nil
    noteButton.configuration?.image = Lucide.messageSquare.image(size: 15, strokeWidth: 2.2)
    noteButton.configuration?.baseForegroundColor = note == .stale ? Palette.statusAmber : Palette.accentBlue
    textTrailing.constant = note == nil ? -Spacing.sm : -40
    selectionTint.isHidden = !selected
    let number = "\((line.kind == .removed ? line.oldNumber : line.newNumber) ?? 0)"
    isAccessibilityElement = true
    accessibilityTraits = selected ? [.button, .selected] : line.newNumber == nil ? .staticText : .button
    let name =
      switch line.kind {
      case .added: String(localized: "components.diffReviewLine.addedLineNumber", defaultValue: "Added line %1$@")
      case .removed: String(localized: "components.diffReviewLine.deletedLineNumber", defaultValue: "Deleted line %1$@")
      case .context: String(localized: "components.diffReviewLine.contextLineNumber", defaultValue: "Context line %1$@")
      }
    accessibilityLabel = String(format: name, number) + ", " + line.text
    accessibilityCustomActions =
      note == nil
      ? nil
      : [
        UIAccessibilityCustomAction(
          name: String(
            format: String(localized: "components.diffReviewLine.editNoteOnLine", defaultValue: "Edit note on line %1$@"), number)
        ) { _ in
          onNote()
          return true
        }
      ]

    let digit = ("0" as NSString).size(withAttributes: [.font: Typography.mono(12)]).width
    numberWidthConstraint.constant = ceil(digit * CGFloat(numberWidth))
    numberLabel.text = (line.kind == .removed ? line.oldNumber : line.newNumber).map(String.init)
    let ending =
      line.lacksNewline
      ? "\n\\ " + String(localized: "sourceControl.diff.noFinalNewline", defaultValue: "No newline at end of file") : ""
    // One endless line (minified code) would take the whole screen and a long layout pass.
    let clipped = line.text.count > 4000 ? line.text.prefix(4000) + "…" : line.text[...]
    textLine.text = (line.text.isEmpty ? " " : clipped.replacingOccurrences(of: "\t", with: "    ")) + ending
    switch line.kind {
    case .added:
      signLabel.text = "+"
      signLabel.textColor = Palette.diffAddedSign
      textLine.textColor = Palette.textPrimary
      contentView.backgroundColor = Palette.diffAddedBg
      gutter.backgroundColor = Palette.diffAddedGutter
    case .removed:
      signLabel.text = "−"
      signLabel.textColor = Palette.diffDeletedSign
      textLine.textColor = Palette.textPrimary
      contentView.backgroundColor = Palette.diffDeletedBg
      gutter.backgroundColor = Palette.diffDeletedGutter
    case .context:
      signLabel.text = " "
      textLine.textColor = Palette.textPrimary
      contentView.backgroundColor = Palette.editorSurface
      gutter.backgroundColor = .clear
    }
    if let code, code.length > 0, code.length <= 4000 {
      let text = NSMutableAttributedString(attributedString: code)
      text.mutableString.replaceOccurrences(of: "\t", with: "    ", range: NSRange(location: 0, length: text.length))
      text.append(NSAttributedString(string: ending, attributes: [.font: Typography.mono(12), .foregroundColor: Palette.textMuted]))
      textLine.attributedText = text
    }
  }
}

/// Folded unchanged lines; tapping shows them.
final class DiffFoldCell: UITableViewCell {
  static let reuseIdentifier = "diffFold"

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = Palette.editorSurface
    contentView.backgroundColor = Palette.diffFoldBg
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(count: Int, scope: String?) {
    var content = UIListContentConfiguration.cell()
    content.text = String.localizedStringWithFormat(
      String(localized: "components.diffReviewBody.unchangedLines", defaultValue: "%lld unchanged lines"), count)
    if let scope { content.text? += "  " + scope }
    content.textProperties.numberOfLines = 1
    content.textProperties.font = Typography.mono(12)
    content.textProperties.color = Palette.diffFoldText
    content.textProperties.alignment = .center
    content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
    contentConfiguration = content
    accessibilityLabel = String.localizedStringWithFormat(
      String(localized: "components.diffReviewBody.showUnchangedLines", defaultValue: "Show %lld unchanged lines"), count)
  }
}

/// Anything in the diff that isn't a line: a note on the file, a GitHub thread, a hint.
final class DiffRemarkCell: UITableViewCell {
  static let reuseIdentifier = "diffRemark"

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = Palette.editorSurface
    contentView.backgroundColor = Palette.bgPanel
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(title: String?, text: String?, icon: Lucide?, tint: UIColor, opens: Bool) {
    var content = UIListContentConfiguration.subtitleCell()
    content.text = title
    content.textProperties.font = Typography.font(Typography.metaSize, .semibold)
    content.textProperties.color = tint == Palette.statusAmber ? tint : Palette.textSecondary
    content.secondaryText = text
    content.secondaryTextProperties.font = Typography.font(Typography.bodySize)
    content.secondaryTextProperties.color = Palette.textPrimary
    content.secondaryTextProperties.numberOfLines = 4
    content.image = icon?.image(size: 16, strokeWidth: 2.2)
    content.imageProperties.tintColor = tint
    content.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: Spacing.md, leading: Spacing.lg, bottom: Spacing.md, trailing: Spacing.lg)
    contentConfiguration = content
    accessoryType = opens ? .disclosureIndicator : .none
    selectionStyle = opens ? .default : .none
  }
}

/// The new side of a changed picture, fitted to the width.
final class DiffImageCell: UITableViewCell {
  static let reuseIdentifier = "diffImage"
  private let picture = UIImageView()
  private var ratio: NSLayoutConstraint?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = Palette.editorSurface
    picture.contentMode = .scaleAspectFit
    picture.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(picture)
    picture.pin(to: contentView, insets: UIEdgeInsets(top: Spacing.lg, left: Spacing.lg, bottom: Spacing.lg, right: Spacing.lg))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ image: UIImage) {
    picture.image = image
    ratio?.isActive = false
    ratio = picture.heightAnchor.constraint(
      equalTo: picture.widthAnchor, multiplier: min(2, image.size.height / max(1, image.size.width)))
    ratio?.priority = .init(999)
    ratio?.isActive = true
  }
}

/// Both sides of a diff in their syntax colours, by line. Each side is coloured whole, so a string or comment that
/// spans lines reads right.
@MainActor
struct DiffColours {
  private let old: [NSAttributedString]
  private let new: [NSAttributedString]

  /// Nil when the path names no known language, or a side is too long to colour.
  init?(original: String, modified: String, path: String) {
    guard let language = FileMarkdownView.language(for: path), max(original.utf16.count, modified.utf16.count) <= CodeColors.limit
    else { return nil }
    old = Self.lines(original, language)
    new = Self.lines(modified, language)
  }

  func text(of line: LineDiff.Line) -> NSAttributedString? {
    let (side, number) = line.kind == .removed ? (old, line.oldNumber) : (new, line.newNumber)
    guard let number, side.indices.contains(number - 1), side[number - 1].string == line.text else { return nil }
    return side[number - 1]
  }

  private static func lines(_ text: String, _ language: String) -> [NSAttributedString] {
    guard !text.isEmpty else { return [] }
    let whole = CodeColors.render(text, language: language)
    let string = whole.string as NSString
    var lines: [NSAttributedString] = []
    var start = 0
    while start <= string.length {
      let found = string.range(of: "\n", range: NSRange(location: start, length: string.length - start))
      var end = found.location == NSNotFound ? string.length : found.location
      if end > start, string.character(at: end - 1) == 13 { end -= 1 }
      lines.append(whole.attributedSubstring(from: NSRange(location: start, length: end - start)))
      guard found.location != NSNotFound else { break }
      start = found.location + 1
    }
    return lines
  }
}
