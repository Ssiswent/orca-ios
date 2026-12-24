import Observation
import OrcaCore
import UIKit

/// "Open Orca" links on their way back to the sign-in that waits for them (connectors/connector-return-link.ts).
@MainActor
final class ConnectorReturns {
  static let shared = ConnectorReturns()
  private var waiting: [String: [String]] = [:]

  func wait(for source: String) { waiting[source] = [] }
  func stop(_ source: String) { waiting[source] = nil }

  /// A link nobody waits for is dropped.
  func receive(_ link: ConnectorReturnLink) {
    guard link.redeemable, let tokens = waiting[link.source], tokens.count < 8, !tokens.contains(link.token) else { return }
    waiting[link.source] = tokens + [link.token]
  }

  func next(_ source: String) -> String? {
    guard var tokens = waiting[source], !tokens.isEmpty else { return nil }
    let token = tokens.removeFirst()
    waiting[source] = tokens
    return token
  }
}

/// The one connector sign-in a bot's panel runs: its page opens in Orca's browser on the desktop, or in this phone's
/// where that can't show it (connectors/use-phone-connect-trip.ts).
@MainActor
@Observable
final class ConnectorTrip {
  enum Source: String { case linear, github, google }

  struct Page: Equatable {
    var url: String
    var id: String?
  }

  enum State: Equatable {
    case idle
    case waiting(since: Date, page: Page?, here: URL?)
    case linked(ConnectedAccount?)
    case failed(ConnectorFailure)
  }

  static let notRouted = "not_routed"
  static let onHost = "loopback_unavailable"

  private(set) var source: Source?
  private(set) var state = State.idle
  /// Google's, in this phone's browser: sends the address it ended on.
  private(set) var pasting = false
  @ObservationIgnored private unowned let route: BotRoute
  /// Every start and cancel bumps it, so an older wait's answers are dropped.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var googleFlow: String?
  @ObservationIgnored private var here = false
  /// The setup that shows; with none, an ended trip is forgotten so the next setup starts fresh.
  @ObservationIgnored private var shown: Source?

  private static let life: TimeInterval = 600
  private static let retry = Duration.seconds(2)

  init(route: BotRoute) { self.route = route }

  private var api: HostAPI { route.session.api }

  func state(of source: Source) -> State { self.source == source ? state : .idle }

  func show(_ source: Source) { shown = source }

  /// A sign-in only this phone holds ends with its setup; one on the desktop goes on there.
  func leave(_ source: Source) {
    if shown == source { shown = nil }
    guard self.source == source else { return }
    if case .waiting = state {
      if here || source == .google { cancel(source) }
    } else {
      state = .idle
    }
  }

  func cancel(_ source: Source) {
    guard self.source == source else { return }
    generation += 1
    end(source)
    state = .idle
  }

  private func end(_ source: Source) {
    if source == .google {
      if let flow = googleFlow { Task { [api] in await api.cancelGoogleSignIn(flowId: flow) } }
    } else {
      ConnectorReturns.shared.stop(source.rawValue)
      Task { [api] in await api.cancelConnect(source: source.rawValue) }
    }
    googleFlow = nil
    here = false
    pasting = false
  }

  private func begin(_ source: Source) -> Int {
    if case .waiting = state, let running = self.source, here || running == .google { end(running) }
    generation += 1
    self.source = source
    here = false
    pasting = false
    googleFlow = nil
    state = .waiting(since: Date(), page: nil, here: nil)
    return generation
  }

  private func show(page: Page? = nil, here: URL? = nil) {
    guard case .waiting(let since, _, _) = state else { return }
    state = .waiting(since: since, page: page, here: here)
  }

  private func finish(_ next: State, _ mine: Int) async {
    guard mine == generation, let source else { return }
    if case .linked = next {
      // Its page reads the account before it shows.
      switch source {
      case .linear: await route.connectors.rereadLinear()
      case .github: await route.connectors.rereadGitHub()
      case .google: await route.connectors.rereadGoogle()
      }
      guard mine == generation else { return }
    }
    ConnectorReturns.shared.stop(source.rawValue)
    googleFlow = nil
    here = false
    pasting = false
    state = shown == source ? next : .idle
  }

  private static func failure(_ error: Error) -> ConnectorFailure {
    error as? ConnectorFailure ?? ConnectorFailure(code: "failed", detail: (error as? RPCError)?.message)
  }

  /// Shows the page in Orca's browser in the bot's workspace; nil when it can't open there.
  private func openOnHost(_ url: String) async -> Page? {
    guard let worktree = route.bot?.homeWorktreeId else { return nil }
    do { return Page(url: url, id: try await api.openHostPage(worktreeId: worktree, url: url)) } catch { return nil }
  }

  private var opensHere: Bool { route.session.status?.supports(HostCapability.connectorSignInOnPhone) == true }

  // MARK: Linear and GitHub

