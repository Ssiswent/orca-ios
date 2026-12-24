import Foundation

/// Google accounts saved for agy on the desktop (`accounts.antigravityList`).
public struct AntigravityAccounts: Sendable, Equatable {
  public struct Account: Sendable, Equatable, Identifiable {
    public var id: String
    public var email: String?
    public var displayName: String?
    public var subject: String?
  }

  public var accounts: [Account]
  /// The one agy is signed in to now.
  public var activeId: String?
  /// The one picked for it, which its next launch may put back.
  public var selectedId: String?
  var hasCurrentLogin: Bool
  var loginUnread: Bool
  var restoresSelection: Bool

  init(_ json: JSONValue) throws {
    guard let accounts = json["accounts"]?.arrayValue else { throw RPCError.incompatibleReply(method: "accounts.antigravityList") }
    self.accounts = accounts.compactMap { account in
      guard let id = account["id"]?.stringValue, !id.isEmpty else { return nil }
      return Account(
        id: id, email: account["email"]?.stringValue, displayName: account["displayName"]?.stringValue,
        subject: account["subject"]?.stringValue)
    }
    activeId = json["activeAccountId"]?.stringValue
    selectedId = json["selectedAccountId"]?.stringValue
    hasCurrentLogin = json["currentAccount"]?.objectValue != nil
    loginUnread = json["currentAccount"]?["unread"]?.boolValue ?? false
    restoresSelection = json["restoresSelectionAtLaunch"]?.boolValue ?? false
  }

  /// A switch this phone made, until the stream shows it.
  public struct PendingSwitch: Sendable, Equatable {
    public var targetId: String?
    public var priorActiveId: String?

    public init(targetId: String?, priorActiveId: String?) {
      self.targetId = targetId
      self.priorActiveId = priorActiveId
    }
  }

  public struct Row: Sendable, Equatable, Identifiable {
    public enum Note: Sendable { case launchesUse, loginNow }

    public var id: String
    public var email: String?
    public var displayName: String?
    public var active: Bool
    /// Active and picked: choosing it would change nothing.
    public var current: Bool
    public var note: Note?
    public var usage: ProviderUsage?
    /// The live reading, not one kept for a while.
    public var usageIsLive: Bool
    public var fetching: Bool
  }

  public struct Section: Sendable, Equatable {
    public var rows: [Row] = []
    /// The live reading shows here, so it isn't repeated under the other agents.
    public var showsLiveUsage = false
    /// agy is signed out, or on a login that isn't saved.
    public var changed = false
    public var streamedActiveId: String?
    /// The desktop is on an account this list lacks: time to read the list again.
    public var missingActiveId: String?
  }

  /// antigravity-account-usage-view.ts resolveAntigravityAccountView.
  public static func section(_ listed: AntigravityAccounts?, snapshot: AccountsSnapshot, pending: PendingSwitch?) -> Section {
    let live = snapshot.antigravity.flatMap { $0.provider == "antigravity" ? $0 : nil }
    let unverifiable = live?.metadata.unverifiableOwner == true
    let streamed = unverifiable ? [] : snapshot.antigravityAccounts
    let streamedActive = streamed.first(where: \.active)?.id
    var section = Section(streamedActiveId: streamedActive)
    guard let listed, !listed.accounts.isEmpty else { return section }

    let awaiting = pending.map { streamedActive == $0.priorActiveId && streamedActive != $0.targetId } ?? false
    let switchedElsewhere = !streamed.isEmpty && !awaiting && streamedActive != listed.activeId
    let activeId = switchedElsewhere ? streamedActive : listed.activeId
    let selectedId = switchedElsewhere ? streamed.first(where: \.selected)?.id : listed.selectedId
    let activeListed = listed.accounts.contains { $0.id == activeId }
    if switchedElsewhere, let streamedActive, !activeListed { section.missingActiveId = streamedActive }

    let liveIsActive =
      live.map { live in
        !unverifiable && activeListed && (live.metadata.account.map { $0 == activeId } ?? true)
      } ?? false
    let liveShows = live.map { $0.hasUsageData || $0.status == "error" } ?? false
    section.showsLiveUsage = liveIsActive && liveShows

    // Until the desktop has read agy's login it can't tell whose it is, so nothing moved yet.
    let moved = !switchedElsewhere && !listed.loginUnread && listed.selectedId != nil && listed.activeId != listed.selectedId
    let launchesUse =
      moved && listed.restoresSelection && listed.activeId != nil && listed.accounts.contains { $0.id == listed.selectedId }
      ? listed.selectedId : nil
    section.changed = moved && (!listed.hasCurrentLogin || listed.activeId == nil)

    section.rows = listed.accounts.map { account in
      let active = account.id == activeId
      let stream = streamed.first { $0.id == account.id }
      let kept = stream?.usage.flatMap { $0.provider == "antigravity" && $0.hasUsageData ? $0 : nil }
      let showsLive = active && section.showsLiveUsage
      return Row(
        id: account.id, email: account.email, displayName: stream == nil ? account.displayName : stream?.displayName, active: active,
        current: active && (selectedId == nil || selectedId == account.id),
        note: account.id == launchesUse ? .launchesUse : launchesUse != nil && active ? .loginNow : nil,
        usage: showsLive ? live : kept, usageIsLive: showsLive,
        fetching: active && liveIsActive && live?.status == "fetching")
    }
    return section
  }
}

extension HostAPI {
  public func antigravityAccounts() async throws -> AntigravityAccounts {
    try AntigravityAccounts(try await connection.request("accounts.antigravityList", ["runtime": "host"]))
  }

  /// The desktop may be asking for its keychain, which waits on whoever is at it.
  public func selectAntigravityAccount(_ id: String) async throws -> AntigravityAccounts {
    try AntigravityAccounts(
      try await connection.request(
        "accounts.antigravitySelect", ["target": ["runtime": "host"], "accountId": .string(id)], timeout: .seconds(90)))
  }
}
