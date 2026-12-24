import Observation
import OrcaCore
import UIKit

/// A computer's automations, read once for every page over them (use-automation-catalog.ts).
@Observable @MainActor
final class AutomationsModel {
  let session: HostSession
  private(set) var rows: [Automation] = []
  private(set) var loaded = false
  /// The rows are the ones a read before this launch left.
  private(set) var isSaved = false
  /// Bumps on every list read, so run history reads again beside it.
  private(set) var revision = 0
  private(set) var busy = false
  /// Why the last action or read failed.
  private(set) var failure: Error?
  /// Where projects are set up, for an automation's Project line.
  private(set) var targets: AutomationTargets?
  @ObservationIgnored private var readFailed = false
  @ObservationIgnored private var reading: Task<Void, Never>?
  @ObservationIgnored private var readAgain = false
  @ObservationIgnored private var changes: Task<Void, Never>?
  @ObservationIgnored private var wasConnected = false

  private static let page = "automations"

  init(session: HostSession) {
    self.session = session
    guard let kept = session.api.kept(Self.page) else { return }
    Task {
      let saved = try? await kept.automations()
      let places = try? await kept.automationTargets()
      guard !loaded, let saved else { return }
      (rows, loaded, isSaved) = (saved, true, true)
      if targets == nil { targets = places }
    }
  }

  isolated deinit { changes?.cancel() }

  var connected: Bool { session.connectionState == .connected }
  var disabled: Bool { !connected || busy }
  func row(_ id: String) -> Automation? { rows.first { $0.id == id } }

  /// Reads the list on every connect and keeps it current while a page is held.
  func follow() {
    if connected, !wasConnected { load() }
    wasConnected = connected
    guard changes == nil else { return }
    let events = session.hostEvents()
    changes = Task { [weak self] in
      for await event in events where event["type"]?.stringValue == "automationsChanged" { self?.load() }
    }
  }

  func load(explicit: Bool = false) { Task { await read(explicit: explicit) } }

  /// An explicit refresh clears the action failure it was asked under once a fresh list lands.
  func read(explicit: Bool = false) async {
    guard connected else { return }
    // A read already out may predate what this one is for, so it runs once more.
    if let reading {
      readAgain = true
      return await reading.value
    }
    let task = Task {
      repeat {
        readAgain = false
        await fetch(explicit: explicit)
      } while readAgain
    }
    reading = task
    await task.value
    reading = nil
  }

  private func fetch(explicit: Bool) async {
    do {
      rows = try await session.api.keeping(Self.page).automations()
      loaded = true
      isSaved = false
      revision += 1
      if explicit || readFailed { failure = nil }
      readFailed = false
    } catch {
      if connected {
        failure = error
        readFailed = true
      }
    }
    if targets == nil { targets = try? await session.api.keeping(Self.page).automationTargets() }
  }

  /// One host action at a time; its failure shows on the page, or goes to `onFailure`.
  func perform(onFailure: ((Error) -> Void)? = nil, _ work: @escaping @MainActor () async throws -> Void) {
    guard !disabled else { return }
    busy = true
    failure = nil
    readFailed = false
    Task {
      do {
        try await work()
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        if let onFailure { onFailure(error) } else { failure = error }
      }
      busy = false
      await read()
    }
  }

  func toggle(_ automation: Automation, enabled: Bool, onFailure: ((Error) -> Void)? = nil) {
    guard !disabled else { return }
    // The switch shows what was asked until the computer answers.
    func put(_ row: Automation) {
      if let index = rows.firstIndex(where: { $0.id == automation.id }) { rows[index] = row }
    }
    var asked = automation
    asked.enabled = enabled
    put(asked)
    perform(onFailure: onFailure) { [self] in
      do {
        if let updated = try await session.api.setAutomation(automation, enabled: enabled) { put(updated) }
      } catch {
        put(automation)
        throw error
      }
    }
  }

  func delete(_ automation: Automation, then: @escaping () -> Void) {
    perform { [self] in
      try await session.api.deleteAutomation(automation)
      rows.removeAll { $0.id == automation.id }
      then()
    }
  }

  func forgetFailure() { failure = nil }

  /// An automation's project by its repository's name, as desktop's list names it (use-automation-project-names.ts).
  func project(_ automation: Automation) -> String? {
    let context = automation.runContext
    let matches = session.repos.filter { $0.id == context?.repoId ?? automation.projectId }
    let repo = matches.first { ($0.executionHostId ?? $0.connectionId.map { "ssh:\($0)" } ?? "local") == context?.hostId } ?? matches.first
    if let name = repo?.displayName, !name.isEmpty { return name }
    return context?.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
      ?? targets?.setup(of: automation)?.label
  }
}

/// A scope's runs, newest first, a page at a time (use-automation-runs.ts).
@Observable @MainActor
final class AutomationRunHistory {
  let model: AutomationsModel
  /// The automation they belong to; nil for every automation's.
  let automationId: String?
  private(set) var runs: [AutomationRun] = []
  private(set) var cursor: String?
  private(set) var loading = false
  private(set) var loaded = false
  private(set) var error: String?
  @ObservationIgnored private var unreadable = false
  @ObservationIgnored private var revision = -1

  init(model: AutomationsModel, automationId: String?) {
    self.model = model
    self.automationId = automationId
  }

  /// Reads again beside every read of the list.
  func follow() {
    guard model.connected, model.loaded, revision != model.revision, !loading else { return }
    revision = model.revision
    load()
  }

  func load(more: Bool = false) {
    let automation = automationId.flatMap(model.row)
    guard model.connected, !loading, !more || cursor != nil, automationId == nil || automation != nil else { return }
    loading = true
    let api = model.session.api
    let oldest = more ? nil : runs.last
    var next = more ? cursor : nil
    Task {
      var read = more ? runs : []
      var skipped = more && unreadable
      do {
        // A second read goes as far back as the first did.
        repeat {
          let page = try await api.automationRuns(of: automation, cursor: next)
          let fresh = Set(page.runs.map(\.id))
          read = read.filter { !fresh.contains($0.id) } + page.runs
          skipped = skipped || page.unreadable
          next = page.nextCursor
        } while next != nil && oldest.map { oldest in (read.last?.scheduledFor ?? 0) > oldest.scheduledFor } == true
        runs = read
        cursor = next
        unreadable = skipped
        error = nil
        loaded = true
      } catch {
        self.error = AutomationPresentation.failure(error)
      }
      loading = false
      follow()
    }
  }

  /// The host no longer keeps the run: a whole reading of its time doesn't have it.
  func dropped(_ run: AutomationRun) -> Bool {
    guard loaded, !loading, error == nil, !unreadable, !runs.contains(where: { $0.id == run.id }) else { return false }
    return cursor == nil || (runs.last.map { $0.scheduledFor < run.scheduledFor } ?? false)
  }
}
