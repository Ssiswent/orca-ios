import OrcaCore
import UIKit
import WebKit

/// Reads the pages an agent wrote for its replies, kept for the session so one already seen shows at once.
@MainActor
final class ChatVisualLoader {
  struct Page: Equatable {
    var html: String
    var revision: String
  }

  let api: HostAPI
  let sessionId: String
  private var pages: [String: Page] = [:]
  /// Oldest first, so memory stays bounded.
  private var order: [String] = []
  private var reading: [String: Task<Page?, Never>] = [:]

  init(api: HostAPI, sessionId: String) {
    self.api = api
    self.sessionId = sessionId
  }

  func cached(_ file: String) -> Page? { pages[file] }

  /// The page as the host has it now; nil when there is none to show.
  func read(_ file: String) async -> Page? {
    if let task = reading[file] { return await task.value }
    let task = Task { [api, sessionId] () -> Page? in
      let known = pages[file]
      do {
        switch try await api.readVisual(sessionId: sessionId, file: file, knownRevision: known?.revision) {
        case .page(let html, let revision):
          let page = Page(html: html, revision: revision)
          keep(page, as: file)
          return page
        case .unchanged: return known
        case .refused:
          pages[file] = nil
          return nil
        }
      } catch {
        // No answer says nothing about the file: what was there still is.
        return known
      }
    }
    reading[file] = task
    let page = await task.value
    reading[file] = nil
    return page
  }

  private func keep(_ page: Page, as file: String) {
    pages[file] = page
    order.removeAll { $0 == file }
    order.append(file)
    while order.count > 16 { pages[order.removeFirst()] = nil }
  }
}

