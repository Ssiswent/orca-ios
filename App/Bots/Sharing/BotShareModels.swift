import Observation
import OrcaCore
import UIKit

/// A bot's live link as its desktop's Orca account has it (use-phone-bot-share-link.ts); with `shareId`, that one link
/// of the bot's, an older build's included.
@MainActor
@Observable
final class BotShareLinkModel {
  enum Read: Equatable {
    case loading
    case read(BotShareLink?)
    case offline(String?)
    /// The desktop is signed out of Orca, or its sign-in needs renewing.
    case signIn
  }

  private(set) var read = Read.loading
  @ObservationIgnored private let api: HostAPI
  @ObservationIgnored private let botId: String
  @ObservationIgnored private let shareId: String?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var online = false

  init(api: HostAPI, botId: String, shareId: String? = nil) {
    self.api = api
    self.botId = botId
    self.shareId = shareId
  }

  var link: BotShareLink? { if case .read(let link) = read { link } else { nil } }

  /// Reads whenever the desktop comes back; what was read stays shown meanwhile.
  func follow(online: Bool) {
    guard online != self.online else { return }
    self.online = online
    if online { load() }
  }

  func set(_ link: BotShareLink?) {
    generation += 1
    read = .read(link)
  }

  func reread() {
    read = .loading
    load()
  }

  private func load() {
    generation += 1
    let mine = generation
    Task {
      let next: Read
      do {
        let shares = try await api.botShares(botId: botId)
        if let shareId {
          next = shares.first { $0.id == shareId }.map { .read(BotShareLink($0)) }
            ?? .offline(String(localized: "bots.share.linkNoLongerAvailable", defaultValue: "This share link is no longer available."))
        } else {
          next = .read(BotShareLink.of(botId: botId, among: shares))
        }
      } catch {
        switch BotShareError.code(of: error) {
        case .signIn?, .reconnect?: next = .signIn
        case nil: next = .offline(nil)
        default: next = .offline(BotShareText.error(error))
        }
      }
      if mine == generation { read = next }
    }
  }
}

/// What a Publish or Update link would send, built on the bot's desktop from the picks on screen
/// (use-phone-bot-share-candidate.ts).
@MainActor
@Observable
final class BotShareBuilder {
  /// `last`: a bot with a live link starts from what it was last published with; `defaults`: one without starts with
  /// memory off; `local`: the link isn't read yet.
  enum Start { case last, defaults, local }

  private(set) var candidate: BotShareCandidate?
  private(set) var selection = BotShareSelection()
  private(set) var note = ""
  private(set) var building = false
  private(set) var error: String?
  private var builtFrom: BotShareSelection?
  @ObservationIgnored private let api: HostAPI
  @ObservationIgnored private let botId: String
  @ObservationIgnored private var begin: Start?
  @ObservationIgnored private var current = Start.local
  @ObservationIgnored private var noteEdited = false
  @ObservationIgnored private var generation = 0
  /// This sheet's skill listing on the bot's desktop, kept for its picks and never shared with another.
  @ObservationIgnored private let skillsSession = UUID()

  init(api: HostAPI, botId: String) {
    self.api = api
    self.botId = botId
  }

  /// The shown candidate was built from the picks on screen, so Publish never sends other picks.
  var committed: Bool { candidate != nil && !building && error == nil && builtFrom == selection }

  /// Starts building once the desktop answers; a link read after a first local build builds again from its last picks.
  func follow(_ read: BotShareLinkModel.Read, online: Bool) {
    if case .read(let link) = read { current = link == nil ? .defaults : .last } else { current = .local }
    guard online else { return }
    if begin == nil {
      begin = current
    } else if begin == .local, current == .last, selection == BotShareSelection() {
      begin = .last
      candidate = nil
    } else if candidate == nil, error == nil, !building {
      // Built nothing before the desktop went away.
    } else {
      return
    }
    building = true
    let start = begin ?? .local
    Task { await build(BotShareSelection(), from: start) }
  }

  func setNote(_ text: String) {
    noteEdited = true
    note = text
  }

  func select(_ next: BotShareSelection) {
    selection = next
    Task { await build(next, from: current == .local ? .local : .defaults, reuseSkills: true) }
  }

  /// The same picks with the skills listed again, as a publish that expired needs.
  func again(note: String) async -> BotShareCandidate? {
    await build(selection, from: current == .local ? .local : .defaults, note: note)
  }

