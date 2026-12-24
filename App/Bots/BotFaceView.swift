import OrcaCore
import UIKit

/// A bot's round face with its state (bots/BotFace.tsx): an orange ring and "?" when it asks, a turning ring
/// while it works, a green dot when it finished unread, faded under a moon when asleep, a gauge at its limit.
final class BotFaceView: UIView {
  enum Size {
    case row, strip

    var ring: CGFloat { self == .row ? 40 : 64 }
    var avatar: CGFloat { self == .row ? 32 : 54 }
    var stroke: CGFloat { self == .row ? 2 : 2.5 }
    var badge: CGFloat { self == .row ? 15 : 20 }
    var dot: CGFloat { self == .row ? 11 : 16 }
    var mark: CGFloat { self == .row ? 9 : 11 }
    var inset: CGFloat { self == .row ? -1 : 2 }
  }

  let avatar: BotAvatarView
  private let stack: BotFaceStackView
  private let size: Size
  private let ring = CAShapeLayer()
  private let badge = UIView()
  private let glyph = UIImageView()
  private let question = TextLabel("?", size: 9, weight: .heavy, color: .white, alignment: .center)
  private var face = BotRowFacts.Face.idle
  /// What the badge is cut out of.
  var surface = Palette.bgBase { didSet { badge.layer.borderColor = surface.resolvedColor(with: traitCollection).cgColor } }

  init(size: Size) {
    self.size = size
    avatar = BotAvatarView(size: size.avatar, circular: true)
    stack = BotFaceStackView(size: size.avatar)
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    question.font = .systemFont(ofSize: size.mark, weight: .heavy)
    for view in [avatar, stack] as [UIView] {
      addSubview(view)
      NSLayoutConstraint.activate([
        view.centerXAnchor.constraint(equalTo: centerXAnchor), view.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
    }
    stack.isHidden = true
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size.ring), heightAnchor.constraint(equalToConstant: size.ring),
    ])
    ring.fillColor = nil
    ring.lineWidth = size.stroke
    ring.lineCap = .round
    ring.frame = CGRect(x: 0, y: 0, width: size.ring, height: size.ring)
    ring.path = UIBezierPath(ovalIn: ring.bounds.insetBy(dx: size.stroke / 2, dy: size.stroke / 2)).cgPath
    layer.addSublayer(ring)
    badge.layer.borderWidth = size.stroke
    glyph.contentMode = .center
    for view in [glyph, question] as [UIView] { badge.addSubview(view) }
    addSubview(badge)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: BotFaceView, _) in view.apply() }
    apply()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ bot: Bot, session: HostSession? = nil, face: BotRowFacts.Face) {
    avatar.isHidden = false
    stack.isHidden = true
    avatar.show(bot, session: session)
    set(face)
  }

  /// A room: its members' faces, overlapped.
  func show(_ members: [Bot], session: HostSession? = nil, face: BotRowFacts.Face) {
    avatar.isHidden = true
    stack.isHidden = false
    stack.show(members, session: session)
    set(face)
  }

  private func set(_ face: BotRowFacts.Face) {
    guard self.face != face else { return }
    self.face = face
    apply()
  }

  private func apply() {
    let resolved = { [traitCollection] (color: UIColor) in color.resolvedColor(with: traitCollection).cgColor }
    ring.isHidden = face != .ask && face != .working
    ring.strokeColor = resolved(face == .ask ? Palette.agentQuestion : AgentColor.working)
    ring.strokeEnd = face == .working ? 0.72 : 1
    spin()
    avatar.alpha = face == .asleep ? 0.45 : 1
    stack.alpha = avatar.alpha
    badge.isHidden = face == .idle || face == .working
    question.isHidden = face != .ask
    glyph.isHidden = face != .asleep && face != .limited
    switch face {
    case .ask: badge.backgroundColor = Palette.agentQuestion
    case .unread: badge.backgroundColor = AgentColor.done
    case .asleep:
      badge.backgroundColor = Palette.textMuted
      glyph.image = Lucide.moon.image(size: size.mark, strokeWidth: 3)
      glyph.tintColor = .white
    case .limited:
      badge.backgroundColor = surface
      glyph.image = Lucide.gauge.image(size: size.mark + 1, strokeWidth: 2.4)
      glyph.tintColor = Palette.statusAmber
    case .working, .idle: break
    }
    badge.layer.borderColor = resolved(surface)
    setNeedsLayout()
  }

  private func spin() {
    guard face == .working, window != nil, !UIAccessibility.isReduceMotionEnabled else { return ring.removeAllAnimations() }
    guard ring.animation(forKey: "spin") == nil else { return }
    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
    spin.byValue = CGFloat.pi * 2
    spin.duration = 1.2
    spin.repeatCount = .infinity
    spin.isRemovedOnCompletion = false
    ring.add(spin, forKey: "spin")
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    spin()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let side = face == .unread ? size.dot : size.badge
    let edge = size.ring - size.inset - size.badge / 2
    badge.bounds = CGRect(x: 0, y: 0, width: side, height: side)
    badge.center = CGPoint(x: edge, y: edge)
    badge.layer.cornerRadius = side / 2
    glyph.frame = badge.bounds
    question.frame = badge.bounds
  }
}

/// A room's members as overlapping round faces: two side by side on a diagonal, or three in a cluster.
final class BotFaceStackView: UIView {
  private let size: CGFloat
  private var faces: [UIView] = []
  private var shown: [Bot] = []

  init(size: CGFloat) {
    self.size = size
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size)])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ bots: [Bot], session: HostSession? = nil) {
    let next = Array(bots.prefix(3))
    guard next != shown || faces.isEmpty else { return }
    shown = next
    for face in faces { face.removeFromSuperview() }
    guard !next.isEmpty else {
      let glyph = LucideView(.users, size: size * 0.6, strokeWidth: 1.8, color: Palette.textSecondary)
      glyph.frame = CGRect(x: size * 0.2, y: size * 0.2, width: size * 0.6, height: size * 0.6)
      addSubview(glyph)
      faces = [glyph]
      return
    }
    let side = next.count == 1 ? size : next.count == 2 ? size * 0.66 : size * 0.56
    let far = size - side
    let origins: [CGPoint] = switch next.count {
    case 1: [.zero]
    case 2: [.zero, CGPoint(x: far, y: far)]
    default: [CGPoint(x: far / 2, y: 0), CGPoint(x: 0, y: far), CGPoint(x: far, y: far)]
    }
    faces = zip(next, origins).map { bot, origin in
      let view = BotAvatarView(size: side, circular: true)
      view.show(bot, session: session)
      addSubview(view)
      NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: origin.x),
        view.topAnchor.constraint(equalTo: topAnchor, constant: origin.y),
      ])
      return view
    }
  }
}