  func start(_ source: Source, switchAccount: Bool) {
    let mine = begin(source)
    Task {
      do {
        let trip = try await api.startConnect(source: source.rawValue, switchAccount: switchAccount)
        guard mine == generation else { return }
        if let page = await openOnHost(trip.url) {
          guard mine == generation else { return }
          show(page: page)
          await follow(trip.tripId, mine)
        } else if mine == generation {
          await startHere(source, switchAccount: switchAccount, mine)
        }
      } catch {
        await finish(.failed(Self.failure(error)), mine)
      }
    }
  }

  private func follow(_ tripId: String, _ mine: Int) async {
    let until = Date().addingTimeInterval(Self.life)
    while mine == generation {
      let asked = Date()
      switch try? await api.waitConnect(tripId: tripId) {
      case .linked(let account?): return await finish(.linked(account), mine)
      case .linked(nil): return await finish(.failed(ConnectorFailure(code: Self.onHost)), mine)
      case .refused(let failure): return await finish(failure.code == "cancelled" ? .idle : .failed(failure), mine)
      case .waiting, nil: break
      }
      if Date() > until { return await finish(.failed(ConnectorFailure(code: "expired")), mine) }
      if -asked.timeIntervalSinceNow < 2 { try? await Task.sleep(for: Self.retry) }
    }
  }

  /// The trip again with its page in this phone's browser: "Open Orca" there brings its link back, which the desktop
  /// redeems as its own account.
  private func startHere(_ source: Source, switchAccount: Bool, _ mine: Int) async {
    let name = source.rawValue
    guard opensHere else {
      await api.cancelConnect(source: name)
      return await finish(.failed(ConnectorFailure(code: Self.notRouted)), mine)
    }
    do {
      let trip = try await api.startConnect(source: name, switchAccount: switchAccount, onPhone: true)
      guard mine == generation else { return }
      guard let url = ConnectorLink.target(trip.url) else {
        await api.cancelConnect(source: name)
        return await finish(.failed(ConnectorFailure(code: Self.notRouted)), mine)
      }
      ConnectorReturns.shared.wait(for: name)
      here = true
      show(here: url)
      UIApplication.shared.open(url, completionHandler: nil)
    } catch {
      return await finish(.failed(Self.failure(error)), mine)
    }
    let until = Date().addingTimeInterval(Self.life)
    while mine == generation {
      // Back from the browser, the connection may still be on its way.
      if route.online, let token = ConnectorReturns.shared.next(name) {
        do {
          let account = try await api.redeemConnect(source: name, token: token)
          return await finish(.linked(account), mine)
        } catch {
          let failure = Self.failure(error)
          // An older sign-in's link: the live one still waits.
          if !["expired", "wrong_account"].contains(failure.code) { return await finish(.failed(failure), mine) }
        }
      } else {
        if Date() > until { return await finish(.failed(ConnectorFailure(code: "expired")), mine) }
        try? await Task.sleep(for: .milliseconds(400))
      }
    }
  }

  // MARK: Google

  func start(_ ask: GoogleSignInAsk) {
    let mine = begin(.google)
    Task {
      do {
        var flow = try await api.startGoogleSignIn(ask)
        guard mine == generation else { return await api.cancelGoogleSignIn(flowId: flow.flowId) }
        googleFlow = flow.flowId
        let until = Date().addingTimeInterval(Self.life)
        var opened = false
        while mine == generation {
          switch flow.phase {
          case .signedIn: return await finish(.linked(nil), mine)
          case .cancelled: return await finish(.idle, mine)
          case .failed(let message, let code): return await finish(.failed(ConnectorFailure(code: code ?? "", detail: message)), mine)
          case .waiting(let page) where !opened:
            opened = true
            // On its own, so Google can answer while the page still opens.
            Task { await openGoogle(page, mine) }
          case .waiting, .starting: break
          }
          if Date() > until {
            await api.cancelGoogleSignIn(flowId: flow.flowId)
            return await finish(.failed(ConnectorFailure(code: "expired")), mine)
          }
          let asked = Date()
          do { flow = try await api.waitGoogleSignIn(flow) } catch let refusal as RPCError {
            return await finish(.failed(ConnectorFailure(code: "", detail: refusal.message)), mine)
          } catch {}
          if -asked.timeIntervalSinceNow < 2 { try? await Task.sleep(for: Self.retry) }
        }
      } catch {
        await finish(.failed(ConnectorFailure(code: "", detail: (error as? RPCError)?.message)), mine)
      }
    }
  }

  private func openGoogle(_ url: String, _ mine: Int) async {
    let page = await openOnHost(url)
    guard mine == generation else { return }
    if let page {
      show(page: page)
    } else if opensHere, let target = ConnectorLink.target(url, on: ConnectorLink.google) {
      here = true
      pasting = true
      show(here: target)
      UIApplication.shared.open(target, completionHandler: nil)
    } else {
      end(.google)
      await finish(.failed(ConnectorFailure(code: Self.notRouted)), mine)
    }
  }

  func paste(_ address: String) async throws {
    guard let googleFlow else { return }
    try await api.finishGoogleSignIn(flowId: googleFlow, address: address)
  }
}