/// The document around an agent's page (native-chat-visual-shell.ts, native-chat-visual-csp.ts): the app's colours as
/// the desktop names them, and a policy that lets it draw but never reach out.
enum ChatVisualDocument {
  /// A page that names the computer's own pictures runs no script and loads nothing else, so it can't send them out.
  static func namesLocalImages(_ html: String) -> Bool {
    html.matches(of: /(?i)(?:src|srcset|href|poster|background)\s*=\s*["']?\s*([^"'\s>]+)|url\(\s*["']?([^"')]+)/).contains { match in
      let value = String(match.1 ?? match.2 ?? "")
      guard value.contains(/(?i)\.(png|jpe?g|gif|webp|avif|bmp|svg)([?#].*)?$/) else { return false }
      return value.lowercased().hasPrefix("file:") || !value.contains(":") && !value.hasPrefix("//")
    }
  }

  static func build(_ page: String, local: Bool, traits: UITraitCollection) -> String {
    let cdn = "https://cdn.jsdelivr.net https://unpkg.com https://cdnjs.cloudflare.com https://esm.sh https://fonts.googleapis.com https://fonts.gstatic.com"
    let media = local ? "data: blob: \(ChatVisualView.scheme):" : "data: blob: \(cdn)"
    let policy = [
      "default-src 'none'", local ? "script-src 'none'" : "script-src 'unsafe-inline' data: blob: \(cdn)",
      "style-src 'unsafe-inline' data: blob:" + (local ? "" : " \(cdn)"), "font-src \(media)", "img-src \(media)",
      "connect-src 'none'", "frame-src 'none'", "child-src 'none'", "worker-src 'none'", "object-src 'none'", "media-src 'none'",
      "manifest-src 'none'", "form-action 'none'", "base-uri 'none'",
    ].joined(separator: "; ")
    // The scheme handler answers for the host's files, which only spells paths.
    let body = local ? page.replacing(/(?i)file:\/\/(?=\/|[a-z]:)/, with: "") : page
    let dark = traits.userInterfaceStyle == .dark
    return """
      <!doctype html>
      <html class="\(dark ? "dark" : "light")">
      <head>
      <meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="\(policy)">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <style id="orca-visual-theme">\(theme(traits))</style>
      <style>html{background:var(--background);color:var(--foreground);font-family:var(--font-sans);font-size:14px;line-height:1.5}body{margin:0}code,pre,kbd,samp{font-family:var(--font-mono)}</style>
      </head>
      \(body)
      """
  }

  static func theme(_ traits: UITraitCollection) -> String {
    let dark = traits.userInterfaceStyle == .dark
    let colors: [(String, UIColor)] = [
      ("background", Palette.bgBase), ("foreground", Palette.textPrimary), ("card", Palette.bgPanel), ("card-foreground", Palette.textPrimary),
      ("popover", Palette.bgRaised), ("popover-foreground", Palette.textPrimary), ("primary", Palette.surfaceBright),
      ("primary-foreground", Palette.bgBase), ("secondary", Palette.bgRaised), ("secondary-foreground", Palette.textPrimary),
      ("muted", Palette.bgRaised), ("muted-foreground", Palette.textSecondary), ("accent", Palette.bgRaised),
      ("accent-foreground", Palette.textPrimary), ("destructive", Palette.statusRed), ("destructive-foreground", Palette.onStatusRed),
      ("border", Palette.borderSubtle), ("input", Palette.borderSubtle), ("ring", Palette.textMuted),
    ]
    // On black the darker blues of the desktop's series can't be told from the ground.
    let charts = dark ? ["#8ec5ff", "#2b7fff", "#4d84ff", "#6f94f5", "#8ea3ea"] : ["#8ec5ff", "#2b7fff", "#155dfc", "#1447e6", "#193cb8"]
    var css = ":root{color-scheme:\(dark ? "dark" : "light");"
    for (name, color) in colors { css += "--\(name):\(color.css(traits));" }
    for (index, color) in charts.enumerated() { css += "--chart-\(index + 1):\(color);" }
    css += "--radius:\(Int(Radius.surface))px;--font-sans:-apple-system,system-ui,sans-serif;--font-mono:Menlo,monospace}"
    if dark {
      // Diagram lines borrow the border's token, which is too faint for a line on its own.
      css += "svg :is(.lifeline,.actor-line,.connector,[marker-start],[marker-end])[stroke*=\"--border\"]{stroke:\(Palette.textMuted.css(traits))}"
    }
    return css
  }
}

extension UIColor {
  func css(_ traits: UITraitCollection) -> String {
    var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
    resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return "rgba(\(Int(red * 255 + 0.5)),\(Int(green * 255 + 0.5)),\(Int(blue * 255 + 0.5)),\((alpha * 1000).rounded() / 1000))"
  }
}

/// An agent's page, sealed: it draws and runs its own script, scrolls inside itself, and opens links through the chat.
final class ChatVisualView: UIView, WKNavigationDelegate, WKURLSchemeHandler {
  nonisolated static let scheme = "orca-visual"
  /// Pages sit one folder down, so a path from the root and one beside the page stay apart.
  private static let home = "\(scheme)://page/.beside/index.html"

  var onOpenURL: ((URL) -> Void)?
  var onFailed: (() -> Void)?
  private let loader: ChatVisualLoader
  private var web: WKWebView?
  private var page: ChatVisualLoader.Page?
  private var local = false
  private var stopped = Set<ObjectIdentifier>()

  init(loader: ChatVisualLoader) {
    self.loader = loader
    super.init(frame: .zero)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatVisualView, _) in
      // Restyled in place: a page keeps what the reader did in it.
      let css = ChatVisualDocument.theme(view.traitCollection)
      let dark = view.traitCollection.userInterfaceStyle == .dark
      Task {
        _ = try? await view.web?.callAsyncJavaScript(
          "document.getElementById('orca-visual-theme').textContent = css; document.documentElement.classList.toggle('dark', dark)",
          arguments: ["css": css, "dark": dark], contentWorld: .defaultClient)
      }
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ page: ChatVisualLoader.Page) {
    guard page != self.page else { return }
    self.page = page
    local = ChatVisualDocument.namesLocalImages(page.html)
    let web = web ?? make()
    web.load(URLRequest(url: URL(string: Self.home)!))
  }

  private func make() -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.setURLSchemeHandler(self, forURLScheme: Self.scheme)
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: """
          for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
            try { Object.defineProperty(window, name, { value: undefined, writable: false, configurable: false }) } catch (_) {}
          }
          """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    let web = WKWebView(frame: bounds, configuration: configuration)
    web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    web.isOpaque = false
    web.backgroundColor = .clear
    web.scrollView.backgroundColor = .clear
    web.scrollView.alwaysBounceVertical = false
    web.navigationDelegate = self
    web.allowsLinkPreview = false
    addSubview(web)
    self.web = web
    return web
  }

  // MARK: Navigation

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }
    if url.scheme == Self.scheme { return url.absoluteString.hasPrefix(Self.home) ? .allow : .cancel }
    if action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { onOpenURL?(url) }
    return .cancel
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailed?() }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    if (error as? URLError)?.code != .cancelled { onFailed?() }
  }

