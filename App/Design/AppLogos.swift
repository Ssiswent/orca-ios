import Observation
import UIKit
import WebKit

/// App logos by Composio's names for them. It serves SVG, which UIKit can't decode, so WebKit draws each one once
/// and the picture is kept on disk.
@MainActor
@Observable
final class AppLogos: NSObject, WKNavigationDelegate {
  static let shared = AppLogos()

  private var images: [String: UIImage] = [:]
  @ObservationIgnored private var asked: Set<String> = []
  @ObservationIgnored private var queue: [(slug: String, data: Data, type: String)] = []
  @ObservationIgnored private var drawing: String?
  @ObservationIgnored private var web: WKWebView?

  private static let side: CGFloat = 24
  private static let folder: URL = {
    let url = URL.cachesDirectory.appending(path: "app-logos", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }()

  /// The logo once it is here; reading it in `updateProperties` redraws when it lands.
  func image(_ slug: String) -> UIImage? {
    if slug == "github" || slug == "linear" { return ConnectorMark.logo(slug, size: 20) }
    if let image = images[slug] { return image }
    guard asked.insert(slug).inserted, slug.wholeMatch(of: /[A-Za-z0-9_\-]{1,80}/) != nil else { return nil }
    Task { await load(slug) }
    return nil
  }

  private func load(_ slug: String) async {
    let file = Self.folder.appending(path: slug + ".png")
    if let data = try? Data(contentsOf: file), let image = UIImage(data: data, scale: 3) {
      images[slug] = image
      return
    }
    guard let url = URL(string: "https://logos.composio.dev/api/\(slug)"), let (data, response) = try? await URLSession.shared.data(from: url),
      (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000
    else {
      asked.remove(slug)
      return
    }
    if let image = UIImage(data: data) {
      keep(image.preparingThumbnail(of: CGSize(width: Self.side * 3, height: Self.side * 3)) ?? image, slug)
      return
    }
    queue.append((slug, data, response.mimeType ?? "image/svg+xml"))
    drawNext()
  }

  private func drawNext() {
    guard drawing == nil, !queue.isEmpty else { return }
    let next = queue.removeFirst()
    drawing = next.slug
    let web = web ?? makeWebView()
    self.web = web
    // As an <img>, an SVG runs no script and loads nothing else.
    web.loadHTMLString(
      """
      <meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;background:transparent}\
      img{display:block;width:\(Int(Self.side))px;height:\(Int(Self.side))px;object-fit:contain}</style>\
      <img src="data:\(next.type);base64,\(next.data.base64EncodedString())">
      """, baseURL: nil)
  }

  private func makeWebView() -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side), configuration: configuration)
    web.isOpaque = false
    web.backgroundColor = .clear
    web.scrollView.backgroundColor = .clear
    web.navigationDelegate = self
    return web
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    webView.takeSnapshot(with: nil) { [weak self] image, _ in
      guard let self, let slug = self.drawing else { return }
      if let image { self.keep(image, slug) }
      self.finishDrawing()
    }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishDrawing() }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    web = nil
    finishDrawing()
  }

  private func finishDrawing() {
    drawing = nil
    // The web process goes once nothing waits on it.
    if queue.isEmpty { web = nil } else { drawNext() }
  }

  private func keep(_ image: UIImage, _ slug: String) {
    images[slug] = image
    if let data = image.pngData() { try? data.write(to: Self.folder.appending(path: slug + ".png")) }
  }
}
