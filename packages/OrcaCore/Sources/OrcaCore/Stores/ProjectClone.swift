import Foundation
import Observation

/// One host's clone (use-project-clone.ts). It outlives the page that started it: leaving only stops watching.
@MainActor @Observable
public final class ProjectClone {
  public enum State: Equatable {
    case idle
    case cloning(name: String, since: Date)
    case failed(name: String, message: String, target: CloneTarget)
    /// The answer never came. Git may still be writing there, so trying again would only find the folder taken.
    case lost(name: String)
  }

  public private(set) var state = State.idle
  public private(set) var canCancel = false
  public private(set) var isCancelling = false
  public private(set) var cancelUnconfirmed = false
  /// The project, when a clone lands.
  @ObservationIgnored public var onLanded: ((Repo) -> Void)?

  @ObservationIgnored private var operationId: String?
  /// Which start's answer still counts.
  @ObservationIgnored private var running: UUID?
  /// The host said it had already ended, before its answer arrived.
  @ObservationIgnored private var sawFinish = false

  public init() {}

  public var isRunning: Bool { running != nil }

  public func start(_ target: CloneTarget, name: String, api: HostAPI, cancellable: Bool) {
    guard running == nil else { return }
    let id = UUID()
    running = id
    sawFinish = false
    operationId = cancellable ? id.uuidString.lowercased() : nil
    canCancel = cancellable
    isCancelling = false
    cancelUnconfirmed = false
    state = .cloning(name: name, since: Date())
    let operationId = operationId
    Task {
      do {
        let repo = try await api.clone(target, operationId: operationId)
        guard running == id else { return }
        reset()
        if let repo { onLanded?(repo) }
      } catch {
        guard running == id else { return }
        if (error as? ConnectionError)?.leavesOutcomeUnknown == true, !sawFinish {
          running = nil
          state = .lost(name: name)
        } else if (error as? ConnectionError)?.leavesOutcomeUnknown == true {
          reset()
        } else {
          reset()
          state = .failed(
            name: name, message: (error as? RPCError)?.message ?? error.localizedDescription, target: target)
        }
      }
    }
  }

  public func cancel(api: HostAPI) async {
    guard let operationId, !isCancelling else { return }
    isCancelling = true
    cancelUnconfirmed = false
    let outcome = await api.cancelClone(operationId)
    guard self.operationId == operationId else { return }
    isCancelling = false
    switch outcome {
    case .cancelled: reset()
    case .finished where running == nil: reset()
    // Its own answer is on the way and says which project it became.
    case .finished: sawFinish = true
    case .unconfirmed: cancelUnconfirmed = true
    }
  }

  /// Forgets a failure or a lost clone.
  public func dismiss() {
    if running == nil { reset() }
  }

  private func reset() {
    running = nil
    operationId = nil
    canCancel = false
    isCancelling = false
    cancelUnconfirmed = false
    state = .idle
  }
}
