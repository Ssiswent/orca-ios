import Testing

@testable import OrcaCore

private func call(_ name: String, _ input: [String: JSONValue], state: String = "completed", output: String? = nil, extra: [String: JSONValue] = [:])
  -> TranscriptItem.ToolCall
{
  var json: [String: JSONValue] = ["name": .string(name), "input": .object(input), "state": .string(state)]
  if let output { json["output"] = .object(["head": .string(output)]) }
  return TranscriptItem.ToolCall(.object(json.merging(extra) { $1 }))
}

@Suite("Tool lines") struct ToolLineTests {
  @Test func commandsReadAsWhatTheyRun() {
    let tidied = call("Bash", ["command": "cd /tmp/a\\ b && set -e; npm test"]).line
    #expect(tidied.target == "npm test")
    #expect(tidied.command == "cd /tmp/a\\ b && set -e; npm test")
    #expect(call("shell", ["command": .array(["bash", "-lc", "ls -la"])]).line.target == "bash -lc ls -la")
    #expect(call("exec_command", ["cmd": "bash -lc 'git status'"]).line.target == "git status")
    #expect(call("Bash", ["command": "echo hi\nls"]).line.target == "echo hi …")
    let described = call("Bash", ["command": "npm run build", "description": "Build the app"]).line
    #expect(described.target == "Build the app")
    #expect(described.command == "npm run build")
    #expect(call("Bash", ["command": "cd $(mktemp -d) && ls"]).line.target == "cd $(mktemp -d) && ls")
  }

  @Test func otherStepsNameTheirTarget() {
    let read = call("Read", ["file_path": "/a/b/Theme.swift"]).line
    #expect(read.verb == .read)
    #expect(read.target == "Theme.swift")
    #expect(read.filePath == "/a/b/Theme.swift")
    #expect(call("Read", ["file_path": "/a/x"], state: "failed").line.verb == .triedRead)
    #expect(call("Grep", ["pattern": "foo", "path": "/a"]).line.target == "foo")
    #expect(call("Grep", ["pattern": "foo", "path": "/a"]).line.filePath == nil)
    #expect(call("WebFetch", ["url": "https://a.com/x"]).line.target == "a.com/x")
    #expect(call("Skill", ["skill": "orchestration"]).line.skill == "orchestration")
    #expect(call("mcp__my_server__create_issue", ["title": "x"]).line.name == "My server / create issue")
    #expect(call("TodoWrite", ["todos": .array([
      .object(["content": "a", "status": "completed"]), .object(["content": "b", "status": "in_progress", "activeForm": "Doing b"]),
    ])]).line.target == "Doing b")
    #expect(call("Read", [:], state: "failed", extra: ["endedAs": "interrupted"]).outcome == .stopped)
    #expect(call("Bash", ["command": "orca snapshot --json"]).category == .browser)
  }

  @Test func tasksSayWhatChanged() throws {
    func list(_ pairs: [(String, String)]) throws -> ChatTasks {
      try #require(ChatTasks(call("TodoWrite", ["todos": .array(pairs.map { .object(["content": .string($0.0), "status": .string($0.1)]) })])))
    }
    let before = try list([("a", "in_progress"), ("b", "pending"), ("gone", "pending")])
    let after = try list([("a", "completed"), ("b", "in_progress"), ("c", "pending")])
    #expect(after.changes(since: before).map { "\($0.0) \($0.1.content)" } == ["completed a", "started b", "added c", "removed gone"])
  }
}

@Suite("Chat edits") struct ChatEditTests {
  @Test func editToolsBecomeDiffs() throws {
    let file = try #require(ChatEdit.files(of: call("Edit", ["file_path": "/r/a.txt", "old_string": "one\ntwo\nthree", "new_string": "one\n2\nthree"]))?.first)
    #expect(file.lines.map(\.kind) == [.context, .removed, .added, .context])
    #expect(file.added == 1 && file.removed == 1)
    #expect(!file.numbered && file.lines[0].number == nil)
    #expect(file.patchText == " one\n-two\n+2\n three")
    let written = try #require(ChatEdit.files(of: call("Write", ["file_path": "/r/b", "content": "x\ny\n"], output: "File created successfully at: /r/b"))?.first)
    #expect(written.change == .added && written.added == 2 && written.lines[1].number == 2)
    #expect(ChatEdit.files(of: call("Edit", ["file_path": "/r/a", "old_string": "a", "new_string": "b"], state: "failed")) == nil)
  }

  @Test func patchesSplitByFile() throws {
    let patch = """
      diff --git a/x b/x
      index 1..2 100644
      --- a/x
      +++ b/x
      @@ -3,2 +3,2 @@
       same
      --- gone
      +now
      diff --git a/old name b/new name
      similarity index 90%
      rename from old name
      rename to new name
      @@ -1 +1 @@
      -a
      +b
      """
    let files = try #require(ChatEdit.files(patch: patch, path: nil))
    #expect(files.map(\.path) == ["x", "new name"])
    #expect(files[0].lines.map(\.number) == [3, 4, 4])
    #expect(files[0].lines[1].text == "-- gone")
    #expect(files[1].oldPath == "old name" && files[1].change == .renamed)
    // "2 files" is only taken apart when every name is accounted for.
    #expect(ChatEdit.files(patch: patch, path: "2 files", paths: ["x", "old name"])?.count == 2)
    #expect(ChatEdit.files(patch: patch, path: "2 files") == nil)
  }

  @Test func applyPatchEnvelopes() throws {
    let envelope = "*** Begin Patch\n*** Add File: new.txt\n+hello\n*** Update File: a.txt\n*** Move to: b.txt\n@@\n-x\n+y\n*** Delete File: c.txt\n*** End Patch"
    let files = try #require(ChatEdit.files(of: call("apply_patch", ["input": .string(envelope)])))
    #expect(files.map(\.change) == [.added, .renamed, .deleted])
    #expect(files[1].path == "b.txt" && files[1].oldPath == "a.txt" && !files[1].numbered)
    // A command that only prints one changed nothing.
    #expect(ChatEdit.files(of: call("shell", ["command": .string("cat <<'E'\n\(envelope)\nE")])) == nil)
    #expect(ChatEdit.files(of: call("shell", ["command": .string("apply_patch <<'E'\n\(envelope)\nE")]))?.count == 3)
  }

  @Test func turnsSumByFile() throws {
    func edit(_ path: String, _ old: String, _ new: String) throws -> [ChatEdit.File] {
      try #require(ChatEdit.files(of: call("Edit", ["file_path": .string(path), "old_string": .string(old), "new_string": .string(new)])))
    }
    let files = ChatEdit.turnFiles(
      [(id: "1", callId: "c1", files: try edit("/r/a", "x", "y")), (id: "2", callId: "c2", files: try edit("a", "y", "z\nw"))], root: "/r")
    #expect(files.count == 1 && files[0].path == "a" && files[0].added == 3 && files[0].removed == 2 && files[0].edits.count == 2)
  }

  @Test func changedWordsPairUp() {
    let file = ChatEdit.files(of: call("Edit", ["file_path": "a", "old_string": "let a = one", "new_string": "let a = two"]))![0]
    #expect(ChatEdit.changedWords(file.lines) == [0: [8..<11], 1: [8..<11]])
  }
}
