import OrcaCore
import UIKit

/// A bot picked under `@`: the field shows its name and edits it as one unit, and the draft holds the token the host reads
/// (mobile-native-chat-bot-mention-display.ts).
extension ChatComposerView {
  /// One of these per pick, so two of the same bot side by side stay two.
  private final class Mark: NSObject {
    let mention: BotMention
    init(_ mention: BotMention) { self.mention = mention }
  }

  private static let markKey = NSAttributedString.Key("orca.botMention")
  static var draftAttributes: [NSAttributedString.Key: Any] { [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: Palette.textPrimary] }

  static func mark(_ mention: BotMention) -> NSAttributedString {
    var attributes = draftAttributes
    attributes[markKey] = Mark(mention)
    attributes[.foregroundColor] = Palette.accentBlue
    return NSAttributedString(string: mention.label, attributes: attributes)
  }

  private func marks(in range: NSRange? = nil) -> [(mark: Mark, range: NSRange)] {
    var found: [(Mark, NSRange)] = []
    let storage = textView.textStorage
    storage.enumerateAttribute(Self.markKey, in: range ?? NSRange(location: 0, length: storage.length)) { value, range, _ in
      if let mark = value as? Mark { found.append((mark, range)) }
    }
    return found
  }

  /// What is typed, unsent, as the host reads it.
  var draftText: String {
    let text = NSMutableString(string: textView.text ?? "")
    for (mark, range) in marks().reversed() { text.replaceCharacters(in: range, with: mark.mention.token) }
    return text as String
  }

  /// What the field shows with each mention blanked, so no `@` is read out of one.
  var typedText: String {
    let text = NSMutableString(string: textView.text ?? "")
    for (_, range) in marks() { text.replaceCharacters(in: range, with: String(repeating: "\u{FFFC}", count: range.length)) }
    return text as String
  }

  /// Puts a draft in the field, each token as the name it holds.
  func fill(_ draft: String) {
    let found = BotMention.all(in: draft)
    if found.isEmpty, marks().isEmpty {
      textView.text = draft
      return
    }
    let shown = NSMutableAttributedString()
    var at = draft.startIndex
    for (mention, range) in found {
      shown.append(NSAttributedString(string: String(draft[at..<range.lowerBound]), attributes: Self.draftAttributes))
      shown.append(Self.mark(mention))
      at = range.upperBound
    }
    shown.append(NSAttributedString(string: String(draft[at...]), attributes: Self.draftAttributes))
    textView.attributedText = shown
    textView.font = .systemFont(ofSize: 16)
    textView.typingAttributes = Self.draftAttributes
  }

  /// An edit that reaches into a mention takes the whole of it.
  func editsMention(_ range: NSRange, with text: String) -> Bool {
    guard range.length > 0, textView.markedTextRange == nil else { return false }
    let touched = marks().filter { NSIntersectionRange($0.range, range).length > 0 }
    let whole = touched.reduce(range) { NSUnionRange($0, $1.range) }
    guard !touched.isEmpty else { return false }
    let stripped = HiddenCharacters.strip(text, before: "", after: "").text
    textView.textStorage.replaceCharacters(in: whole, with: NSAttributedString(string: stripped, attributes: Self.draftAttributes))
    textView.selectedRange = NSRange(location: whole.location + (stripped as NSString).length, length: 0)
    textViewDidChange(textView)
    return true
  }

  /// Words typed beside a mention don't join it, one that came apart is plain words again, and a pasted token is a mention.
  func settleMentions() {
    guard textView.markedTextRange == nil else { return }
    if textView.text?.contains("[Bot: ") == true, !BotMention.all(in: textView.text).isEmpty {
      let after = (textView.text as NSString).length - NSMaxRange(textView.selectedRange)
      fill(draftText)
      textView.selectedRange = NSRange(location: max(0, (textView.text as NSString).length - after), length: 0)
      return
    }
    for (mark, range) in marks() {
      let shown = (textView.text as NSString).substring(with: range)
      let label = mark.mention.label
      guard shown != label else { continue }
      let kept = shown.hasPrefix(label) ? (label as NSString).length : 0
      let rest = NSRange(location: range.location + kept, length: range.length - kept)
      textView.textStorage.setAttributes(Self.draftAttributes, range: rest)
    }
    if textView.typingAttributes[Self.markKey] != nil { textView.typingAttributes = Self.draftAttributes }
  }

  func colorMentions() {
    for (_, range) in marks() { textView.textStorage.addAttribute(.foregroundColor, value: Palette.accentBlue, range: range) }
  }

  /// The caret steps over a mention, never into it.
  func keepCaretOutOfMentions() {
    guard textView.markedTextRange == nil else { return }
    let selected = textView.selectedRange
    let last = lastCaret
    lastCaret = selected.location
    if textView.typingAttributes[Self.markKey] != nil { textView.typingAttributes = Self.draftAttributes }
    guard selected.length == 0, let inside = marks().first(where: { $0.range.location < selected.location && selected.location < NSMaxRange($0.range) })
    else { return }
    let place = last >= NSMaxRange(inside.range) && last - selected.location == 1 ? inside.range.location : NSMaxRange(inside.range)
    lastCaret = place
    textView.selectedRange = NSRange(location: place, length: 0)
  }
}
