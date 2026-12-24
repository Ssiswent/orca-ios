import OrcaCore
import UIKit

/// The pictures a tab shows in place of an icon (session/tabs/MobileSessionTabMark.tsx): a bot's face on its Home
/// chat and a page's own icon on a browser tab.
@MainActor
final class TabMarks {
  private static let side: CGFloat = 18
  /// Pages' icons, shared by every workspace; a failed one is not asked for again until the app restarts.
  private static let icons = NSCache<NSString, UIImage>()
  private static var failed: Set<String> = []

  private var loading: Set<String> = []
  private var face: (bot: Bot, uploaded: Bool, image: UIImage)?
  /// A picture arrived.
  var onLoad: (() -> Void)?

  func image(for tab: SessionTab) -> UIImage? {
    guard let address = tab.browser?.faviconUrl, !Self.failed.contains(address) else { return nil }
    if let icon = Self.icons.object(forKey: address as NSString) { return icon }
    load(address)
    return nil
  }

  func image(for bot: Bot, session: HostSession) -> UIImage {
    let key = bot.avatar.flatMap { avatar in
      avatar.count > 2 && bot.mascotId == nil ? BotPictures.Key(hostId: session.host.id, botId: bot.id, avatar: avatar) : nil
    }
    let uploaded = key.flatMap(BotPictures.shared.picture) != nil
    if let face, face.bot == bot, face.uploaded == uploaded { return face.image }
    if let key, !uploaded, loading.insert(key.avatar).inserted {
      Task { [weak self] in
        if await BotPictures.shared.read(key, api: session.api) != nil { self?.onLoad?() }
      }
    }
    let image = BotAvatarView.picture(of: bot, size: Self.side, session: session)
    face = (bot, uploaded, image)
    return image
  }

  private func load(_ address: String) {
    guard loading.insert(address).inserted, let url = URL(string: address) else { return }
    Task { [weak self] in
      let data = try? await URLSession.shared.data(from: url).0
      if let picture = data.flatMap(UIImage.init), picture.size.width > 0, picture.size.height > 0 {
        let box = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        let scale = min(Self.side / picture.size.width, Self.side / picture.size.height)
        let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
        let icon = UIGraphicsImageRenderer(bounds: box).image { _ in
          picture.draw(in: CGRect(origin: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), size: size))
        }
        Self.icons.setObject(icon.withRenderingMode(.alwaysOriginal), forKey: address as NSString)
      } else {
        Self.failed.insert(address)
      }
      guard let self else { return }
      self.loading.remove(address)
      if !Self.failed.contains(address) { self.onLoad?() }
    }
  }
}
