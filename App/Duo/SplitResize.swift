import UIKit

/// Dragging the line between two pages as the system does between two apps. The page that narrows is a picture on a
/// card, sliding out of sight; the one that widens is the page itself, blurred, laid out anew behind the blur as often
/// as that can be done without holding up the finger. The list beside a page and two sessions side by side both use it.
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
    /// Lays out the page that widens, the leading one or the other, for the line being here; nothing is kept.
    let relay: (_ line: CGFloat, _ leading: Bool) -> Void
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
  /// The line the page behind the blur was last laid out for, and when it may be again.
  private var laid: CGFloat?
  private var relaysAfter: CFTimeInterval = 0
  private var relays = false
  private var movedAt: CFTimeInterval = 0
  private var speed: CGFloat = 0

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
    laid = nil
    speed = 0
    movedAt = CACurrentMediaTime()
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
      cards.fade(leading: leaves == true, trailing: leaves == false)
    }
    let limit = raw < stage.narrowest || raw > width - stage.narrowest
    if limit != atLimit {
      atLimit = limit
      if limit { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
    }
    let now = CACurrentMediaTime()
    speed = abs((near ?? raw) - line) / max(0.004, now - movedAt)
    movedAt = now
    line = near ?? raw
    if near != stop {
      // Drawn in, and let out again.
      stop = near
      if near != nil { Haptics.select() }
      UIView.animate(springDuration: 0.2, bounce: 0.2, options: [.allowUserInteraction, .beginFromCurrentState]) { place(cards, stage) }
    } else {
      place(cards, stage)
    }
    relaySoon()
  }

  private func place(_ cards: Cards, _ stage: Stage) {
    cards.place(at: line)
    divider.center.x = stage.area.minX + line
  }

  /// The last place the finger rests always gets its layout, however soon after another.
  private func relaySoon() {
    guard !relays else { return }
    relays = true
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, relaysAfter - CACurrentMediaTime())) { [weak self] in
      guard let self else { return }
      relays = false
      relay()
    }
  }

  private func relay() {
    guard let cards, let stage = current, let leading = cards.widens, laid.map({ abs($0 - line) >= 3 }) ?? true else { return }
    let start = CACurrentMediaTime()
    // Nobody reads what flies by; the finger gets the frames.
    if speed > 900, start - movedAt < 0.05 {
      relaysAfter = start + 0.05
      return relaySoon()
    }
    UIView.performWithoutAnimation { stage.relay(line, leading) }
    laid = line
    cards.show(leading: leading, laidAt: line)
    let now = CACurrentMediaTime()
    relaysAfter = now + min(0.4, max(0.06, (now - start) * 5))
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
      cards.clear(at: rest)
    }
  }
}

/// What lies over the two pages while the line between them moves.
private final class Cards: UIView {
  private let leading: Card
  private let trailing: Card
  /// The line they were pictured at.
  private let origin: CGFloat
  /// The dark around the cards; it leaves out the page that shows itself.
  private let ground = UIView()
  /// The dark round the corners of that page: a border whose inner edge is the corner.
  private let rim = UIView()
  /// Where that page doesn't reach yet.
  private let filler = UIView()
  private let blur = UIVisualEffectView(effect: nil)
  /// The blur's strength, set by how far along its appearing it is stopped.
  private var strength: UIViewPropertyAnimator?
  /// Which side is wider than its picture, the leading one or the other.
  private(set) var widens: Bool?
  /// That side shows the page itself, laid out for the line here.
  private var laidAt: CGFloat?

  private static let corner: CGFloat = 22
  private static let border: CGFloat = 60

