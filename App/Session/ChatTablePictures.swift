import MarkdownParser
import MarkdownView
import OrcaCore
import UIKit

/// The pictures in an answer's tables, drawn inside their cells (mobile-markdown-table.tsx). MarkdownView draws a
/// cell's words, and its formulas from images; a picture goes in as one of those, linked so a tap reaches it.
@MainActor
enum ChatTablePictures {
  enum State: Hashable {
    /// On the web, waiting for the reader to ask.
    case gated
    case loading
    case failed
    case shown(ObjectIdentifier)
  }

  static func state(_ source: String, _ services: AnswerServices) -> State {
    if AnswerPicture.isGated(source), !AnswerServices.approved.contains(source) { return .gated }
    if let image = services.images?.cached(source) { return .shown(ObjectIdentifier(image)) }
    return services.images?.hasFailed(source) == false ? .loading : .failed
  }

  /// `services` nil shows a picture as a link to it.
  static func content(_ markdown: String, theme: MarkdownTheme, streaming: Bool, services: AnswerServices?) -> MarkdownContent {
    let parsed = MarkdownParser().parse(markdown, isStreaming: streaming)
    var rendered = parsed.renderedContent(theme: theme)
    let blocks = parsed.document.rewrite { (block: MarkdownBlockNode) -> [MarkdownBlockNode] in
      guard case .table(let alignments, let rows) = block else { return [block] }
      let drawn = rows.map { row in
        RawTableRow(cells: row.cells.map { RawTableCell(content: cell($0.content, services, &rendered)) })
      }
      return [.table(columnAlignments: alignments, rows: drawn)]
    }
    let plain = blocks.rewrite { (inline: MarkdownInlineNode) -> [MarkdownInlineNode] in
      guard case .image(let source, let children) = inline else { return [inline] }
      return [link(source, children)]
    }
    return MarkdownContent(blocks: plain, rendered: rendered, highlightMaps: parsed.highlightMaps(theme: theme))
  }

  /// A cell with each picture on a line of its own.
  private static func cell(
    _ content: [MarkdownInlineNode], _ services: AnswerServices?, _ rendered: inout RenderedTextContent.Map
  ) -> [MarkdownInlineNode] {
    guard let services else { return content }
    var out: [MarkdownInlineNode] = []
    var afterPicture = false
    for (index, node) in content.enumerated() {
      guard case .image(let written, let children) = node, let source = AnswerSegment.drawable(written) else {
        var node = node
        if afterPicture {
          if case .softBreak = node { continue }
          if case .text(let words) = node {
            let rest = words.drop(while: \.isWhitespace)
            if rest.isEmpty { continue }
            node = .text(String(rest))
          }
          out.append(.lineBreak)
        }
        afterPicture = false
        out.append(node)
        continue
      }
      if case .softBreak = out.last { out.removeLast() }
      if !out.isEmpty { out.append(.lineBreak) }
      let image = AnswerSegment.Image(source: source, alt: words(children))
      let state = state(source, services)
      let key = "orca-picture:\(index):\(state.hashValue):\(source)"
      rendered[key] = RenderedTextContent(image: picture(image, state, services), text: AnswerPicture.label(image))
      out.append(.link(destination: source, children: [.math(content: AnswerPicture.label(image), replacementIdentifier: key)]))
      afterPicture = true
    }
    return out
  }

  private static func link(_ source: String, _ children: [MarkdownInlineNode]) -> MarkdownInlineNode {
    if source.lowercased().hasPrefix("data:") {
      return .text(AnswerPicture.label(.init(source: "", alt: words(children))))
    }
    let named = !words(children).trimmingCharacters(in: .whitespaces).isEmpty
    return .link(destination: source, children: named ? children : [.text((source as NSString).lastPathComponent)])
  }

  private static func words(_ nodes: [MarkdownInlineNode]) -> String {
    nodes.map { node -> String in
      switch node {
      case .text(let text), .code(let text): text
      case .softBreak, .lineBreak: " "
      default: words(node.children)
      }
    }.joined()
  }

  // MARK: Drawing

  private static let width: CGFloat = 144
  private static let maxHeight: CGFloat = 220
  /// Drawn once each: MarkdownView knows a formula by its image.
  private static let thumbs = NSMapTable<UIImage, UIImage>.weakToStrongObjects()
  private static var notes: [String: UIImage] = [:]

  private static func picture(_ image: AnswerSegment.Image, _ state: State, _ services: AnswerServices) -> UIImage {
    switch state {
    case .shown:
      guard let full = services.images?.cached(image.source) else { return note("") }
      if let known = thumbs.object(forKey: full) { return known }
      let made = thumb(full)
      thumbs.setObject(made, forKey: full)
      return made
    case .gated:
      let host = URL(string: image.source)?.host() ?? ""
      return note(host + "\n" + String(localized: "markdown.remoteImage.load", defaultValue: "Load image"))
    case .loading: return note(String(localized: "chat.nativeChatProse.imageLoading", defaultValue: "Loading image…"))
    case .failed: return note(String(localized: "chat.nativeChatProse.imageRetry", defaultValue: "Couldn't load image · Tap to retry"))
    }
  }

  private static func thumb(_ image: UIImage) -> UIImage {
    guard image.size.width > 0, image.size.height > 0 else { return note("") }
    let scale = min(1, width / image.size.width, maxHeight / image.size.height)
    let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
    return UIGraphicsImageRenderer(size: size).image { _ in
      let box = CGRect(origin: .zero, size: size)
      UIBezierPath(roundedRect: box, cornerRadius: min(8, size.height / 4)).addClip()
      image.draw(in: box)
    }
  }

  /// A picture that isn't there says why. Its greys read on light and dark alike: a drawn image can't follow the theme.
  private static func note(_ words: String) -> UIImage {
    if let known = notes[words] { return known }
    let size = CGSize(width: width, height: 96)
    let made = UIGraphicsImageRenderer(size: size).image { _ in
      let box = CGRect(origin: .zero, size: size)
      UIColor.gray.withAlphaComponent(0.16).setFill()
      UIBezierPath(roundedRect: box, cornerRadius: 8).fill()
      let style = NSMutableParagraphStyle()
      style.alignment = .center
      style.lineBreakMode = .byTruncatingTail
      let text = NSAttributedString(
        string: words, attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.gray, .paragraphStyle: style])
      let icon = Lucide.image.image(size: 16, strokeWidth: 2).withTintColor(.gray, renderingMode: .alwaysOriginal)
      let room = CGSize(width: size.width - 16, height: 44)
      let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
      let height = min(room.height, ceil(text.boundingRect(with: room, options: options, context: nil).height))
      let top = (size.height - 16 - 6 - height) / 2
      icon.draw(in: CGRect(x: (size.width - 16) / 2, y: top, width: 16, height: 16))
      text.draw(with: CGRect(x: 8, y: top + 22, width: room.width, height: height), options: options, context: nil)
    }
    notes[words] = made
    return made
  }
}
