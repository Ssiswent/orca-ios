import UIKit
import WebKit

/// A page or drawing from a workspace, shown as it renders: scripts stay off, and a tapped link leaves the app.
final class FileWebView: WKWebView, WKNavigationDelegate {
  init() {
    let configuration = WKWebViewConfiguration()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.websiteDataStore = .nonPersistent()
    configuration.dataDetectorTypes = []
    super.init(frame: .zero, configuration: configuration)
    navigationDelegate = self
    allowsLinkPreview = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func showPage(_ html: String) { loadHTMLString(html, baseURL: nil) }

  /// As a picture, which runs nothing and scales to the page.
  func showDrawing(_ svg: String) {
    isOpaque = false
    backgroundColor = Palette.bgBase
    let data = Data(svg.utf8).base64EncodedString()
    loadHTMLString(
      """
      <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=8">
      <style>html,body{margin:0;height:100%;background:transparent}body{display:flex;align-items:center;justify-content:center}
      img{width:92%;height:92%;object-fit:contain}</style>
      <img src="data:image/svg+xml;base64,\(data)">
      """, baseURL: nil)
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url, url.scheme != "about" else { return .allow }
    if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
      await UIApplication.shared.open(url)
    }
    return .cancel
  }
}