  init(_ stage: SplitResize.Stage) {
    let area = stage.area
    let first = CGRect(x: area.minX, y: area.minY, width: stage.end, height: area.height)
    let second = CGRect(x: area.minX + stage.start, y: area.minY, width: area.width - stage.start, height: area.height)
    leading = Card(of: stage.host, first, holdsEnd: true)
    trailing = Card(of: stage.host, second, holdsEnd: false)
    origin = (stage.end + stage.start) / 2
    super.init(frame: area)
    clipsToBounds = true
    isUserInteractionEnabled = false
    let dark = UIColor { $0.userInterfaceStyle == .dark ? .black : UIColor(white: 0.82, alpha: 1) }
    ground.backgroundColor = dark
    ground.frame = bounds
    ground.alpha = 0
    filler.backgroundColor = Palette.bgBase
    rim.layer.borderWidth = Self.border
    rim.layer.borderColor = dark.resolvedColor(with: stage.host.traitCollection).cgColor
    rim.layer.cornerRadius = Self.border + Self.corner
    rim.isHidden = true
    [ground, filler, leading, trailing, blur, rim].forEach(addSubview)
    leading.frame = first.offsetBy(dx: -area.minX, dy: -area.minY)
    trailing.frame = second.offsetBy(dx: -area.minX, dy: -area.minY)
    let strength = UIViewPropertyAnimator(duration: 1, curve: .linear) { [blur] in blur.effect = UIBlurEffect(style: .regular) }
    strength.pausesOnCompletion = true
    strength.pauseAnimation()
    self.strength = strength
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func willMove(toSuperview superview: UIView?) {
    super.willMove(toSuperview: superview)
    guard superview == nil, let strength else { return }
    // One left paused may not be let go of.
    self.strength = nil
    strength.stopAnimation(true)
  }

  /// Off the page: corners, and the dark between them.
  func lift(at line: CGFloat) {
    UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { [self] in
      ground.alpha = 1
      leading.layer.cornerRadius = Self.corner
      trailing.layer.cornerRadius = Self.corner
      place(at: line)
    }
  }

  func place(at line: CGFloat) {
    let end = max(0, line - SplitResize.gap / 2)
    let start = line + SplitResize.gap / 2
    let first = CGRect(x: 0, y: 0, width: end, height: bounds.height)
    let second = CGRect(x: start, y: 0, width: max(0, bounds.width - start), height: bounds.height)
    leading.place(first)
    trailing.place(second)
    let wider: Bool? = abs(line - origin) < 1 ? widens : line > origin
    if wider != widens {
      widens = wider
      laidAt = nil
      leading.alpha = 1
      trailing.alpha = 1
      bringSubviewToFront(blur)
      bringSubviewToFront(rim)
      bringSubviewToFront(wider == true ? trailing : leading)
      // They come in where they belong, not from where they last were.
      UIView.performWithoutAnimation {
        blur.frame = line > origin ? first : second
        rim.frame = blur.frame.insetBy(dx: -Self.border, dy: -Self.border)
      }
    }
    guard let widens else { return }
    let wide = widens ? first : second
    blur.frame = wide
    // Enough to take the edge off lines wrapping anew, not to hide them.
    strength?.fractionComplete = min(abs(line - origin) / 60, 1) * 0.16
    rim.isHidden = laidAt == nil
    filler.isHidden = laidAt == nil
    rim.frame = wide.insetBy(dx: -Self.border, dy: -Self.border)
    guard let laidAt else { return ground.frame = bounds }
    if widens {
      ground.frame = CGRect(x: end, y: 0, width: bounds.width - end, height: bounds.height)
      filler.frame = CGRect(x: min(laidAt - SplitResize.gap / 2, end), y: 0, width: max(0, line - laidAt), height: bounds.height)
    } else {
      ground.frame = CGRect(x: 0, y: 0, width: start, height: bounds.height)
      filler.frame = CGRect(x: start, y: 0, width: max(0, laidAt - line), height: bounds.height)
    }
  }

  /// The page on the side that widens was laid out for `line`: it shows in place of its picture.
  func show(leading side: Bool, laidAt line: CGFloat) {
    guard side == widens else { return }
    let first = laidAt == nil
    laidAt = line
    UIView.performWithoutAnimation { place(at: line) }
    guard first else { return }
    let card = side ? leading : trailing
    UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { card.alpha = 0 }
  }

  func fade(leading first: Bool, trailing second: Bool) {
    UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { [self] in
      if widens != true { leading.alpha = first ? 0.4 : 1 }
      if widens != false { trailing.alpha = second ? 0.4 : 1 }
    }
  }

  /// Both pages are laid out where the line rests: the blur clears, and the rest goes. The blur can't be faded by an
  /// alpha, which would take from it what it blurs.
  func clear(at line: CGFloat) {
    filler.isHidden = true
    if let strength {
      strength.isReversed = true
      strength.continueAnimation(withTimingParameters: UICubicTimingParameters(animationCurve: .easeOut), durationFactor: 0.3)
    }
    UIView.animate(withDuration: 0.25, delay: 0.1, options: [.curveEaseInOut, .allowUserInteraction]) { [self] in
      [leading, trailing, ground, rim].forEach { $0.alpha = 0 }
    } completion: { [self] _ in removeFromSuperview() }
  }
}

/// A page's picture at the size it had, held by the edge that is dragged.
private final class Card: UIView {
  /// The half of the divider's grip over the page's edge, left out of the picture.
  private static let grip: CGFloat = 4
  private let picture: UIView
  private let size: CGSize
  private let holdsEnd: Bool

  init(of host: UIView, _ rect: CGRect, holdsEnd: Bool) {
    let shown = CGRect(x: holdsEnd ? rect.minX : rect.minX + Self.grip, y: rect.minY, width: rect.width - Self.grip, height: rect.height)
    picture = host.resizableSnapshotView(from: shown, afterScreenUpdates: false, withCapInsets: .zero) ?? UIView()
    size = rect.size
    self.holdsEnd = holdsEnd
    super.init(frame: rect)
    backgroundColor = Palette.bgBase
    clipsToBounds = true
    layer.cornerCurve = .continuous
    addSubview(picture)
    place(rect)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func place(_ rect: CGRect) {
    frame = rect
    picture.frame = CGRect(x: holdsEnd ? rect.width - size.width : Self.grip, y: 0, width: size.width - Self.grip, height: size.height)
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
