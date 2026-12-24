import OrcaCore
import UIKit

/// The browser's controls under the page (MobileBrowserBottomBar.tsx): Back, then the keyboard, the site and
/// Reload in one capsule, then More. Editing the address leaves the field and Cancel.
final class BrowserBottomBar: UIStackView, UITextFieldDelegate {
  struct State: Equatable {
    var url = ""
    var isEnabled = false
    var canGoBack = false
    var isLoading = false
    var canStop = false
  }

  static let height: CGFloat = 44

  var onBack: (() -> Void)?
  var onType: (() -> Void)?
  var onReload: (() -> Void)?
  var onStop: (() -> Void)?
  /// Takes the text as typed; false keeps it for another try.
  var onGo: ((String) -> Bool)?
  var onEditing: ((Bool) -> Void)?
  var menu: (() -> [UIMenuElement])?

  private(set) var isEditing = false
  private var state = State()
  private let back = UIButton(configuration: .glass())
  private let more = UIButton(configuration: .glass())
  private let cancel = UIButton(configuration: .glass())
  private let type = UIButton(configuration: .plain())
  private let reload = UIButton(configuration: .plain())
  private let site = UIButton(configuration: .plain())
  private let field = UITextField()
  private let progress = BrowserProgressLine()

  init() {
    super.init(frame: .zero)
    spacing = Spacing.sm
    alignment = .center
    round(back, .arrowLeft, String(localized: "common.back", defaultValue: "Back")) { [weak self] in self?.onBack?() }
    round(more, .ellipsis, String(localized: "browser.bottomBar.more", defaultValue: "More"), nil)
    more.showsMenuAsPrimaryAction = true
    more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.menu?() ?? []) }])
    round(cancel, .x, String(localized: "common.cancel", defaultValue: "Cancel")) { [weak self] in self?.field.resignFirstResponder() }

    let pill = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    pill.cornerConfiguration = .capsule()
    pill.clipsToBounds = true
    bare(type, .keyboard, String(localized: "browser.bottomBar.typeOnPage", defaultValue: "Type on page")) { [weak self] in
      self?.onType?()
    }
    bare(reload, .refreshCw, nil) { [weak self] in
      guard let self else { return }
      self.showsStop ? self.onStop?() : self.onReload?()
    }
    site.configuration?.contentInsets = .zero
    site.configuration?.titleLineBreakMode = .byTruncatingMiddle
    site.configuration?.imagePadding = Spacing.xs
    site.addAction(UIAction { [weak self] _ in self?.edit() }, for: .primaryActionTriggered)
    site.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    field.font = Typography.font(16)
    field.textColor = Palette.textPrimary
    field.keyboardType = .webSearch
    field.textContentType = .URL
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.returnKeyType = .go
    field.clearButtonMode = .whileEditing
    field.placeholder = String(localized: "browser.bottomBar.addressPlaceholder", defaultValue: "Search or enter address")
    field.accessibilityLabel = String(localized: "browser.bottomBar.address", defaultValue: "Address")
    field.delegate = self
    field.isHidden = true

    let row = UIStackView(arrangedSubviews: [type, site, field, reload])
    row.alignment = .fill
    row.isLayoutMarginsRelativeArrangement = true
    row.insetsLayoutMarginsFromSafeArea = false
    row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: Spacing.xs, bottom: 0, trailing: Spacing.xs)
    pill.contentView.addSubview(row)
    row.pin(to: pill.contentView)
    progress.translatesAutoresizingMaskIntoConstraints = false
    pill.contentView.addSubview(progress)
    NSLayoutConstraint.activate([
      pill.heightAnchor.constraint(equalToConstant: Self.height),
      progress.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor),
      progress.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor),
      progress.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor),
      progress.heightAnchor.constraint(equalToConstant: 2),
    ])
    pill.setContentHuggingPriority(.defaultLow, for: .horizontal)
    for part in [back, pill, more, cancel] { addArrangedSubview(part) }
    render()
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var showsStop: Bool { state.isLoading && state.canStop }

  func apply(_ next: State) {
    guard next != state else { return }
    state = next
    render()
  }

  /// Opens the address with all of it selected.
  func edit() {
    guard state.isEnabled, !isEditing else { return }
    isEditing = true
    field.text = BrowserURL.isBlank(state.url) ? "" : BrowserURL.display(state.url)
    render()
    field.becomeFirstResponder()
    field.selectAll(nil)
    onEditing?(true)
  }

  private func render() {
    back.isHidden = isEditing || !state.canGoBack
    more.isHidden = isEditing
    cancel.isHidden = !isEditing
    type.isHidden = isEditing
    reload.isHidden = isEditing
    site.isHidden = isEditing
    field.isHidden = !isEditing
    for button in [back, more, type, reload, site] { button.isEnabled = state.isEnabled }
    reload.configuration?.image = (showsStop ? Lucide.x : .refreshCw).image(size: 18)
    reload.accessibilityLabel =
      showsStop
      ? String(localized: "browser.paneView.stop", defaultValue: "Stop") : String(localized: "browser.paneView.reload", defaultValue: "Reload")
    let label = BrowserURL.label(state.url)
    let text = label?.text ?? String(localized: "browser.bottomBar.addressPlaceholder", defaultValue: "Search or enter address")
    site.configuration?.attributedTitle = AttributedString(text, attributes: AttributeContainer([.font: Typography.font(15)]))
    site.configuration?.baseForegroundColor = label == nil ? Palette.textMuted : Palette.textPrimary
    site.configuration?.image = label?.isSecure == true ? Lucide.lock.image(size: 12) : nil
    site.accessibilityLabel = String(localized: "browser.bottomBar.address", defaultValue: "Address")
    site.accessibilityValue = label == nil ? nil : state.url
    progress.isLoading = state.isLoading
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if onGo?(textField.text ?? "") == true { textField.resignFirstResponder() }
    return true
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    guard isEditing else { return }
    isEditing = false
    render()
    onEditing?(false)
  }

  private func round(_ button: UIButton, _ icon: Lucide, _ label: String, _ action: (() -> Void)?) {
    button.configuration?.cornerStyle = .capsule
    prepare(button, icon, label, action)
    button.widthAnchor.constraint(equalToConstant: Self.height).isActive = true
    button.heightAnchor.constraint(equalToConstant: Self.height).isActive = true
  }

  private func bare(_ button: UIButton, _ icon: Lucide, _ label: String?, _ action: @escaping () -> Void) {
    button.configuration?.baseForegroundColor = Palette.textSecondary
    prepare(button, icon, label, action)
    button.widthAnchor.constraint(equalToConstant: 40).isActive = true
  }

  private func prepare(_ button: UIButton, _ icon: Lucide, _ label: String?, _ action: (() -> Void)?) {
    button.configuration?.image = icon.image(size: 18)
    button.configuration?.contentInsets = .zero
    button.accessibilityLabel = label
    if let action { button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered) }
  }
}

