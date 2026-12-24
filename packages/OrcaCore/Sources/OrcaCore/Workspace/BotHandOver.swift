import Foundation

/// Why a workspace didn't go to a bot, and where that left it (hand-over-workspace.ts).
public enum BotHandOverFailure: Error, Sendable, Equatable {
  /// It never moved.
  case notMoved(String)
  /// The bot refused and it is back where it was.
  case putBack(String)
  /// The bot refused, and the owner had moved it elsewhere since.
  case movedSince(String)
  /// It is under the bot, which may not know.
  case leftWithBot(String)
}

extension Worktree {
  /// The bot whose home it sits under, through any parent workspaces between.
  public func holder(among worktrees: [Worktree], bots: [Bot]) -> Bot? {
    var seen = Set<String>()
    var current: Worktree? = self
    while let row = current, seen.insert(row.id).inserted {
      if let key = row.parentWorkspaceKey, let bot = bots.first(where: { $0.homeWorktreeId == key }) { return bot }
      let parent = row.parentWorkspaceKey ?? row.parentWorktreeId
      current = parent.flatMap { id in worktrees.first { $0.id == id && ($0.hostId ?? "local") == (hostId ?? "local") } }
    }
    return nil
  }

  /// What a new bot made for it is called: "fix-relay-reconnect" is "Relay Reconnect".
  public var suggestedBotName: String {
    let kinds: Set<String> = [
      "fix", "feat", "feature", "chore", "refactor", "docs", "test", "perf", "build", "ci", "wip", "hotfix", "bugfix",
    ]
    var words = Self.words(displayName.isEmpty ? repo : displayName)
    if words.count > 1, kinds.contains(words[0].lowercased()) { words.removeFirst() }
    return String(words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ").prefix(64))
  }

  /// What that bot is for: the workspace's note, else its branch in words.
  public var suggestedBotPurpose: String {
    let note = comment.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    if let note { return String(note.prefix(1000)) }
    let words = Self.words(branch.replacingOccurrences(of: "refs/heads/", with: "")).joined(separator: " ")
    return String((words.prefix(1).uppercased() + words.dropFirst()).prefix(1000))
  }

  private static func words(_ name: String) -> [String] {
    (name.split(separator: "/").last ?? "").split { "-_. ".contains($0) }.map(String.init)
  }

  /// Where it sits now, as `worktree.set` puts it back.
  var placement: [String: JSONValue] {
    if let parent = parentWorkspaceKey ?? parentWorktreeId { return ["parentWorktree": .string("id:\(parent)")] }
    if let crossStoreParent { return ["crossStoreParent": crossStoreParent] }
    return ["noParent": true]
  }
}

extension HostAPI {
  /// Moves a workspace under a bot's home and tells the bot, which its agents then work for. A bot that can't take it
  /// leaves it where it was. `inHome` tells it in its Home Chat, else in a new one. Returns the chat's session id.
  public func handOver(_ worktree: Worktree, to bot: Bot, agents: [String], goal: String, inHome: Bool) async throws -> String {
    let home = bot.homeWorktreeId
    do {
      _ = try await connection.request(
        "worktree.set", ["worktree": .string(worktree.selector), "parentWorktree": .string("id:\(home)")])
    } catch {
      throw BotHandOverFailure.notMoved(HostSession.describe(error))
    }
    var workspace: [String: JSONValue] = [
      "id": .string(worktree.id), "name": .string(worktree.displayName.isEmpty ? worktree.repo : worktree.displayName),
    ]
    if !worktree.repo.isEmpty { workspace["project"] = .string(worktree.repo) }
    var takeOver: [String: JSONValue] = [
      "workspace": .object(workspace), "agents": .array(agents.prefix(50).map(JSONValue.string)),
    ]
    let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
    if !goal.isEmpty { takeOver["goal"] = .string(String(goal.prefix(4000))) }
    do {
      let reply = try await connection.request(
        "bots.takeOver",
        ["botId": .string(bot.id), "chat": .string(inHome ? "home" : "new"), "takeOver": .object(takeOver)],
        timeout: .seconds(60))
      guard let sessionId = reply["sessionId"]?.stringValue else { throw BotHandOverFailure.leftWithBot("") }
      return sessionId
    } catch let refusal as RPCError {
      // Only while it is still under the bot: a move the owner made meanwhile stands.
      var restore = worktree.placement
      restore["worktree"] = .string(worktree.selector)
      restore["ifParentWorkspace"] = .string(home)
      do {
        _ = try await connection.request("worktree.set", .object(restore))
      } catch let error as RPCError where error.message.contains("lineage_parent_changed") {
        throw BotHandOverFailure.movedSince(refusal.message)
      } catch {
        throw BotHandOverFailure.leftWithBot(refusal.message)
      }
      throw BotHandOverFailure.putBack(refusal.message)
    } catch let failure as BotHandOverFailure {
      throw failure
    } catch {
      // Unanswered: the bot may have been told and be working there, so it stays.
      throw BotHandOverFailure.leftWithBot(HostSession.describe(error))
    }
  }

  /// What each bot is for, by its id; empty when the host can't say.
  public func botPurposes() async -> [String: String] {
    let rows = (try? await connection.request("bots.roster", ["withoutChats": true]))?["bots"]?.arrayValue ?? []
    return Dictionary(
      rows.compactMap { row in row["id"]?.stringValue.flatMap { id in row["specialty"]?.stringValue.map { (id, $0) } } },
      uniquingKeysWith: { first, _ in first })
  }
}
