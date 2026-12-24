import UIKit

/// Dragging the line between two pages. The pages themselves are laid out for where the line is as it moves, under a
/// light blur that takes the edge off words wrapping anew; over them a dark seam follows the finger every frame.
/// Laying the pages out holds this thread up for a few frames. The seam doesn't wait for it: it is sent on ahead at
/// the finger's pace for as long as the layout is expected to take, drawn by the system meanwhile, and the pages are
/// laid out for where that gets it. The list beside a page and two sessions side by side both use it.
@MainActor
final class SplitResize {
  struct Stage {
    let host: UIView
    /// What stays over the veil.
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
    /// Lays both pages out for the line being here; nothing is kept.
    let relay: (CGFloat) -> Void
  }

  enum Drop {
    /// The line rests here, from the area's leading edge.
    case at(CGFloat)
    /// Dragged off one side: that page goes.
    case away(leading: Bool)
  }

  var stage: (() -> Stage?)?
  var onDrop: ((Drop) -> Void)?
  var isDragging: Bool { veil != nil }
  /// A line is being dragged: pages lay out for each width on the way as cheaply as they can.
  private(set) static var isLive = false
  /// It was let go.
  static let didEnd = Notification.Name("orca.splitResize.didEnd")

  private let divider: SplitDivider
  private var veil: Veil?
  private var current: Stage?
  private var stop: CGFloat?
  private var away: Bool?
  private var atLimit = false
  private var line: CGFloat = 0
  /// Where the pages are laid out for.
  private var laid: CGFloat = 0
  private var relaysAfter: CFTimeInterval = 0
  /// What laying the pages out has been taking.
  private var cost: CFTimeInterval = 0.03
  private var movedAt: CFTimeInterval = 0
  /// The finger's, in points a second.
  private var velocity: CGFloat = 0
  private var link: CADisplayLink?

  fileprivate static let gap: CGFloat = 12
  /// The furthest the seam is sent ahead of a layout: a line flung further than this gets its pages when it slows.
  private static let lead: CGFloat = 40

  init(_ divider: SplitDivider) {
    self.divider = divider
    divider.onBegin = { [weak self] in self?.begin() }
    divider.onMove = { [weak self] in self?.move(to: $0) }
    divider.onEnd = { [weak self] in self?.end() }
  }

