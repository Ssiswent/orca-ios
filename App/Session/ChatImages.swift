import OrcaCore
import UIKit

/// Reads the images a chat's messages point at from the host, two at a time as the official chat does,
/// and keeps them for the session. One that didn't come can be asked for again. A `data:` or https picture is
/// read right here.
@MainActor
final class ChatImageLoader {
  private let api: HostAPI
  private let worktreeId: String
  private var images: [String: UIImage] = [:]
  private var failed: Set<String> = []
  private var waiting: [String: [CheckedContinuation<UIImage?, Never>]] = [:]
  private var queue: [String] = []
  private var running = 0
  /// Where a returned copy of a file is, for one the computer can't read.
  var savedCopy: ((String) -> String?)?
  /// Files showing their copy, looked for again once the connection is back.
  private var copies: Set<String> = []

  init(api: HostAPI, worktreeId: String) {
    self.api = api
    self.worktreeId = worktreeId
  }

  /// Images read once stay on the phone, so a chat opened again (or offline) shows them at once.
  private static let folder: URL = {
    let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("orca-chat-images", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }()

  private func diskURL(_ path: String) -> URL {
    let key = (worktreeId + "|" + path).utf8.reduce(into: UInt64(14_695_981_039_346_656_037)) { hash, byte in
      hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
    }
    return Self.folder.appendingPathComponent(String(key, radix: 16))
  }

  func cached(_ path: String) -> UIImage? {
    if let image = images[path] { return image }
    guard let data = try? Data(contentsOf: diskURL(path)), let image = UIImage(data: data) else { return nil }
    images[path] = image
    return image
  }

  /// An image this phone uploaded, kept under the path its message names.
  func remember(_ path: String, data: Data) {
    guard images[path] == nil, let image = UIImage(data: data) else { return }
    images[path] = image
    try? data.write(to: diskURL(path), options: .atomic)
    failed.remove(path)
  }

  /// Asks for what failed again: the connection is back.
  func retryFailed() {
    copies.forEach { images[$0] = nil }
    copies.removeAll()
    guard !failed.isEmpty else { return }
    failed.removeAll()
    NotificationCenter.default.post(name: Self.retried, object: self)
  }

  func hasFailed(_ path: String) -> Bool { failed.contains(path) }

  /// The next read of one that didn't come asks the host again.
  func forgetFailure(_ path: String) { failed.remove(path) }

  static let retried = Notification.Name("ChatImageLoader.retried")

  func image(_ path: String, again: Bool = false) async -> UIImage? {
    if let image = cached(path) { return image }
    if again { failed.remove(path) }
    if failed.contains(path) { return nil }
    return await withCheckedContinuation { continuation in
      if waiting[path] == nil {
        waiting[path] = []
        queue.append(path)
      }
      waiting[path]?.append(continuation)
      pump()
    }
  }

  private func pump() {
    while running < 2, !queue.isEmpty {
      let path = queue.removeFirst()
      running += 1
      Task {
        let data = await read(path)
        var image = data.flatMap { UIImage(data: $0) }
        if let data, image != nil { try? data.write(to: diskURL(path), options: .atomic) }
        if image == nil, let copy = savedCopy?(path) {
          image = await read(copy).flatMap { UIImage(data: $0) }
          if image != nil { copies.insert(path) }
        }
        if let image { images[path] = image } else { failed.insert(path) }
        running -= 1
        waiting.removeValue(forKey: path)?.forEach { $0.resume(returning: image) }
        pump()
      }
    }
  }
}

extension ChatImageLoader {
  private static let web: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.timeoutIntervalForRequest = 15
    return URLSession(configuration: configuration)
  }()

  private func read(_ path: String) async -> Data? {
    if path.hasPrefix("data:") {
      guard let comma = path.firstIndex(of: ",") else { return nil }
      let words = String(path[path.index(after: comma)...])
      return path[..<comma].hasSuffix(";base64") ? Data(base64Encoded: words) : words.removingPercentEncoding.map { Data($0.utf8) }
    }
    if path.hasPrefix("https://"), let url = URL(string: path) {
      guard let (data, reply) = try? await Self.web.data(from: url), (reply as? HTTPURLResponse)?.statusCode == 200, data.count <= 20 << 20
      else { return nil }
      return data
    }
    return try? await api.readChatImage(worktreeId: worktreeId, path: path)
  }
}