  // MARK: What the page asks for

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url else { return }
    let key = ObjectIdentifier(task)
    stopped.remove(key)
    func answer(_ data: Data, _ type: String) {
      guard !stopped.contains(key) else { return }
      task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: type == "text/html" ? "utf-8" : nil))
      task.didReceive(data)
      task.didFinish()
    }
    if url.absoluteString.hasPrefix(Self.home), let page {
      return answer(Data(ChatVisualDocument.build(page.html, local: local, traits: traitCollection).utf8), "text/html")
    }
    // Only a page that can't send a picture anywhere may read one.
    guard local else { return answer(Data(), "image/png") }
    var path = url.path(percentEncoded: false)
    if path.hasPrefix("/.beside/") { path = String(path.dropFirst("/.beside/".count)) }
    Task { [loader] in
      let read = try? await loader.api.readVisualImage(sessionId: loader.sessionId, source: path)
      switch read {
      case .image(let data, let type): answer(data, type)
      case .failed(let reason): answer(Self.placeholder(path, reason), "image/svg+xml")
      case nil: answer(Self.placeholder(path, "unavailable"), "image/svg+xml")
      }
    }
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }

  /// Stands in for a picture that can't show, naming it and why.
  private static func placeholder(_ path: String, _ reason: String) -> Data {
    let words =
      switch reason {
      case "not_found": String(localized: "chat.nativeChatVisual.imageNotFound", defaultValue: "Image not found")
      case "not_an_image": String(localized: "chat.nativeChatVisual.imageNotAnImage", defaultValue: "Not an image file")
      case "too_large": String(localized: "chat.nativeChatVisual.imageTooLarge", defaultValue: "Image too large")
      default: String(localized: "chat.nativeChatVisual.imageUnavailable", defaultValue: "Image unavailable")
      }
    func escaped(_ text: String) -> String {
      text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    var name = (path as NSString).lastPathComponent
    if name.count > 40 { name = "\(name.prefix(18))…\(name.suffix(18))" }
    return Data(
      """
      <svg xmlns="http://www.w3.org/2000/svg" width="320" height="120" viewBox="0 0 320 120" font-family="-apple-system,sans-serif" font-size="13"><rect x="0.5" y="0.5" width="319" height="119" rx="8" fill="#8881" stroke="#8888" stroke-dasharray="4 3"/><text x="160" y="56" text-anchor="middle" fill="#888" font-weight="600">\(escaped(words))</text><text x="160" y="78" text-anchor="middle" fill="#888">\(escaped(name))</text></svg>
      """.utf8)
  }
}

/// A Mermaid drawing, by pele (which the official app draws with) in a page that can reach nothing.
final class MermaidView: UIView, WKNavigationDelegate {
  /// Drawn sizes by source, so a row knows its height before its picture is back.
  static var sizes: [String: CGSize] = [:]
  /// Sources pele can't draw; they read as code.
  static var failed: Set<String> = []