  private func begin() {
    // Caught again while the last one settles.
    veil?.removeFromSuperview()
    veil = nil
    guard let stage = stage?() else { return }
    current = stage
    line = (stage.end + stage.start) / 2
    laid = line
    velocity = 0
    Self.isLive = true
    movedAt = CACurrentMediaTime()
    relaysAfter = 0
    let veil = Veil(stage)
    stage.host.insertSubview(veil, belowSubview: stage.below)
    self.veil = veil
    veil.lift(at: line)
    link?.invalidate()
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  private func move(to x: CGFloat) {
    guard let veil, let stage = current else { return }
    let width = stage.area.width
    let raw = min(max(x - stage.area.minX, 0), width)
    let near = stage.stops.first { abs($0 - raw) < 10 }
    let leaves: Bool? = raw < stage.narrowest - 70 ? true : !stage.keepsTrailing && raw > width - stage.narrowest + 70 ? false : nil
    if leaves != away {
      away = leaves
      UIImpactFeedbackGenerator(style: leaves == nil ? .light : .heavy).impactOccurred()
      veil.dim(leading: leaves == true, trailing: leaves == false)
    }
    let limit = raw < stage.narrowest || raw > width - stage.narrowest
    if limit != atLimit {
      atLimit = limit
      if limit { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
    }
    let now = CACurrentMediaTime()
    let next = near ?? raw
    velocity = velocity * 0.5 + (next - line) / max(0.004, now - movedAt) * 0.5
    movedAt = now
    line = next
    if near != stop {
      // Drawn in, and let out again.
      stop = near
      if near != nil { Haptics.select() }
      UIView.animate(springDuration: 0.2, bounce: 0.2, options: [.allowUserInteraction, .beginFromCurrentState]) { place(veil, stage) }
    } else {
      place(veil, stage)
    }
    relay()
  }

  /// A finger at rest sends nothing: this is what notices.
  @objc private func tick() {
    guard current != nil else { return }
    if CACurrentMediaTime() - movedAt > 0.04 { velocity = 0 }
    relay()
  }

  private func place(_ veil: Veil, _ stage: Stage) {
    veil.place(at: line, laid: laid)
    divider.center.x = stage.area.minX + line
  }

  /// Where the pages are laid out with the line at `line`: neither narrower than it can be shown.
  private func reach(_ line: CGFloat, _ stage: Stage) -> CGFloat {
    let least = max(80, stage.narrowest - 70)
    return min(max(line, least), stage.area.width - (stage.keepsTrailing ? stage.narrowest : least)).rounded()
  }

  private func relay() {
    guard let veil, let stage = current else { return }
    let start = CACurrentMediaTime()
    guard start >= relaysAfter else { return }
    // Where the finger has the line by the time the pages show: drawn in by a stop, it is there already.
    let ahead = stop == nil ? velocity * cost : 0
    guard abs(ahead) <= Self.lead else { return }
    let coming = min(max(line + ahead, 0), stage.area.width)
    let target = reach(coming, stage)
    guard abs(target - laid) >= 1 else { return }
    if abs(coming - line) > 0.5 {
      UIView.animate(withDuration: cost, delay: 0, options: [.curveLinear, .allowUserInteraction, .beginFromCurrentState]) { [self] in
        veil.place(at: coming, laid: laid)
        divider.center.x = stage.area.minX + coming
      }
      // On its way before the layout starts.
      CATransaction.flush()
    }
    UIView.performWithoutAnimation {
      stage.relay(target)
      veil.place(at: coming, laid: target)
    }
    laid = target
    // Drawing the pages is part of what it takes.
    CATransaction.flush()
    let end = CACurrentMediaTime()
    cost = min(0.08, cost * 0.3 + (end - start) * 0.7)
    // The finger gets as long as the pages did.
    relaysAfter = end + max(1.0 / 70, end - start)
  }

  private func end() {
    guard let veil, let stage = current else { return }
    let width = stage.area.width
    let leaves = away
    stop = nil
    away = nil
    atLimit = false
    current = nil
    link?.invalidate()
    link = nil
    Self.isLive = false
    defer { NotificationCenter.default.post(name: Self.didEnd, object: nil) }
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
    if let leaves {
      UIView.animate(springDuration: 0.32, bounce: 0.1, options: [.allowUserInteraction, .beginFromCurrentState]) {
        place(veil, stage)
      }
      // Out of sight by then, though the spring has yet to come to rest.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [self] in
        guard self.veil === veil else { return }
        self.veil = nil
        // The page left standing takes over under a picture of its own.
        onDrop?(.away(leading: leaves))
        veil.removeFromSuperview()
      }
      return
    }
    self.veil = nil
    UIView.performWithoutAnimation { onDrop?(.at(rest)) }
    laid = rest
    UIView.animate(springDuration: 0.25, bounce: 0.1, options: [.allowUserInteraction, .beginFromCurrentState]) {
      place(veil, stage)
    }
    veil.clear()
  }
}

/// What lies over the two pages while the line between them moves: the blur, the dark seam with the corners it gives
/// the pages, and the room a page has yet to be laid out for.
private final class Veil: UIView {
  /// The line the pages were at.
  private let origin: CGFloat
  private let blur = UIVisualEffectView(effect: nil)
  /// The blur's strength, set by how far along its appearing it is stopped.
  private var strength: UIViewPropertyAnimator?
  private let seam = UIView()
  private let filler = UIView()
  private let shades = [UIView(), UIView()]
  private let corners: [Corner]
  private var solids: [UIView] { [seam] + corners }

  private static let dark = UIColor { $0.userInterfaceStyle == .dark ? .black : UIColor(white: 0.82, alpha: 1) }