/// One picture, cropped to fill: empty while it first loads, its name and why when it didn't come, which a tap asks
/// for again (MobileNativeChatImageAttachment.tsx).
final class ChatImageThumb: UIControl {
  private let picture = UIImageView()
  private let icon = LucideView(.image, size: 15, strokeWidth: 2, color: Palette.textMuted)
  private let name = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 1)
  private let words = TextLabel(size: 12, color: Palette.textMuted, lines: 2)
  private lazy var note = UIStackView(arrangedSubviews: [icon, name, words])
  private var load: ((Bool) async -> UIImage?)?
  private var task: Task<Void, Never>?
  private var isBroken = false
  var onOpen: (() -> Void)?

  init(label: String) {
    super.init(frame: .zero)
    backgroundColor = Palette.bgRaised
    layer.cornerRadius = Radius.surface
    layer.cornerCurve = .continuous
    layer.borderWidth = 1 / UIScreen.main.scale
    layer.borderColor = Palette.borderSubtle.cgColor
    clipsToBounds = true
    picture.contentMode = .scaleAspectFill
    picture.accessibilityIgnoresInvertColors = true
    name.text = label
    note.axis = .vertical
    note.alignment = .center
    note.spacing = 4
    note.isHidden = true
    note.isUserInteractionEnabled = false
    words.textAlignment = .center
    for view in [picture, note] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      picture.topAnchor.constraint(equalTo: topAnchor), picture.bottomAnchor.constraint(equalTo: bottomAnchor),
      picture.leadingAnchor.constraint(equalTo: leadingAnchor), picture.trailingAnchor.constraint(equalTo: trailingAnchor),
      note.centerYAnchor.constraint(equalTo: centerYAnchor),
      note.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.sm),
      note.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Spacing.sm),
    ])
    isAccessibilityElement = true
    accessibilityTraits = [.image, .button]
    accessibilityLabel = label
    accessibilityHint = String(localized: "chat.nativeChatProse.openImageHint", defaultValue: "Opens the image full size")
    addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if self.isBroken { self.read(again: true) } else { self.onOpen?() }
      }, for: .touchUpInside)
    NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: ChatImageLoader.retried, object: nil)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatImageThumb, _) in
      view.layer.borderColor = Palette.borderSubtle.resolvedColor(with: view.traitCollection).cgColor
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { task?.cancel() }

  func show(_ image: UIImage?) {
    picture.image = image
    isBroken = image == nil
    note.isHidden = image != nil
    words.text = String(localized: "chat.nativeChatProse.imageRetry", defaultValue: "Couldn't load image · Tap to retry")
    accessibilityValue = image == nil ? words.text : nil
  }

  func read(_ load: @escaping (_ again: Bool) async -> UIImage?) {
    self.load = load
    read(again: false)
  }

  private func read(again: Bool) {
    guard let load else { return }
    isBroken = false
    note.isHidden = !again
    words.text = String(localized: "chat.nativeChatProse.imageLoading", defaultValue: "Loading image…")
    task?.cancel()
    task = Task { [weak self] in
      let image = await load(again)
      guard !Task.isCancelled else { return }
      self?.show(image)
    }
  }

  @objc private func cameBack() {
    if isBroken { read(again: true) }
  }
}

/// A message's images (imageThumb in mobile-native-chat-message-styles.ts): 200 × 150 on the raised fill
/// with a hairline edge, one under another, filled and cropped so no bars show; the viewer shows the
/// whole picture. Tapping one opens it.
final class ChatImageStack: UIStackView {
  var onOpen: ((Int) -> Void)?

  init() {
    super.init(frame: .zero)
    axis = .vertical
    alignment = .leading
    spacing = Spacing.sm
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Each image is on the phone already (a send in flight) or read from the host as it shows.
  func show(_ images: [ImageViewerController.Source]) {
    arrangedSubviews.forEach { $0.removeFromSuperview() }
    isHidden = images.isEmpty
    for (index, source) in images.enumerated() {
      let thumb = ChatImageThumb(label: String(localized: "chat.nativeChatProse.attachedImage", defaultValue: "Attached image"))
      thumb.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        thumb.widthAnchor.constraint(equalToConstant: 200), thumb.heightAnchor.constraint(equalToConstant: 150),
      ])
      thumb.onOpen = { [weak self] in self?.onOpen?(index) }
      addArrangedSubview(thumb)
      switch source {
      case .image(let image): thumb.show(image)
      case .load(let load): thumb.read(load)
      }
    }
  }
}

/// What a run's reads showed the agent: its images under the run's line, on the turn's thread.
final class ViewedImagesView: UIView {
  let stack = ChatImageStack()
  private var rails: TimelineRails?

  init() {
    super.init(frame: .zero)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 23),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.lg),
    ])
    rails = TimelineRails(in: self, iconSize: 0, centeredOn: centerYAnchor)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The thread runs straight through: images sit between activity rows.
  func connect(up: Bool, down: Bool) { rails?.show(up: up, down: down) }
}
