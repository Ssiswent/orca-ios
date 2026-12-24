import UIKit

/// Dragging the line between two pages as the system does between two apps: each is a picture on a card, blurred the
/// further the line is from where it was, and only the cards move while the finger does. The pages themselves are laid
/// out once, when the finger lets go, and show as the blur clears. The list beside a page and two sessions side by side
/// both use it.
@MainActor
final class SplitResize {
  struct Stage {
    let host: UIView
    /// What stays over the cards.
    let below: UIView
    /// What the two pages fill, in the host.
    let area: CGRect
    /// The end of the one and the start of the other, from the area's leading edge.
    let end: CGFloat
    let start: CGFloat
    let narrowest: CGFloat
    /// Where the line likes to rest, from the area's leading edge.
    let stops: [CGFloat]
    /// The page after the line can't be dragged away.
    var keepsTrailing = false
  }

  enum Drop {
    /// The line rests here, from the area's leading edge.
    case at(CGFloat)
    /// Dragged off one side: that page goes.
    case away(leading: Bool)
  }

  var stage: (() -> Stage?)?
  var onDrop: ((Drop) -> Void)?
  var isDragging: Bool { cards != nil }

  private let divider: SplitDivider
  private var cards: Cards?
  private var current: Stage?
  private var stop: CGFloat?
  private var away: Bool?
  private var atLimit = false
  private var line: CGFloat = 0

  fileprivate static let gap: CGFloat = 12

  init(_ divider: SplitDivider) {
    self.divider = divider
    divider.onBegin = { [weak self] in self?.begin() }
    divider.onMove = { [weak self] in self?.move(to: $0) }
    divider.onEnd = { [weak self] in self?.end() }
  }

  private func begin() {
    // Caught again while the last one settles.
    cards?.removeFromSuperview()
    cards = nil
    guard let stage = stage?() else { return }
    current = stage
    line = (stage.end + stage.start) / 2
    let cards = Cards(stage)
    stage.host.insertSubview(cards, belowSubview: stage.below)
    self.cards = cards
    cards.lift(at: line)
  }

  private func move(to x: CGFloat) {
    guard let cards, let stage = current else { return }
    let width = stage.area.width
    let raw = min(max(x - stage.area.minX, 0), width)
    let near = stage.stops.first { abs($0 - raw) < 10 }
    let leaves: Bool? = raw < stage.narrowest - 70 ? true : !stage.keepsTrailing && raw > width - stage.narrowest + 70 ? false : nil
    if leaves != away {
      away = leaves
      UIImpactFeedbackGenerator(style: leaves == nil ? .light : .heavy).impactOccurred()
      cards.dim(leading: leaves == true, trailing: leaves == false)
    }
    let limit = raw < stage.narrowest || raw > width - stage.narrowest
    if limit != atLimit {
      atLimit = limit
      if limit { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
    }
    line = near ?? raw
    if near != stop {
      // Drawn in, and let out again.
      stop = near
      if near != nil { Haptics.select() }
      UIView.animate(springDuration: 0.2, bounce: 0.2, options: [.allowUserInteraction, .beginFromCurrentState]) { place(cards, stage) }
    } else {
      place(cards, stage)
    }
  }

  private func place(_ cards: Cards, _ stage: Stage) {
    cards.place(at: line)
    divider.center.x = stage.area.minX + line
  }

  private func end() {
    guard let cards, let stage = current else { return }
    let width = stage.area.width
    let leaves = away
    stop = nil
    away = nil
    atLimit = false
    current = nil
    line = switch leaves {
    case true?: -Self.gap / 2
    case false?: width + Self.gap / 2
    case nil: min(max(line, stage.narrowest), width - stage.narrowest).rounded()
    }
    if leaves == nil {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
    } else {
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    let rest = line
    UIView.animate(springDuration: 0.32, bounce: 0.1, options: [.allowUserInteraction, .beginFromCurrentState]) {
      place(cards, stage)
    }
    if let leaves {
      // Out of sight by then, though the spring has yet to come to rest.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [self] in
        guard self.cards === cards else { return }
        self.cards = nil
        // The page left standing takes over from its card under a picture of its own.
        onDrop?(.away(leading: leaves))
        cards.removeFromSuperview()
      }
      return
    }
    // The cards are on their way already: laying the pages out can take its time under them.
    CATransaction.flush()
    DispatchQueue.main.async { [self] in
      guard self.cards === cards else { return }
      self.cards = nil
      onDrop?(.at(rest))
      cards.clear()
    }
  }
}

/// The two pictures, over the pages they are of.
private final class Cards: UIView {
  private let leading: Card
  private let trailing: Card
  /// The line they were pictured at.
  private let origin: CGFloat
  private static let dark = UIColor { $0.userInterfaceStyle == .dark ? .black : UIColor(white: 0.82, alpha: 1) }

