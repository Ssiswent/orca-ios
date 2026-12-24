import Testing

@testable import OrcaCore

struct AnswerSegmentTests {
  private func parse(_ text: String, streaming: Bool = false) -> [AnswerSegment] { AnswerSegment.parse(text, streaming: streaming) }

  @Test func proseAloneStaysWhole() {
    #expect(parse("a\n\n```swift\nlet a = [1]\n```") == [.prose("a\n\n```swift\nlet a = [1]\n```")])
  }

  @Test func directiveLinesCut() {
    #expect(
      parse("Here:\n\n::orca-visual{file=\"chart.html\" title=\"Usage\"}\n\nDone")
        == [.prose("Here:\n"), .visual(file: "chart.html", title: "Usage"), .prose("\nDone")])
    #expect(parse("```\n::orca-visual{file=\"a.html\"}\n```").count == 1)
    for bad in ["::orca-visual{file=\"../a.html\"}", "::orca-visual{file=\"con.html\"}", "x ::orca-visual{file=\"a.html\"}"] {
      #expect(parse(bad) == [.prose(bad)])
    }
    #expect(parse("::orca-webhook{hook=\"wh_abcdefgh12345678\"}") == [.webhook(hookId: "wh_abcdefgh12345678")])
  }

  @Test func aDirectiveBeingTypedIsHeldBack() {
    #expect(parse("Hi\n::orca-vis", streaming: true) == [.prose("Hi\n")])
    #expect(parse("Hi\n::orca-vis") == [.prose("Hi\n::orca-vis")])
    #expect(parse("See ![a](https://x.y/a", streaming: true) == [.prose("See ")])
  }

  @Test func picturesDrawOrStayLinks() {
    #expect(
      parse("See ![Plot](/tmp/a.png) now")
        == [.prose("See "), .image(.init(source: "/tmp/a.png", alt: "Plot")), .prose(" now")])
    #expect(parse("A ![x](http://a.b/c.png) and ![y](a.svg)!") == [.prose("A [x](http://a.b/c.png) and [y](a.svg)!")])
    #expect(parse("`![x](/a.png)`") == [.prose("`![x](/a.png)`")])
    #expect(
      parse("```carousel\n![a](/a.png \"One\")\n<!-- slide -->\n![b](/b.png)\n```")
        == [.carousel([.init(source: "/a.png", alt: "a", title: "One"), .init(source: "/b.png", alt: "b")])])
  }

  @Test func aTableKeepsItsPictures() {
    let table = "| A | B |\n|---|---|\n| ![Old](/a.png) | ![](/b/new.png) |"
    #expect(parse(table + "\n\nDone") == [.prose(table + "\n\nDone")])
    #expect(AnswerSegment.tablePictures(table) == [.init(source: "/a.png", alt: "Old"), .init(source: "/b/new.png", alt: "")])
    // Rows needn't open with a bar.
    let bare = "A | B\n--- | ---\n![x](/a.png) | y"
    #expect(parse(bare + "\n\n![z](/z.png)") == [.prose(bare + "\n"), .image(.init(source: "/z.png", alt: "z"))])
    #expect(AnswerSegment.tablePictures(bare).map(\.source) == ["/a.png"])
    #expect(AnswerSegment.tablePictures("```\n" + table + "\n```").isEmpty)
    #expect(AnswerSegment.tablePictures("| ![x](a.svg) |").isEmpty)
  }

  @Test func blocks() {
    #expect(parse("```mermaid\ngraph TD\n```") == [.mermaid("graph TD")])
    #expect(parse("```mermaid\ngraph TD", streaming: true) == [.prose("```mermaid\ngraph TD")])
    #expect(parse("> [!WARNING]\n> Mind\n> it\nafter") == [.callout(.warning, body: "Mind\nit"), .prose("after")])
    #expect(
      parse("<details open>\n<summary>More <b>x</b></summary>\n\nBody\n</details>\nend")
        == [.details(summary: "More x", open: true, body: "Body"), .prose("end")])
  }

  @Test func footnotesRaiseAndList() {
    #expect(parse("One[^a] two[^b].\n\n[^b]: B\n[^a]: A") == [.prose("One¹ two².\n\n\n---\n\n1. A\n2. B")])
  }

  @Test func insights() {
    let rule = "`★ Insight ─────────────────────────────────────`"
    let close = "`─────────────────────────────────────────────────`"
    #expect(parse("Done.\n\(rule)\n- A\n\(close)\nNext.") == [.prose("Done."), .callout(.insight, body: "- A"), .prose("Next.")])
    #expect(parse("\(rule)\n- A") == [.prose("\(rule)\n- A")])
    #expect(parse("\(rule)\n- A\n`────", streaming: true) == [.callout(.insight, body: "- A")])
    #expect(parse("Done.\n`★ In", streaming: true) == [.prose("Done.\n")])
    #expect(parse("\(rule)\n```\n\(close)\n```\n\(close)") == [.callout(.insight, body: "```\n\(close)\n```")])
    // An alert only draws outside one, so the rules stay as written.
    #expect(parse("\(rule)\n> [!NOTE]\n> x\n\(close)") == [.prose(rule), .callout(.note, body: "x"), .prose(close)])
    #expect(parse("> [!insight]\n> x") == [.prose("> [!insight]\n> x")])
  }

  @Test func plainDropsDirectives() {
    #expect(AnswerSegment.plain("A\n\n::orca-visual{file=\"a.html\"}\nB") == "A\nB")
  }

  @Test func lineEndingsBreakWithinAParagraph() {
    #expect(AnswerSegment.breakingLines("1\n2\n\n3") == "1 \u{2028}2\n\n3")
    #expect(AnswerSegment.breakingLines("a:\n- b\n  c\n- d") == "a:\n- b \u{2028}c\n- d")
    #expect(AnswerSegment.breakingLines("**A.**\n**B.**") == "**A.** \u{2028}\u{200A}**B.**")
    #expect(AnswerSegment.breakingLines("# h\nx\n| a |\n|---|\n```\nq\nw\n```") == "# h\nx\n| a |\n|---|\n```\nq\nw\n```")
    #expect(AnswerSegment.breakingLines("Title\n===") == "Title\n===")
  }

  @Test func cutsOutWrappedCode() {
    let text = "One\n```sh\nls -la\n```\n```\npwd\n```"
    #expect(AnswerSegment.parse(text, streaming: false) == [.prose(text)])
    #expect(
      AnswerSegment.parse(text, streaming: false, wrapped: ["ls -la"]) == [
        .prose("One"), .code(language: "sh", "ls -la"), .prose("```\npwd\n```"),
      ])
  }
}
