import Foundation

/// The Slack thread or DM a bot's chat came from, and whether what is typed here is posted back to it.
public struct SlackMirror: Sendable, Equatable {
  public enum Block: String, Sendable { case threadUnavailable = "thread_unavailable", notInChannel = "not_in_channel" }

  public struct Post: Sendable, Equatable, Identifiable {
    public enum Reason: Sendable { case empty, tooLong, file, other }

    /// The message it posts.
    public var id: String
    public var at: Double
    public var reason: Reason
  }

  public var url: URL
  public var botId: String
  public var isOn: Bool
  public var block: Block?
  public var isDM: Bool
  /// The person here began it.
  public var isOwn: Bool
  public var opener: String?
  public var place: String?
  /// What didn't reach Slack, oldest first.
  public var failed: [Post]
  /// Messages with nothing Slack could take: said under them, no more.
  public var empty: [Post]
  /// The messages that got there, which can be taken back.
  public var posted: Set<String>
  /// The messages on their way there.
  public var posting: Set<String>

  init?(_ json: JSONValue) {
    guard json["source"] == "slack", json["bot"]?["kind"] == "bot", let url = Self.url(json) else { return nil }
    self.url = url
    botId = json["bot"]?["botId"]?.stringValue ?? ""
    block = json["mirrorBlocked"]?.stringValue.flatMap(Block.init)
    // A channel shared with another company posts only once the person turned it on themselves.
    isOn = json["mirror"] == true && block == nil && (json["mirrorChosen"] == true || json["mirrorExternal"] != true)
    let opener = json["opener"]
    isDM = opener?["dm"] == true
    isOwn = opener?["role"] == "owner"
    self.opener = Self.plain(opener?["name"]?.stringValue)
    place = json["place"]?.stringValue
    let posts = json["mirrorPosts"]?.objectValue ?? [:]
    posting = Set(posts.filter { $0.value["state"] == "posting" }.keys)
    posted = Set(posts.filter { $0.value["state"] == "posted" }.keys)
    let unposted: [Post] = posts.compactMap { id, post in
      guard post["state"] == "failed" else { return nil }
      let reason: Post.Reason =
        switch post["error"]?.stringValue {
        case "empty": .empty
        case "invalid_request": .tooLong
        case "file_too_large": .file
        default: .other
        }
      return Post(id: id, at: post["at"]?.doubleValue ?? 0, reason: reason)
    }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
    // The host marks a message with nothing to post this way; nothing went missing.
    failed = unposted.filter { $0.reason != .empty }
    empty = unposted.filter { $0.reason == .empty }
  }

  /// This chat's own link, out of `folderWorkspace.list`.
  static func find(in reply: JSONValue, sessionId: String) -> SlackMirror? {
    for folder in reply["folderWorkspaces"]?.arrayValue ?? [] {
      for link in folder["externalConversations"]?.arrayValue ?? [] where link["sessionId"]?.stringValue == sessionId {
        if let mirror = SlackMirror(link) { return mirror }
      }
    }
    return nil
  }

  /// `#name`, by what Slack calls it now or by what the link remembers.
  public func channel(_ status: Status?) -> String? {
    guard let name = Self.plain(status?.channelName ?? place) else { return nil }
    return name.hasPrefix("#") ? name : "#" + name
  }

  public struct Status: Sendable, Equatable {
    public var channelName: String?
    public var isExternal: Bool
    /// Slack lets the bot post under the person's name.
    public var postsAsYou: Bool

    init?(_ json: JSONValue?) {
      guard let json, json.objectValue != nil else { return nil }
      channelName = json["channelName"]?.stringValue
      isExternal = json["external"] == true
      postsAsYou = json["customize"] != false
    }
  }

  /// Without what would break the line it sits in.
  public static func plain(_ name: String?) -> String? {
    let kept = (name ?? "").unicodeScalars.filter { $0.value > 0x1f && $0.value != 0x7f && $0 != "<" && $0 != ">" }
    let text = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  // MARK: Its place in Slack

  /// `T:C:ts[:U]` is a thread and `T:D:D[:U]` a DM; an id that says neither comes with `slackPlace`.
  private static func url(_ link: JSONValue) -> URL? {
    let parts = (link["externalId"]?.stringValue ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    if parts.count == 3 || (parts.count == 4 && !parts[3].isEmpty) {
      let isDM = parts[2] == parts[1]
      if let url = url(team: parts[0], channel: parts[1], thread: isDM ? nil : parts[2]) { return url }
    }
    guard let place = link["slackPlace"], let team = place["teamId"]?.stringValue, let channel = place["channelId"]?.stringValue else {
      return nil
    }
    return url(team: team, channel: channel, thread: place["threadTs"]?.stringValue)
  }

  private static func url(team: String, channel: String, thread: String?) -> URL? {
    guard team.wholeMatch(of: /[A-Z0-9]+/) != nil, channel.wholeMatch(of: /[A-Z0-9]+/) != nil else { return nil }
    let base = "https://app.slack.com/client/\(team)/\(channel)"
    guard let thread else { return channel.hasPrefix("D") ? URL(string: base) : nil }
    guard thread.wholeMatch(of: /[0-9]+(\.[0-9]+)?/) != nil else { return nil }
    return URL(string: "\(base)/thread/\(channel)-\(thread)")
  }
}
