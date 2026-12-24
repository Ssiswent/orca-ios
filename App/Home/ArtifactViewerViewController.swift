import OrcaCore
import UIKit
import WebKit

/// One published page in a web view that keeps nothing and goes nowhere else (artifacts/ArtifactViewer.tsx).
final class ArtifactViewerViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, DetailPage {
  private enum State { case loading, ready, failed }

  private let artifact: PublishedArtifact
  private let address: URL
  private lazy var web: WKWebView = {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let web = WKWebView(frame: .zero, configuration: configuration)
    web.navigationDelegate = self
    web.uiDelegate = self
    web.isOpaque = false
    web.backgroundColor = Palette.bgBase
    return web
  }()
  private var state = State.loading { didSet { showState() } }
  /// The page is in a frame of another site, which hides its width: a dashboard gets a desktop's first.
  private var isWide: Bool
  private var timeout: Task<Void, Never>?
  private lazy var layoutButton = UIBarButtonItem(
    primaryAction: UIAction { [weak self] _ in
      guard let self else { return }
      self.isWide.toggle()
      self.applyWidth()
      self.showState()
    })

  init(artifact: PublishedArtifact) {
    self.artifact = artifact
    address = artifact.shareURL.appending(queryItems: [URLQueryItem(name: "embed", value: "1")])
    isWide = artifact.isHTML
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.title = artifact.title
    navigationItem.subtitle = address.host()
    let browser = UIBarButtonItem(
      image: Lucide.externalLink.image(size: 19, strokeWidth: 2), primaryAction: UIAction { [weak self] _ in self?.openInBrowser() })
    browser.accessibilityLabel = Self.browserTitle
    navigationItem.rightBarButtonItems = [browser, layoutButton]
    view.addSubview(web)
    web.pin(to: view)
    load()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent else { return }
    timeout?.cancel()
    web.stopLoading()
  }

  private static var browserTitle: String { String(localized: "artifacts.browser", defaultValue: "Open in browser") }

  private func load() {
    state = .loading
    timeout?.cancel()
    timeout = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(20))) != nil, let self, self.state == .loading else { return }
      self.web.stopLoading()
      self.state = .failed
    }
    web.load(URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData))
  }

  private func showState() {
    layoutButton.image = (isWide ? Lucide.smartphone : .monitor).image(size: 19, strokeWidth: 2)
    layoutButton.accessibilityLabel = isWide
      ? String(localized: "artifacts.phone", defaultValue: "Use phone layout")
      : String(localized: "artifacts.desktop", defaultValue: "Use desktop layout")
    layoutButton.isEnabled = state == .ready
    web.isHidden = state != .ready
    switch state {
    case .ready: contentUnavailableConfiguration = nil
    case .loading:
      var loading = UIContentUnavailableConfiguration.loading()
      loading.text = String(localized: "artifacts.previewLoading", defaultValue: "Opening artifact…")
      contentUnavailableConfiguration = loading
    case .failed:
      var failed = UIContentUnavailableConfiguration.empty()
      failed.text = String(localized: "artifacts.previewError", defaultValue: "Preview unavailable")
      failed.secondaryText = String(
        localized: "artifacts.previewHint", defaultValue: "Check your connection or open the link in your browser.")
      failed.button = .gray()
      failed.button.title = String(localized: "artifacts.retry", defaultValue: "Try again")
      failed.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
      failed.secondaryButton = .plain()
      failed.secondaryButton.title = Self.browserTitle
      failed.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in self?.openInBrowser() }
      contentUnavailableConfiguration = failed
    }
  }

  /// Resizes the live page, so its forms and charts keep their state.
  private func applyWidth() {
    let viewport = isWide ? "width=1280" : "width=device-width, initial-scale=1"
    web.evaluateJavaScript(
      """
      (function(){
        const tag = document.querySelector('meta[name="viewport"]');
        if (!tag || !document.querySelector('iframe')) return;
        tag.content = '\(viewport), maximum-scale=5, user-scalable=yes';
      })();
      """)
  }

  private func openInBrowser() {
    UIApplication.shared.open(artifact.shareURL) { [weak self] opened in
      guard !opened else { return }
      let alert = UIAlertController(
        title: String(localized: "artifacts.openError", defaultValue: "Couldn’t open the link"), message: nil, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
      self?.present(alert, animated: true)
    }
  }

  // MARK: Web view

  private func isPage(_ url: URL?) -> Bool {
    url?.absoluteString.split(separator: "#").first == address.absoluteString[...]
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    // No target frame is a new window, which stays closed.
    guard let frame = action.targetFrame else { return .cancel }
    return !frame.isMainFrame || isPage(action.request.url) ? .allow : .cancel
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
    if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
      state = .failed
      return .cancel
    }
    return .allow
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? { nil }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard state != .failed else { return }
    timeout?.cancel()
    applyWidth()
    state = .ready
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

  private func failed(_ error: Error) {
    // A link out of the page that was refused isn't the page failing.
    guard (error as NSError).code != NSURLErrorCancelled, state == .loading else { return }
    state = .failed
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { state = .failed }
}
