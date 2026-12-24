import Testing

@testable import OrcaCore

struct ChatAttachmentReferenceTests {
  private let stored = "/Users/me/orca/agent-session-attachments/0a1b2c3d-0000-4000-8000-0123456789ab/notes.md"

  @Test func takesFilesOutOfTheWords() {
    let one = ChatAttachmentReferences("Look at this\n@\(stored) @\"/tmp/a b.csv\"")
    #expect(one.text == "Look at this" && one.paths == [stored, "/tmp/a b.csv"])
    let inline = ChatAttachmentReferences("Compare @/a/x.ts with  @/a/y.ts now")
    #expect(inline.text == "Compare with  now" && inline.paths == ["/a/x.ts", "/a/y.ts"])
    #expect(ChatAttachmentReferences("@\(stored)").text.isEmpty)
  }

  @Test func leavesMentionsAndCodeAlone() {
    for text in ["Ask @sam and @src/a.ts", "`@/lib/a.ts`", "```ts\nimport '@/lib/a.ts'\n@/lib/b.ts\n```", "@/Applications"] {
      let read = ChatAttachmentReferences(text)
      #expect(read.text == text && read.paths.isEmpty)
    }
    #expect(ChatAttachmentReferences("```\n@/a/x.ts\n```\nthen @/a/y.ts").paths == ["/a/y.ts"])
  }

  @Test func knowsWhatOrcaKeeps() {
    #expect(ChatAttachmentReferences.isStored(stored))
    #expect(ChatAttachmentReferences.isStored(#"C:\orca\agent-session-attachments\0a1b2c3d-0000-4000-8000-0123456789ab\a.txt"#))
    #expect(!ChatAttachmentReferences.isStored("/tmp/notes.md"))
    #expect(ChatAttachmentReferences.name(stored) == "notes.md")
    #expect(ChatAttachmentReferences.name("/x/orca-paste-12.txt") == nil)
  }
}