  init(_ stage: SplitResize.Stage) {
    let area = stage.area
    let first = CGRect(x: area.minX, y: area.minY, width: stage.end, height: area.height)
    let second = CGRect(x: area.minX + stage.start, y: area.minY, width: area.width - stage.start, height: area.height)
    leading = Card(of: stage.host, first, gripAtEnd: true, dim: Self.dark)
    trailing = Card(of: stage.host, second, gripAtEnd: false, dim: Self.dark)
    origin = (stage.end + stage.start) / 2
    super.init(frame: area)
    clipsToBounds = true
    isUserInteractionEnabled = false
    addSubview(leading)
    addSubview(trailing)
    leading.frame = first.offsetBy(dx: -area.minX, dy: -area.minY)
    trailing.frame = second.offsetBy(dx: -area.minX, dy: -area.minY)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Off the page: corners, and the dark between them.
  func lift(at line: CGFloat) {
    UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { [self] in
      backgroundColor = Self.dark
      leading.layer.cornerRadius = 22
      trailing.layer.cornerRadius = 22
      place(at: line)
    }
  }

  func place(at line: CGFloat) {
    let end = line - SplitResize.gap / 2
    let start = line + SplitResize.gap / 2
    // Neither page is drawn for the width it has now, the wider it is off the less so.
    let blur = min(abs(line - origin) / 50, 1) * 0.3
    leading.place(CGRect(x: 0, y: 0, width: max(0, end), height: bounds.height), blur: blur)
    trailing.place(CGRect(x: start, y: 0, width: max(0, bounds.width - start), height: bounds.height), blur: blur)
  }

  /// The page that letting go would close goes dark.
  func dim(leading first: Bool, trailing second: Bool) {
    UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { [self] in
      leading.shade.alpha = first ? 0.6 : 0
      trailing.shade.alpha = second ? 0.6 : 0
    }
  }

  /// Both pages are laid out where the line rests: they show through as the blur clears.
  func clear() {
    leading.clear()
    trailing.clear()
    UIView.animate(withDuration: 0.2, delay: 0.06, options: [.curveEaseInOut, .allowUserInteraction]) { [self] in
      backgroundColor = .clear
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in removeFromSuperview() }
  }
}

/// A page's picture at the size it had, held by its leading edge as the page itself is: narrower, it loses its end;
/// wider, it has room it wasn't drawn for.
private final class Card: UIView {
  /// The half of the divider's grip over the page's edge, left out of the picture.
  private static let grip: CGFloat = 4
  private let picture: UIView
  private let size: CGSize
  private let gripAtEnd: Bool
  private let blur = UIVisualEffectView(effect: nil)
  /// The blur's strength, set by how far along its appearing it is stopped.
  private var strength: UIViewPropertyAnimator?
  /// Over the blur, which an alpha on the card would undo.
  let shade = UIView()