/// A page's load, which reports no amount: it runs ahead quickly, then slower, and fills when the page is in.
private final class BrowserProgressLine: UIView {
  private let fill = UIView()
  private var run: Task<Void, Never>?
  private var amount: CGFloat = 0

  var isLoading = false {
    didSet { if isLoading != oldValue { isLoading ? start() : finish() } }
  }

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    fill.backgroundColor = Palette.accentBlue
    fill.alpha = 0
    addSubview(fill)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    fill.frame = CGRect(x: 0, y: 0, width: bounds.width * amount, height: bounds.height)
  }

  private func start() {
    run?.cancel()
    run = Task { [weak self] in
      // A page that loads at once shows no line.
      guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
      UIView.performWithoutAnimation { self?.move(to: 0) }
      self?.fill.alpha = 1
      for (amount, seconds) in [(0.15, 0.3), (0.45, 2), (0.7, 6), (0.85, 15), (0.9, 30)] as [(CGFloat, Double)] {
        UIView.animate(withDuration: seconds, delay: 0, options: .curveEaseOut) { self?.move(to: amount) }
        guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
      }
    }
  }

  private func finish() {
    run?.cancel()
    guard fill.alpha > 0 else { return }
    UIView.animate(withDuration: 0.2, delay: 0, options: .beginFromCurrentState) {
      self.move(to: 1)
    } completion: { _ in
      guard !self.isLoading else { return }
      UIView.animate(withDuration: 0.2) { self.fill.alpha = 0 }
    }
  }

  private func move(to amount: CGFloat) {
    self.amount = amount
    layoutSubviews()
  }
}
