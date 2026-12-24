import OrcaCore
import UIKit

extension ChatViewController {
  /// The task a step left running. A failed one has a row of its own, so its step reads as itself.
  func launchedTask(_ call: TranscriptItem.ToolCall) -> ChatBackgroundRun? {
    call.callId.flatMap { projection.launched[$0] }.flatMap { $0.state == .failed ? nil : $0 }
  }

  func editedFile(_ id: String, _ index: Int) -> ChatEdit.File? {
    guard let files = projection.items[id].flatMap(ChatEditCache.files), files.indices.contains(index) else { return nil }
    return files[index]
  }

  private var stepLinks: ToolStepController.Links {
    .init(
      openFile: onOpenPath.map { open in { path in open(path) } }, files: fileLinks,
      openURL: { [weak self] url in self?.open(url) })
  }

  func openStep(_ id: String) {
    guard let call = projection.items[id]?.step else { return }
    let task = launchedTask(call)
    guard ToolStepController.hasDetail(call, task: task) else {
      // A read with nothing else to say opens what it read.
      if let path = call.line.filePath { onOpenPath?(path) }
      return
    }
    let model = self.model
    let load: (() async -> TranscriptItem.ToolCall?)? =
      model.isTerminalChat ? nil : { await model.fullItem(id)?.step }
    present(ToolStepController(call: call, task: task, load: load, links: stepLinks).inSheet(), animated: true)
  }

  func openEdit(_ id: String, _ index: Int) {
    guard let file = editedFile(id, index) else { return }
    let model = self.model
    present(
      ChatDiffController(path: file.path, edits: [file], openFile: onOpenPath) {
        // The transcript carries only the start of a long patch.
        guard !model.isTerminalChat, let files = await model.fullItem(id)?.step.flatMap(ChatEdit.files), files.indices.contains(index) else { return nil }
        return [files[index]]
      }.inSheet(), animated: true)
  }

  func openChanges(_ file: ChatEdit.TurnFile) {
    present(ChatDiffController(path: file.path, edits: file.edits, openFile: file.deleted ? nil : onOpenPath).inSheet(), animated: true)
  }

  /// What a finished task came to, or, while it runs, the call that started it.
  func openBackgroundRun(_ run: ChatBackgroundRun) {
    var call = TranscriptItem.ToolCall(name: ToolStepWords.name(run), input: run.isCommand ? .object(["command": .string(run.label)]) : .null, output: nil)
    call.state = run.isRunning ? "running" : run.state == .failed ? "failed" : "completed"
    guard ToolStepController.hasDetail(call, task: run) else { return }
    present(ToolStepController(call: call, task: run, load: nil, links: stepLinks).inSheet(), animated: true)
  }
}
