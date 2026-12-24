import Foundation
import Observation

/// The agents shared with the accounts of the paired desktops (phone-shared-agents.ts). This phone reaches each agent's
/// host itself, over the relay with its own key, so they keep working while the desktop is off.
@MainActor
@Observable
public final class SharedAgents {
  /// One share as its desktop lists it, with this phone's line to its host once it has a key.
  public struct Row: Identifiable {
    public let pairedHostId: UUID
    public let listing: SharedAgentListing
    public let session: HostSession?

    public var id: String { listing.shareId }
    @MainActor public var isLive: Bool { session?.connectionState == .connected }
    /// The agent as its own host describes it.
    @MainActor public var bot: Bot? { session?.bot(id: listing.botId) }
    @MainActor public var name: String { bot?.name ?? listing.botName }
    @MainActor public var face: Bot { bot ?? Bot(face: .object([:]), id: listing.botId, name: listing.botName) }
  }

  private var agents: [SharedAgent] = []
  private var sessions: [String: HostSession] = [:]
  /// Listed, but its host hasn't given this phone a key yet: shown, not reachable.
  private var awaiting: [UUID: [SharedAgentListing]] = [:]
  private var requestsByHost: [UUID: [SharedAgentRequest]] = [:]
  /// Desktops whose account can share with teammates.
  private var offering: Set<UUID> = []

  @ObservationIgnored private let store: SharedAgentStore
  @ObservationIgnored private let dialer: any WebSocketDialer
  @ObservationIgnored private let clientId: String
  @ObservationIgnored private var loaded = false
  @ObservationIgnored private var foreground = true
  @ObservationIgnored private var watches: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var followed: [UUID: (session: HostSession, task: Task<Void, Never>)] = [:]
  @ObservationIgnored private var follows: [UUID: (again: Bool, task: Task<Void, Never>)] = [:]
  /// Shares whose key was refused since they last connected: asked for again at once only the first time.
  @ObservationIgnored private var refused: Set<String> = []

  public init(
    clientId: String, storage: any SecretStorage = KeychainStorage(account: "shared-agents"),
    dialer: any WebSocketDialer = URLSessionWebSocketDialer()
  ) {
    self.clientId = clientId
    self.dialer = dialer
    store = SharedAgentStore(storage: storage)
  }

  // MARK: What screens read

  public func rows(on pairedHostId: UUID) -> [Row] {
    agents.filter { $0.pairedHostId == pairedHostId }.map {
      Row(pairedHostId: pairedHostId, listing: SharedAgentListing($0), session: sessions[$0.shareId])
    } + (awaiting[pairedHostId] ?? []).map { Row(pairedHostId: pairedHostId, listing: $0, session: nil) }
  }

  public func row(shareId: String, on pairedHostId: UUID) -> Row? {
    rows(on: pairedHostId).first { $0.id == shareId }
  }

  public func requests(on pairedHostId: UUID) -> [SharedAgentRequest] { requestsByHost[pairedHostId] ?? [] }

  /// False while unknown.
  public func offersSharing(_ pairedHostId: UUID) -> Bool { offering.contains(pairedHostId) }

  // MARK: Lifecycle

  /// Opens the kept shares. Safe to call again after the Keychain was locked.
  public func load() {
    guard !loaded, let kept = try? store.load() else { return }
    loaded = true
    agents = kept
    for agent in kept { open(agent) }
  }

  /// Follows a paired desktop's list from now on: it says so when its shares change.
  public func follow(_ session: HostSession) {
    let id = session.host.id
    followed[id]?.task.cancel()
    let events = session.hostEvents()
    followed[id] = (
      session,
      Task { [weak self, weak session] in
        for await event in events where ["ready", "botsChanged"].contains(event["type"]?.stringValue) {
          guard let self, let session else { return }
          await self.sync(session)
        }
      }
    )
  }

  /// A desktop this phone no longer pairs with takes the keys it got with it.
  public func forget(pairedHostId: UUID) {
    followed.removeValue(forKey: pairedHostId)?.task.cancel()
    awaiting[pairedHostId] = nil
    requestsByHost[pairedHostId] = nil
    offering.remove(pairedHostId)
    drop(agents.filter { $0.pairedHostId == pairedHostId })
  }

  /// Keys in the Keychain for agents whose desktop this phone no longer pairs with: removing it couldn't
  /// write them out (host-credentials/host-credential-cleanup.ts).
  public struct Leftovers: Sendable, Equatable {
    public var count = 0
    /// The Keychain didn't say, so there may be some.
    public var unreadable = false
    public var isEmpty: Bool { count == 0 && !unreadable }

    public init(count: Int = 0, unreadable: Bool = false) {
      self.count = count
      self.unreadable = unreadable
    }
  }

  public func leftovers(pairedWith hosts: Set<UUID>) -> Leftovers {
    guard let kept = try? store.load() else { return Leftovers(unreadable: true) }
    return Leftovers(count: kept.count { !hosts.contains($0.pairedHostId) })
  }

  /// Writes them out again; what still stands is the answer.
  @discardableResult
  public func clearLeftovers(pairedWith hosts: Set<UUID>) -> Leftovers {
    load()
    let left = leftovers(pairedWith: hosts)
    guard loaded, !left.isEmpty else { return left }
    drop(agents.filter { !hosts.contains($0.pairedHostId) })
    save()
    return leftovers(pairedWith: hosts)
  }

  public func revive(_ reason: RevivalReason) {
    load()
    for session in sessions.values { session.revive(reason) }
  }

  public func setParked(_ parked: Bool) async {
    for session in sessions.values { await session.setParked(parked) }
  }