  func rebuild() {
    let source: Start = candidate == nil && begin == .last ? .last : current == .local ? .local : .defaults
    Task { await build(selection, from: source) }
  }

  @discardableResult
  private func build(
    _ next: BotShareSelection, from start: Start, note: String? = nil, reuseSkills: Bool = false
  ) async -> BotShareCandidate? {
    generation += 1
    let mine = generation
    building = true
    error = nil
    let source: BotShareSource =
      start == .last ? .last : .picks(next, setupNote: note ?? self.note, localOnly: start == .local, reuseSkills: reuseSkills)
    do {
      let prepared = try await api.prepareBotShare(botId: botId, from: source, session: skillsSession)
      guard mine == generation else { return nil }
      building = false
      if let last = prepared.last {
        selection = last.selection
        if !noteEdited { self.note = last.setupNote }
      }
      builtFrom = prepared.last?.selection ?? next
      candidate = prepared.candidate
      return prepared.candidate
    } catch {
      guard mine == generation else { return nil }
      building = false
      self.error = BotShareText.error(error)
      return nil
    }
  }
}

/// "Sign in to publish": the desktop's own Orca sign-in, approved in this phone's browser (use-host-orca-sign-in.ts).
@MainActor
@Observable
final class HostOrcaSignIn {
  enum State: Equatable { case idle, waiting, failed(String) }

  private(set) var state = State.idle
  @ObservationIgnored private let api: HostAPI
  @ObservationIgnored private let onSignedIn: () -> Void
  @ObservationIgnored private var flowId: String?
  /// The flow whose page was opened here, so it opens once.
  @ObservationIgnored private var opened: String?
  /// Bumped by every start and cancel, so a start answered after a cancel is cancelled, not followed.
  @ObservationIgnored private var attempt = 0

  init(api: HostAPI, onSignedIn: @escaping () -> Void) {
    self.api = api
    self.onSignedIn = onSignedIn
  }

  isolated deinit { drop() }

  func start() {
    attempt += 1
    let mine = attempt
    state = .waiting
    let api = api
    Task { [weak self] in
      do {
        let flow = try await api.startOrcaSignIn()
        guard let self, mine == self.attempt else { return await api.cancelOrcaSignIn(flow.id) }
        self.flowId = flow.id
        self.follow(flow, mine)
      } catch {
        guard let self, mine == self.attempt else { return }
        self.state = .failed((error as? RPCError)?.message ?? "")
      }
    }
  }

  func cancel() {
    attempt += 1
    drop()
    state = .idle
  }

  private func drop() {
    guard let flowId else { return }
    self.flowId = nil
    let api = api
    Task { await api.cancelOrcaSignIn(flowId) }
  }

  private func follow(_ first: OrcaSignInFlow, _ mine: Int) {
    let api = api
    // Leaving the page drops the flow, so the wait never keeps this alive.
    Task { [weak self] in
      var flow = first
      while self?.goesOn(flow, mine) == true {
        if let next = try? await api.awaitOrcaSignIn(flow) { flow = next } else { try? await Task.sleep(for: .seconds(2)) }
      }
    }
  }

  /// Shows where the sign-in is; false once there is nothing more to wait for.
  private func goesOn(_ flow: OrcaSignInFlow, _ mine: Int) -> Bool {
    guard mine == attempt else { return false }
    switch flow.refusal {
    case .otherSite?:
      drop()
      state = .failed(
        String(
          localized: "bots.share.signInOtherSite",
          defaultValue: "The computer sent a sign-in link for another site, so it wasn’t opened."))
      return false
    case .needsCode?:
      drop()
      state = .failed("")
      return false
    case nil: break
    }
    switch flow.phase {
    case .signedIn:
      flowId = nil
      state = .idle
      onSignedIn()
      return false
    case .cancelled:
      flowId = nil
      state = .idle
      return false
    case .failed(let reason, let code):
      flowId = nil
      state = .failed(Self.words(code) ?? reason)
      return false
    case .waiting(let url):
      if let url, opened != flow.id {
        opened = flow.id
        UIApplication.shared.open(url, completionHandler: nil)
      }
      return true
    }
  }

  private static func words(_ code: String?) -> String? {
    guard code == "orcaAccountOrgNotApproved" else { return nil }
    return String(
      localized: "hostCopy.orcaAccountOrgNotApproved",
      defaultValue: "This device is managed by your organization. Sign in with an account belonging to an approved organization.")
  }
}
