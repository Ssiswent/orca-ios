import Foundation

/// What a chat waits on the person for, read without opening the chat (waiting-chat-current-request.ts).
public struct WaitingRequest: Sendable, Equatable {
  /// What an answer to it must name.
  public var fence: Int
  /// The oldest request waiting; nil once none is.
  public var item: TranscriptItem?

  /// The same request, unchanged: an answer picked on one still fits the other.
  public func isSame(as other: WaitingRequest) -> Bool {
    fence == other.fence && item?.id == other.item?.id && item?.revision == other.item?.revision
  }
}

/// `agentSession.currentRequests`, put together from its pieces.
struct CurrentRequestsReader {
  struct Broken: Error {}

  let sessionId: String
  /// An unknown version: the host answers with its own, then the pieces of that.
  private(set) var version = UUID().uuidString.lowercased()
  private(set) var cursor = 0
  private var text = ""

  init(sessionId: String, version: String? = nil) {
    self.sessionId = sessionId
    if let version { self.version = version }
  }

  var params: JSONValue {
    ["sessionId": .string(sessionId), "version": .string(version), "cursor": .number(Double(cursor))]
  }

  /// The requests once the last piece is in, nil while there are more to read.
  mutating func take(_ piece: JSONValue) throws -> [TranscriptItem]? {
    guard let marker = piece["marker"], marker["sessionId"]?.stringValue == sessionId, let named = marker["version"]?.stringValue else {
      throw Broken()
    }
    if piece["restart"]?.boolValue == true {
      guard named != version else { throw Broken() }
      version = named
      cursor = 0
      text = ""
      return nil
    }
    guard named == version, let json = piece["json"]?.stringValue else { throw Broken() }
    text += json
    if let next = piece["nextCursor"]?.intValue {
      guard next > cursor else { throw Broken() }
      cursor = next
      return nil
    }
    guard let rows = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)).arrayValue else { throw Broken() }
    return rows.compactMap(TranscriptItem.init).filter { $0.prompt?.isPending == true }
  }
}

extension HostAPI {
  public func waitingRequest(sessionId: String) async throws -> WaitingRequest {
    let history = try await connection.request(
      "agentSession.history", ["sessionId": .string(sessionId), "direction": "tail", "limit": 1])
    guard let fence = history["page"]?["fence"]?.intValue ?? history["fence"]?.intValue else { throw CurrentRequestsReader.Broken() }
    return WaitingRequest(fence: fence, item: try await currentRequests(sessionId: sessionId).first)
  }

  /// Every request the chat waits on, whole, wherever in the journal it is.
  func currentRequests(sessionId: String, version: String? = nil) async throws -> [TranscriptItem] {
    var reader = CurrentRequestsReader(sessionId: sessionId, version: version)
    // The host changes its version with every request; one that never settles is given up.
    for _ in 0..<200 {
      try Task.checkCancellation()
      if let items = try reader.take(try await connection.request("agentSession.currentRequests", reader.params, timeout: .seconds(15))) {
        return items
      }
    }
    throw CurrentRequestsReader.Broken()
  }

  /// Answers it with one of its options; nil once the host took it, or someone else answered first.
  public func answer(
    _ request: WaitingRequest, sessionId: String, optionId: String, capabilities: Set<String>
  ) async -> ChatWriteRefusal? {
    guard let item = request.item else { return nil }
    var fields = PromptWrite.target(item)
    if !item.isApproval, let question = item.prompt?.questions.first {
      let answers = [TranscriptItem.Answer(questionId: question.id, optionIds: [optionId], other: nil)]
      guard let answered = PromptWrite.answers(answers, to: item, capabilities: capabilities) else {
        return .init(code: "answer_too_large", message: "", write: .answer)
      }
      fields.merge(answered) { $1 }
    } else {
      fields["optionId"] = .string(optionId)
    }
    let method = item.isApproval ? "agentSession.respondToApproval" : "agentSession.respondToQuestion"
    let mutation = AgentSessionMutation(method: method, sessionId: sessionId, fields: fields, expectedRuntimeFence: request.fence)
    do {
      guard case .refused(let code, let message, let details) = try await perform(mutation) else { return nil }
      return PromptWrite.settled(.init(code: code, message: message, details: details, write: .answer))
    } catch {
      return .init(error, write: .answer)
    }
  }
}

extension ChatSessionModel {
  /// A frame names the version of the chat's requests when it moved. They are read whole, since the journal's rows can
  /// be cut short or lie before the part of it that is loaded.
  func noteRequests(_ frame: JSONValue) {
    if frame["type"] == "snapshot" || frame["type"] == "reset" { requestsRead = nil }
    guard let version = frame["currentRequests"]?["version"]?.stringValue, version != requestsRead?.version else { return }
    requestsRead?.task.cancel()
    let id = sessionId
    requestsRead = (
      version,
      Task { [weak self, api] in
        let read = try? await api.currentRequests(sessionId: id, version: version)
        guard !Task.isCancelled, let self, requests != read ?? [] else { return }
        requests = read ?? []
      }
    )
  }

  /// The prompts waiting on the person, oldest first.
  public var waitingPrompts: [TranscriptItem] {
    guard !isTerminalChat else { return [] }
    return Self.waiting(in: transcript, requests: requests)
  }

  nonisolated static func waiting(in transcript: ChatTranscript, requests: [TranscriptItem]) -> [TranscriptItem] {
    let whole = Dictionary(requests.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let listed = transcript.items.filter { transcript.isActionable($0) }.map { item in
      guard item.shortened, let whole = whole[item.id], whole.revision == item.revision else { return item }
      return whole
    }
    // One in the journal that is settled there has been answered since.
    let unlisted = requests.filter { transcript.item($0.id) == nil && transcript.isActionable($0) }
    return unlisted + listed
  }
}

/// The fields of a prompt's answer.
enum PromptWrite {
  static func target(_ item: TranscriptItem) -> [String: JSONValue] {
    ["itemId": .string(item.id), "expectedRevision": .number(Double(item.revision))]
  }

  /// Nil when an older host can't take them this long.
  static func answers(_ answers: [TranscriptItem.Answer], to item: TranscriptItem, capabilities: Set<String>) -> [String: JSONValue]? {
    guard capabilities.contains(HostCapability.questionAnswers) else {
      return LegacyAnswer.optionId(answers, grouped: (item.prompt?.questions.count ?? 0) > 1).map { ["optionId": .string($0)] }
    }
    let files = capabilities.contains(HostCapability.questionAnswerAttachments)
    return [
      "answers": .array(
        answers.map { answer in
          var answer = answer
          if !files { answer.attachments = [] }
          return answer.json
        })
    ]
  }

  /// Someone else answered first; the chat already shows their answer.
  static func settled(_ refusal: ChatWriteRefusal?) -> ChatWriteRefusal? {
    refusal?.code == "agent_session_already_resolved" ? nil : refusal
  }
}
