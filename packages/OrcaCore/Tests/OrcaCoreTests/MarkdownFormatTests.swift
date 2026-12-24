import Foundation
import Testing

@testable import OrcaCore

struct MarkdownFormatTests {
  /// `|` marks the caret, or both ends of a selection, before and after.
  private func run(_ format: MarkdownFormat, _ marked: String, address: String = "") -> String {
    let parts = marked.components(separatedBy: "|")
    let text = parts.joined()
    let range = NSRange(location: parts[0].utf16.count, length: parts.count == 3 ? parts[1].utf16.count : 0)
    let edit = format.edit(text, range, address: address)
    var result = (text as NSString).replacingCharacters(in: edit.range, with: edit.text) as NSString
    if edit.selection.length > 0 { result = result.replacingCharacters(in: NSRange(location: NSMaxRange(edit.selection), length: 0), with: "|") as NSString }
    return result.replacingCharacters(in: NSRange(location: edit.selection.location, length: 0), with: "|")
  }

  @Test func stylesWrapAndUnwrap() {
    #expect(run(.bold, "a |word| b") == "a **|word|** b")
    #expect(run(.bold, "a **|word|** b") == "a |word| b")
    #expect(run(.bold, "a **wo|rd** b") == "a wo|rd b")
    #expect(run(.italic, "a **|word|** b") == "a ***|word|*** b")
    #expect(run(.italic, "a ***|word|*** b") == "a **|word|** b")
    #expect(run(.strike, "a| b |c") == "a ~~|b|~~ c")
    #expect(run(.inlineCode, "x|") == "x`|`")
  }

  @Test func blocksMarkLines() {
    #expect(run(.heading, "ti|tle\nx") == "# ti|tle\nx")
    #expect(run(.heading, "### ti|tle") == "ti|tle")
    #expect(run(.bulletList, "|a\n\nb|\n") == "|- a\n\n- b|\n")
    #expect(run(.bulletList, "|- a\n- b|") == "|a\nb|")
    #expect(run(.orderedList, "|- a\n- b|") == "|1. a\n2. b|")
    #expect(run(.taskList, "- a|") == "- [ ] a|")
    #expect(run(.quote, "|") == "> |")
    #expect(run(.codeBlock, "a|b\n") == "```\na|b\n```\n")
    #expect(run(.codeBlock, "```\na|b\n```\n") == "a|b\n")
  }

  @Test func linksTakeAnAddress() {
    #expect(run(.link, "see |it|", address: "https://a.b") == "see [it](https://a.b)|")
    #expect(run(.link, "|", address: "https://a.b") == "[https://a.b](https://a.b)|")
  }

  @Test func saysWhatIsOn() {
    #expect(MarkdownFormat.bold.isActive("**a**", NSRange(location: 3, length: 0)))
    #expect(!MarkdownFormat.italic.isActive("**a**", NSRange(location: 3, length: 0)))
    #expect(MarkdownFormat.taskList.isActive("- [x] a", NSRange(location: 7, length: 0)))
    #expect(!MarkdownFormat.bulletList.isActive("- [x] a", NSRange(location: 7, length: 0)))
  }
}
