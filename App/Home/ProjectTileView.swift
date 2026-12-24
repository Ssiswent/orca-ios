import OrcaCore
import UIKit

/// A project's mark at avatar size, on the tile shape of a bot's picture (activity/MobileProjectTile.tsx).
final class ProjectTileView: UIView {
  private let letters = TextLabel(size: 14, weight: .semibold, alignment: .center)
  private let picture = UIImageView()
  private let size: CGFloat

  init(size: CGFloat) {
    self.size = size
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    layer.cornerRadius = size / 4
    clipsToBounds = true
    picture.translatesAutoresizingMaskIntoConstraints = false
    addSubview(picture)
    addSubview(letters)
    picture.pin(to: self)
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size),
      letters.centerXAnchor.constraint(equalTo: centerXAnchor), letters.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ mark: ProjectMark) {
    let color = UIColor(hex: UInt32(mark.color.dropFirst(), radix: 16) ?? 0x737373)
    let foreground = Self.legible(color)
    backgroundColor = color.withAlphaComponent(0.2)
    letters.isHidden = true
    picture.isHidden = true
    picture.contentMode = .center
    picture.tintColor = foreground
    switch mark.icon {
    case .letters(let text), .emoji(let text):
      letters.isHidden = false
      letters.font = .systemFont(ofSize: (size * 0.44).rounded(), weight: .semibold)
      letters.textColor = foreground
      letters.text = text
    case .image(let source):
      picture.isHidden = false
      // Pictures a desktop keeps come inline; one it only links to isn't fetched from here.
      if let image = Self.image(source) {
        picture.image = image
        picture.contentMode = .scaleAspectFill
        backgroundColor = Palette.bgRaised
      } else {
        picture.image = glyph(.folder)
      }
    case .glyph(let name):
      picture.isHidden = false
      picture.image = glyph(Self.glyphs[name] ?? .folder)
    }
  }

  private func glyph(_ icon: Lucide) -> UIImage { icon.image(size: (size * 0.55).rounded(), strokeWidth: 2) }

  private static func image(_ source: String) -> UIImage? {
    guard source.hasPrefix("data:"), let comma = source.firstIndex(of: ","), source[..<comma].hasSuffix(";base64") else { return nil }
    return Data(base64Encoded: String(source[source.index(after: comma)...])).flatMap(UIImage.init(data:))
  }

  /// The colour moved toward the text colour until it reads on its own tint.
  private static func legible(_ color: UIColor) -> UIColor {
    func shifted(toward target: CGFloat) -> UIColor {
      var (r, g, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
      color.getRed(&r, green: &g, blue: &b, alpha: nil)
      func move(_ value: CGFloat) -> CGFloat { value + (target - value) * 0.6 }
      return UIColor(red: move(r), green: move(g), blue: move(b), alpha: 1)
    }
    return UIColor(light: shifted(toward: 0), dark: shifted(toward: 1))
  }

  /// The glyphs a desktop's icon picker offers.
  private static let glyphs: [String: Lucide] = [
    "Folder": .folder, "Code2": .code2, "SquareTerminal": .squareTerminal, "Bot": .bot, "Package": .package, "Database": .database, "Globe": .globe,
    "Server": .server, "Layers": .layers, "Box": .box, "Braces": .braces, "Briefcase": .briefcase, "Building2": .building2,
    "Cpu": .cpu, "Gauge": .gauge, "Palette": .palette, "Rocket": .rocket, "Shapes": .shapes, "Sparkles": .sparkles, "Wrench": .wrench,
  ]
}
