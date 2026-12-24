import Foundation

/// The Slack thread a bot's chat came from: read with the bot homes' links, and again when the host says they changed.
extension ChatSessionModel {
  func watchSlackMirror(_ host: HostSession) {
    asksTasks.append(
      Task { [weak self] in
        await self?.readSlackMirror()
        for await event in host.hostEvents() {
          let kinds = event["kinds"]?.arrayValue
          guard event["type"] == "ready" || (event["type"] == "botsChanged" && (kinds == nil || kinds?.contains("threads") == true)) else {
            continue
          }
          await self?.readSlackMirror()
        }
      })
  }

  private func readSlackMirror() async {
    // A failed read keeps what it showed.
    guard let reply = try? await api.connection.request("folderWorkspace.list", [:]) else { return }
    let mirror = SlackMirror.find(in: reply, sessionId: sessionId)
    if mirror != slackMirror { slackMirror = mirror }
  }

  /// Nil once the host took it.
  public func setSlackMirror(_ on: Bool) async -> String? {
    await changeSlackMirror("connector.slackMirror.set", ["sessionId": .string(sessionId), "on": .bool(on)])
  }

  public enum SlackPostAction: String, Sendable { case retry, dismiss, delete }

  public func act(onSlackPost id: String, _ action: SlackPostAction) async -> String? {
    await changeSlackMirror(
      "connector.slackMirror.post", ["sessionId": .string(sessionId), "itemId": .string(id), "action": .string(action.rawValue)])
  }

  private func changeSlackMirror(_ method: String, _ params: JSONValue) async -> String? {
    var refusal: String?
    do { _ = try await api.connection.request(method, params) } catch { refusal = HostSession.describe(error) }
    await readSlackMirror()
    return refusal
  }

  public func slackMirrorStatus() async -> SlackMirror.Status? {
    let reply = try? await api.connection.request("connector.slackMirror.status", ["sessionId": .string(sessionId)])
    return SlackMirror.Status(reply?["status"])
  }
}
