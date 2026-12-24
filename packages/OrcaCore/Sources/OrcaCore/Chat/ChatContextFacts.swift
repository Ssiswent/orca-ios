import Foundation

/// What a turn row, the host's whole-journal answer or a running turn says of the context window
/// (agent-session-context-usage.ts). An absent part says nothing.
public struct ChatContextFacts: Sendable, Equatable {
  var used: JSONValue?
  var window: JSONValue?

  init?(_ json: JSONValue?) {
    used = json?["used"].flatMap { $0["kind"] == nil ? nil : $0 }
    window = json?["window"].flatMap { $0["tokens"] == nil ? nil : $0 }
    if used == nil, window == nil { return nil }
  }

  /// Each part from whichever was measured last; `other` wins a tie.
  func merging(live other: ChatContextFacts?) -> ChatContextFacts {
    func newer(_ held: JSONValue?, _ live: JSONValue?) -> JSONValue? {
      guard let live else { return held }
      guard let held else { return live }
      return (live["capturedAt"]?.doubleValue ?? 0) >= (held["capturedAt"]?.doubleValue ?? 0) ? live : held
    }
    var merged = self
    merged.used = newer(used, other?.used)
    merged.window = newer(window, other?.window)
    return merged
  }

  /// Parts this one lacks, from `other`.
  func filling(from other: ChatContextFacts?) -> ChatContextFacts {
    var filled = self
    filled.used = used ?? other?.used
    filled.window = window ?? other?.window
    return filled
  }

  init() {}
}

extension ChatTranscript {
  /// How full the window is now (structured-agent-session-context-usage.ts). The loaded rows reach the newest turn, so
  /// they come before the host's answer, which was read once and only fills what older rows said.
  public func contextUsage(whole: ChatContextFacts?, floor: TranscriptCursor?) -> ChatOptions.ContextUsage? {
    let floored = floor.flatMap { epoch == nil || $0.epoch == epoch ? $0.sequence : nil } ?? 0
    let start = max(floored, clearSequence)
    var facts = ChatContextFacts()
    for item in items.reversed() {
      guard item.sequence > start, facts.used == nil || facts.window == nil else { break }
      if let said = item.contextFacts { facts = facts.filling(from: said) }
    }
    // What the host answered before a /clear is about the conversation that ended there.
    if clearSequence <= floored { facts = facts.filling(from: whole) }
    return ChatOptions.ContextUsage(facts.merging(live: liveContextFacts))
  }
}