  public func setForeground(_ foreground: Bool) {
    self.foreground = foreground
    for session in sessions.values { session.setForeground(foreground) }
  }

  /// Accept or Decline, through the desktop. False when it didn't take it.
  public func answer(_ request: SharedAgentRequest, on pairedHostId: UUID, accept: Bool) async -> Bool {
    guard let session = followed[pairedHostId]?.session,
      (try? await session.api.answerSharedAgent(shareId: request.shareId, accept: accept)) == true
    else { return false }
    requestsByHost[pairedHostId]?.removeAll { $0.id == request.id }
    await sync(session)
    return true
  }

  // MARK: Following a desktop

  /// One read of a desktop at a time, two would each ask its hosts for a key; one asked for meanwhile runs after it.
  func sync(_ session: HostSession) async {
    let id = session.host.id
    if let running = follows[id] {
      follows[id]?.again = true
      return await running.task.value
    }
    let task = Task {
      while follows[id]?.again == true {
        follows[id]?.again = false
        await read(session)
      }
      follows[id] = nil
    }
    follows[id] = (true, task)
    await task.value
  }

  private func read(_ session: HostSession) async {
    load()
    // Away or older, it says nothing about the shares kept.
    guard loaded else { return }
    let list: SharedAgentsList?
    do { list = try await session.api.sharedAgents() } catch { return }
    let id = session.host.id
    guard followed[id] != nil else { return }
    if list == nil { offering.remove(id) } else { offering.insert(id) }
    requestsByHost[id] = list?.requests ?? []
    let shares = list?.shares ?? []
    let listed = Set(shares.map(\.shareId))
    drop(agents.filter { $0.pairedHostId == id && !listed.contains($0.shareId) })
    var waiting: [SharedAgentListing] = []
    for share in shares {
      let kept = agents.first { $0.shareId == share.shareId }
      // Two desktops of one account list the same shares; the first one's key serves.
      if let kept, kept.pairedHostId != id { continue }
      if var kept, !kept.needsKey(nowMs: Date().timeIntervalSince1970 * 1000) {
        kept.botName = share.botName
        kept.ownerName = share.ownerName
        keep(kept)
      } else if let agent = await provision(share, kept: kept, through: session), followed[id] != nil {
        keep(agent)
        open(agent)
      } else if kept == nil {
        waiting.append(share)
      }
    }
    if awaiting[id] ?? [] != waiting { awaiting[id] = waiting }
  }

  private func provision(_ share: SharedAgentListing, kept: SharedAgent?, through session: HostSession) async -> SharedAgent? {
    let ask = SharedAgentAsk(keeping: kept)
    guard
      let grant = try? await session.api.connection.request("sharedBots.phone.provision", ask.params(shareId: share.shareId))
    else { return nil }
    return ask.accept(grant, share: share, on: session.host.id, sessionId: kept?.sessionId ?? UUID())
  }

  // MARK: Lines to the agents' hosts

  private func open(_ agent: SharedAgent) {
    let shareId = agent.shareId
    watches[shareId]?.cancel()
    sessions[shareId]?.stop()
    let session = HostSession(sharedAgent: agent, clientId: clientId, dialer: dialer) { [weak self] relay, resume in
      Task { @MainActor in
        guard let self, var kept = self.agents.first(where: { $0.shareId == shareId }), kept.deviceKey == agent.deviceKey
        else { return }
        kept.relay = relay
        kept.resume = resume
        // Installing a credential spent it.
        kept.invite = nil
        self.keep(kept)
      }
    }
    sessions[shareId] = session
    session.setForeground(foreground)
    session.start()
    watches[shareId] = Task { [weak self] in
      var live = false
      for await state in await session.api.connection.base.states() {
        guard let self, !Task.isCancelled else { return }
        switch state {
        case .connected:
          live = true
          self.refused.remove(shareId)
        case .authFailed, .relayUnavailable:
          return self.keyRefused(shareId)
        default:
          // Stopping a share closes its line: the desktop's list says whether this was that.
          if live, let desktop = self.followed[agent.pairedHostId]?.session { Task { await self.sync(desktop) } }
          live = false
        }
      }
    }
  }

  /// Nothing kept reaches the host any more: the share waits for a new key, if the desktop still lists it.
  private func keyRefused(_ shareId: String) {
    guard let agent = agents.first(where: { $0.shareId == shareId }) else { return }
    drop([agent])
    awaiting[agent.pairedHostId, default: []].append(SharedAgentListing(agent))
    if refused.insert(shareId).inserted, let desktop = followed[agent.pairedHostId]?.session { Task { await sync(desktop) } }
  }

  // MARK: Keeping

  private func keep(_ agent: SharedAgent) {
    guard let index = agents.firstIndex(where: { $0.shareId == agent.shareId }) else {
      agents.append(agent)
      return save()
    }
    guard agents[index] != agent else { return }
    agents[index] = agent
    save()
  }

  private func drop(_ gone: [SharedAgent]) {
    guard !gone.isEmpty else { return }
    let ids = Set(gone.map(\.shareId))
    for id in ids {
      watches.removeValue(forKey: id)?.cancel()
      let session = sessions.removeValue(forKey: id)
      session?.stop()
      session?.discardCache()
    }
    agents.removeAll { ids.contains($0.shareId) }
    save()
  }

  private func save() {
    guard loaded else { return }
    try? store.save(agents)
  }
}

extension SharedAgentListing {
  init(_ agent: SharedAgent) {
    shareId = agent.shareId
    botId = agent.botId
    botName = agent.botName
    ownerName = agent.ownerName
    environmentId = agent.environmentId
  }
}