  var onDrawn: (() -> Void)?
  private let source: String
  private let zooms: Bool
  private var web: WKWebView?

  init(source: String, zooms: Bool = false) {
    self.source = source
    self.zooms = zooms
    super.init(frame: .zero)
    isAccessibilityElement = true
    accessibilityTraits = .image
    accessibilityLabel = String(localized: "components.mermaidDiagram.label", defaultValue: "Mermaid diagram")
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: MermaidView, _) in
      view.web?.evaluateJavaScript("document.getElementById('theme').textContent = '\(view.css)'")
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static let library = Bundle.main.url(forResource: "pele.global", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }

  private var css: String {
    let traits = traitCollection
    let colors: [(String, UIColor)] = [
      ("bg", Palette.bgRaised), ("fg", Palette.textPrimary), ("muted", Palette.textMuted), ("line", Palette.textSecondary),
      ("surface", Palette.bgBase), ("surface-alt", Palette.bgPanel), ("border", Palette.textMuted), ("accent", Palette.accentBlue),
      ("critical", Palette.statusRed),
    ]
    return ":root{" + colors.map { "--pele-\($0):\($1.css(traits))" }.joined(separator: ";") + "}"
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, web == nil else { return }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: bounds, configuration: configuration)
    web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    web.isOpaque = false
    web.backgroundColor = .clear
    web.scrollView.backgroundColor = .clear
    web.isUserInteractionEnabled = zooms
    web.scrollView.isScrollEnabled = zooms
    web.navigationDelegate = self
    addSubview(web)
    self.web = web
    let scale = zooms ? "initial-scale=1, minimum-scale=0.2, maximum-scale=8" : "initial-scale=1"
    web.loadHTMLString(
      """
      <!doctype html><html><head><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
      <meta name="viewport" content="width=device-width, \(scale)">
      <style id="theme">\(css)</style>
      <style>html,body{margin:0;background:transparent;-webkit-text-size-adjust:none}\(zooms ? "body{min-height:100vh;display:flex;align-items:center;justify-content:center}" : "svg{display:block;margin:0 auto;max-width:100%;height:auto}")</style>
      </head><body></body></html>
      """, baseURL: nil)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard let library = Self.library else { return }
    Task {
      // Run in the app's own script world: the page's policy allows no script, so nothing in a label can run.
      let result = try? await webView.callAsyncJavaScript(
        """
        \(library)
        const drawn = pele.render(source, {
          fontFamily: "-apple-system, system-ui, sans-serif", fontFamilyMono: "ui-monospace, Menlo, monospace",
          maxEdges: 500, limit: 100000, images: false, idPrefix: 'orca-mermaid'
        })
        document.body.innerHTML = drawn.svg
        return [drawn.width, drawn.height]
        """, arguments: ["source": source], contentWorld: .defaultClient) as? [Double]
      let changed: Bool
      if let result, result.count == 2, result[0] > 0 {
        let size = CGSize(width: result[0], height: result[1])
        changed = Self.sizes[source] != size
        Self.sizes[source] = size
      } else {
        changed = Self.failed.insert(source).inserted
      }
      if changed { onDrawn?() }
    }
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    action.navigationType == .other ? .allow : .cancel
  }
}

/// A page or a drawing on its own, for a closer look.
final class ChatVisualController: UIViewController {
  private let content: UIView
  private let inset: CGFloat

  init(title: String, content: UIView, inset: CGFloat = Spacing.lg) {
    self.content = content
    self.inset = inset
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    content.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(content)
    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: inset),
      content.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -inset),
    ])
  }

  func fullScreen() -> UIViewController {
    let navigation = UINavigationController(rootViewController: self)
    navigation.modalPresentationStyle = .fullScreen
    return navigation
  }
}