  init(_ stage: SplitResize.Stage) {
    origin = (stage.end + stage.start) / 2
    let dark = Self.dark.resolvedColor(with: stage.host.traitCollection)
    corners = (0..<8).map { Corner(dark, right: $0 % 2 == 1, bottom: $0 % 4 >= 2) }
    super.init(frame: stage.area)
    clipsToBounds = true
    isUserInteractionEnabled = false
    blur.frame = bounds
    filler.backgroundColor = Palette.bgBase
    filler.isHidden = true
    seam.backgroundColor = dark
    addSubview(filler)
    addSubview(blur)
    for shade in shades {
      shade.backgroundColor = dark
      shade.alpha = 0
      addSubview(shade)
    }
    solids.forEach {
      $0.alpha = 0
      addSubview($0)
    }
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

  /// The pages come apart: the seam, and corners.
  func lift(at line: CGFloat) {
    place(at: line, laid: line)
    UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { [self] in
      solids.forEach { $0.alpha = 1 }
    }
  }

  /// The seam is at `line`; the pages are laid out for it at `laid`.
  func place(at line: CGFloat, laid: CGFloat) {
    let half = SplitResize.gap / 2
    let end = max(0, line - half)
    let start = min(bounds.width, line + half)
    seam.frame = CGRect(x: line - half, y: 0, width: SplitResize.gap, height: bounds.height)
    let cards = [CGRect(x: 0, y: 0, width: end, height: bounds.height), CGRect(x: start, y: 0, width: bounds.width - start, height: bounds.height)]
    for (index, card) in cards.enumerated() {
      shades[index].frame = card
      for corner in corners[(index * 4)..<(index * 4 + 4)] { corner.sit(in: card) }
    }
    // Between where a page ends and where the seam has got to, the other page would show: bare page instead.
    filler.isHidden = abs(line - laid) < 0.5
    filler.frame = line > laid
      ? CGRect(x: laid - half, y: 0, width: line - laid, height: bounds.height)
      : CGRect(x: line + half, y: 0, width: laid - line, height: bounds.height)
    if let strength, strength.state == .active, !strength.isRunning {
      strength.fractionComplete = min(abs(line - origin) / 40, 1) * 0.18
    }
  }

  /// The page that letting go would close goes dark.
  func dim(leading first: Bool, trailing second: Bool) {
    UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { [self] in
      shades[0].alpha = first ? 0.6 : 0
      shades[1].alpha = second ? 0.6 : 0
    }
  }

  /// The pages are laid out where the line rests: the blur clears and the seam closes.
  func clear() {
    filler.isHidden = true
    if let strength {
      strength.isReversed = true
      strength.continueAnimation(withTimingParameters: UICubicTimingParameters(animationCurve: .easeOut), durationFactor: 0.25)
    }
    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { [self] in
      (solids + shades).forEach { $0.alpha = 0 }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in removeFromSuperview() }
  }
}

/// The dark outside one rounded corner of a page.
private final class Corner: UIView {
  private static let radius: CGFloat = 22
  private let right: Bool
  private let bottom: Bool

  init(_ color: UIColor, right: Bool, bottom: Bool) {
    self.right = right
    self.bottom = bottom
    let side = Self.radius
    super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
    let shape = CAShapeLayer()
    let path = UIBezierPath()
    // The top left one: the square less the quarter circle that is the page's.
    path.move(to: .zero)
    path.addLine(to: CGPoint(x: side, y: 0))
    path.addArc(withCenter: CGPoint(x: side, y: side), radius: side, startAngle: -.pi / 2, endAngle: .pi, clockwise: false)
    path.close()
    shape.path = path.cgPath
    shape.fillColor = color.cgColor
    layer.addSublayer(shape)
    transform = CGAffineTransform(scaleX: right ? -1 : 1, y: bottom ? -1 : 1)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func sit(in card: CGRect) {
    let half = Self.radius / 2
    center = CGPoint(x: right ? card.maxX - half : card.minX + half, y: bottom ? card.maxY - half : card.minY + half)
    isHidden = card.width < Self.radius * 2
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