  init(of host: UIView, _ rect: CGRect, gripAtEnd: Bool, dim: UIColor) {
    let shown = CGRect(x: gripAtEnd ? rect.minX : rect.minX + Self.grip, y: rect.minY, width: rect.width - Self.grip, height: rect.height)
    picture = host.resizableSnapshotView(from: shown, afterScreenUpdates: false, withCapInsets: .zero) ?? UIView()
    size = rect.size
    self.gripAtEnd = gripAtEnd
    super.init(frame: rect)
    backgroundColor = Palette.bgBase
    clipsToBounds = true
    layer.cornerCurve = .continuous
    shade.backgroundColor = dim
    shade.alpha = 0
    addSubview(picture)
    addSubview(blur)
    addSubview(shade)
    let strength = UIViewPropertyAnimator(duration: 1, curve: .linear) { [blur] in blur.effect = UIBlurEffect(style: .regular) }
    strength.pausesOnCompletion = true
    strength.pauseAnimation()
    self.strength = strength
    place(rect, blur: 0)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func willMove(toSuperview superview: UIView?) {
    super.willMove(toSuperview: superview)
    guard superview == nil, let strength else { return }
    // One left paused may not be let go of.
    self.strength = nil
    strength.stopAnimation(true)
  }

  func place(_ rect: CGRect, blur amount: CGFloat) {
    frame = rect
    picture.frame = CGRect(x: gripAtEnd ? 0 : Self.grip, y: 0, width: size.width - Self.grip, height: size.height)
    blur.frame = CGRect(origin: .zero, size: rect.size)
    shade.frame = blur.frame
    if let strength, strength.state == .active, !strength.isRunning { strength.fractionComplete = amount }
  }

  /// The page is under the card, laid out: the picture goes first, and what blur is left clears over the page.
  func clear() {
    if let strength {
      strength.isReversed = true
      strength.continueAnimation(withTimingParameters: UICubicTimingParameters(animationCurve: .easeOut), durationFactor: 0.3)
    }
    UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { [self] in
      picture.alpha = 0
      shade.alpha = 0
      backgroundColor = .clear
    }
  }
}

/// The line between two panes, with a grip to drag it by.
final class SplitDivider: UIView {
  static let width: CGFloat = 28
  /// The finger has moved it, once a drag.
  var onBegin: (() -> Void)?
  /// Where the finger has it, in the view around it.
  var onMove: ((CGFloat) -> Void)?
  var onEnd: (() -> Void)?
  var onReset: (() -> Void)?
  private let line = UIView()
  /// Off where the system draws one.
  var showsLine = true { didSet { line.isHidden = !showsLine } }
  private let grip = UIView()
  private var offset: CGFloat = 0
  private var start: CGFloat = 0
  private var isMoving = false

  init() {
    super.init(frame: .zero)
    line.backgroundColor = Palette.borderSubtle
    line.isUserInteractionEnabled = false
    grip.backgroundColor = Palette.textMuted.withAlphaComponent(0.55)
    grip.isUserInteractionEnabled = false
    grip.layer.cornerCurve = .continuous
    addSubview(line)
    addSubview(grip)
    let pan = UILongPressGestureRecognizer(target: self, action: #selector(dragged(_:)))
    pan.minimumPressDuration = 0
    pan.allowableMovement = .greatestFiniteMagnitude
    addGestureRecognizer(pan)
    let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
    double.numberOfTapsRequired = 2
    double.delegate = self
    addGestureRecognizer(double)
    isAccessibilityElement = true
    accessibilityTraits = .adjustable
    accessibilityLabel = String(localized: "orcaios.split.divider", defaultValue: "Split divider")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var isHeld = false

  override func layoutSubviews() {
    super.layoutSubviews()
    let scale = 1 / max(traitCollection.displayScale, 1)
    line.frame = CGRect(x: bounds.midX - scale / 2, y: 0, width: scale, height: bounds.height)
    let size = isHeld ? CGSize(width: 7, height: 64) : CGSize(width: 5, height: 44)
    grip.bounds.size = size
    grip.center = CGPoint(x: bounds.midX, y: min(bounds.midY, window.map { convert(CGPoint(x: 0, y: $0.bounds.midY), from: nil).y } ?? bounds.midY))
    grip.layer.cornerRadius = size.width / 2
  }

  private func hold(_ held: Bool) {
    isHeld = held
    UIView.animate(springDuration: 0.25, bounce: 0.3) {
      grip.backgroundColor = held ? Palette.textPrimary : Palette.textMuted.withAlphaComponent(0.55)
      setNeedsLayout()
      layoutIfNeeded()
    }
  }

  @objc private func dragged(_ gesture: UILongPressGestureRecognizer) {
    let x = gesture.location(in: superview).x
    switch gesture.state {
    case .began:
      offset = x - center.x
      start = x
      hold(true)
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
    case .changed:
      if !isMoving {
        guard abs(x - start) > 2 else { return }
        isMoving = true
        onBegin?()
      }
      onMove?(x - offset)
    case .ended, .cancelled, .failed:
      hold(false)
      guard isMoving else { return }
      isMoving = false
      onEnd?()
    default: break
    }
  }

  @objc private func doubleTapped() {
    Haptics.select()
    onReset?()
  }

  override func accessibilityIncrement() { step(1) }
  override func accessibilityDecrement() { step(-1) }
  private func step(_ by: CGFloat) {
    onBegin?()
    onMove?(center.x + by * 60)
    onEnd?()
  }
}

extension SplitDivider: UIGestureRecognizerDelegate {
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    other.view === self
  }
}
