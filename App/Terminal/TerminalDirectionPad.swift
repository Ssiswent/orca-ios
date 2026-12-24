import OrcaCore
import UIKit

/// The floating pad over the terminal (MobileTerminalDirectionPad.tsx): arrows that repeat while held, Enter in
/// the middle, ⌫ and Interrupt in the corners. Its handle moves it; the lock keeps it where it is.
final class TerminalDirectionPad: UIView {
  var onKey: ((TerminalKeyBytes) -> Void)?
  /// The pad moved or was locked, and wants laying out again.
  var onPlacementChange: (() -> Void)?

  private static let handleHeight: CGFloat = 28
  private static let gap: CGFloat = 4
  private static let inset: CGFloat = 6
  static let size = CGSize(
    width: 3 * TerminalKeyControl.height + 2 * gap + 2 * inset,
    height: handleHeight + 3 * TerminalKeyControl.height + 3 * gap + 2 * inset)

  /// Where the pad sits; a nil `left` is above its toolbar key.
  private struct Placement: Codable {
    var left: CGFloat?
    var bottom: CGFloat = 10
    var locked = false

    static let key = "Terminal.directionPad"

    static var saved: Placement {
      UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Placement.self, from: $0) } ?? Placement()
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
  }

  private var placement = Placement.saved
  private var dragStart = CGPoint.zero
  private let surface = GlassSurface(interactive: true)
  private let grabber = UIView()
  private let handle = UIView()
  private let lock = UIButton(type: .system)
  private var controls: [TerminalKeyControl] = []

  init() {
    super.init(frame: CGRect(origin: .zero, size: Self.size))
    accessibilityLabel = String(localized: "session.terminalToolbar.directionPad", defaultValue: "D-pad")
    surface.cornerConfiguration = .corners(radius: .fixed(Radius.floating))
    addSubview(surface)
    surface.pin(to: self)
    buildHandle()
    let interrupt = TerminalKeyBytes(.character("c"), .control)!
    let rows: [[(TerminalKeyBytes, Lucide)?]] = [
      [(TerminalKeyBytes(.backspace), .delete), (TerminalKeyBytes(.arrowUp), .chevronUp), (interrupt, .brushCleaning)],
      [(TerminalKeyBytes(.arrowLeft), .chevronLeft), (TerminalKeyBytes(.enter), .cornerDownLeft), (TerminalKeyBytes(.arrowRight), .chevronRight)],
      [nil, (TerminalKeyBytes(.arrowDown), .chevronDown), nil],
    ]
    let grid = UIStackView(arrangedSubviews: rows.map { row in
      let line = UIStackView(arrangedSubviews: row.map { cell in cell.map { key($0.0, icon: $0.1) } ?? UIView() })
      line.distribution = .fillEqually
      line.spacing = Self.gap
      return line
    })
    grid.axis = .vertical
    grid.spacing = Self.gap
    grid.translatesAutoresizingMaskIntoConstraints = false
    surface.contentView.addSubview(grid)
    NSLayoutConstraint.activate([
      grid.leadingAnchor.constraint(equalTo: surface.contentView.leadingAnchor, constant: Self.inset),
      grid.trailingAnchor.constraint(equalTo: surface.contentView.trailingAnchor, constant: -Self.inset),
      grid.bottomAnchor.constraint(equalTo: surface.contentView.bottomAnchor, constant: -Self.inset),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func key(_ bytes: TerminalKeyBytes, icon: Lucide) -> TerminalKeyControl {
    let control = TerminalKeyControl(.image(icon.image(size: 20)), surface: .cell)
    control.repeats = bytes.repeats
    control.accessibilityLabel = bytes.modifiers == .control
      ? String(localized: "session.accessoryKeys.interrupt", defaultValue: "Interrupt terminal")
      : KeyboardBarKey.combo(bytes).spokenName
    control.onPress = { [weak self] in self?.onKey?(bytes) }
    controls.append(control)
    return control
  }

  private func buildHandle() {
    let content = surface.contentView
    grabber.backgroundColor = Palette.textMuted
    grabber.layer.cornerRadius = 2.5
    grabber.isUserInteractionEnabled = false
    handle.isAccessibilityElement = true
    handle.accessibilityLabel = String(localized: "session.terminalToolbar.moveDirectionPad", defaultValue: "Move D-pad")
    handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged)))
    lock.tintColor = Palette.textSecondary
    lock.addAction(UIAction { [weak self] _ in self?.toggleLock() }, for: .touchUpInside)
    for view in [handle, grabber, lock] {
      view.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(view)
    }
    NSLayoutConstraint.activate([
      handle.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      handle.trailingAnchor.constraint(equalTo: lock.leadingAnchor),
      handle.topAnchor.constraint(equalTo: content.topAnchor),
      handle.heightAnchor.constraint(equalToConstant: Self.handleHeight + Self.inset),
      grabber.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      grabber.centerYAnchor.constraint(equalTo: handle.centerYAnchor),
      grabber.widthAnchor.constraint(equalToConstant: 36),
      grabber.heightAnchor.constraint(equalToConstant: 5),
      lock.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      lock.topAnchor.constraint(equalTo: handle.topAnchor),
      lock.bottomAnchor.constraint(equalTo: handle.bottomAnchor),
      lock.widthAnchor.constraint(equalToConstant: 44),
    ])
    showLock()
  }

  func update(sends: Bool) {
    for control in controls { control.isEnabled = sends }
  }

  private func showLock() {
    lock.setImage((placement.locked ? Lucide.lock : Lucide.lockOpen).image(size: 14), for: .normal)
    lock.accessibilityLabel = placement.locked
      ? String(localized: "session.terminalToolbar.unlockDirectionPad", defaultValue: "Unlock D-pad position")
      : String(localized: "session.terminalToolbar.lockDirectionPad", defaultValue: "Lock D-pad position")
    grabber.alpha = placement.locked ? 0.3 : 0.7
  }

  private func toggleLock() {
    placement.locked.toggle()
    placement.save()
    showLock()
  }

  // MARK: Placement

  private var area = CGRect.zero

  /// Lays the pad out in `area`, the terminal in its superview's points, above `anchor` until it is moved.
  func place(in area: CGRect, anchor: CGFloat?) {
    self.area = area
    let left = placement.left ?? (anchor ?? area.midX) - area.minX - Self.size.width / 2
    let position = clamp(left: left, bottom: placement.bottom)
    frame = CGRect(
      x: area.minX + position.left, y: area.maxY - position.bottom - Self.size.height, width: Self.size.width, height: Self.size.height)
  }

  private func clamp(left: CGFloat, bottom: CGFloat) -> (left: CGFloat, bottom: CGFloat) {
    let edge = Spacing.sm
    return (
      min(max(left, edge), max(edge, area.width - Self.size.width - edge)),
      min(max(bottom, 0), max(0, area.height - Self.size.height))
    )
  }

  @objc private func dragged(_ pan: UIPanGestureRecognizer) {
    guard !placement.locked else { return }
    if pan.state == .began { dragStart = CGPoint(x: frame.minX - area.minX, y: area.maxY - frame.maxY) }
    let moved = pan.translation(in: superview)
    let next = clamp(left: dragStart.x + moved.x, bottom: dragStart.y - moved.y)
    placement.left = next.left
    placement.bottom = next.bottom
    onPlacementChange?()
    if pan.state == .ended || pan.state == .cancelled { placement.save() }
  }
}
