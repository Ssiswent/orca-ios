import Observation
import OrcaCore
import UIKit

/// Names typed that a host hasn't taken yet.
@MainActor
@Observable
final class NameDrafts {
  static let shared = NameDrafts()
  fileprivate(set) var words: [String: String] = [:]

  /// The rename waiting on a workspace, when it says something other than the name it has.
  func unsaved(_ worktree: Worktree, on session: HostSession) -> String? {
    let draft = words[Self.key(workspace: worktree.id, on: session)]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return draft.isEmpty || draft == worktree.displayName ? nil : draft
  }

  static func key(workspace id: String, on session: HostSession) -> String { "workspace:\(session.host.id):\(id)" }
}

/// Asks for a name and stays until the host has taken it (use-draft-rename-sheet.ts). While the host is away it
/// can't be saved, and what was typed is there the next time.
@MainActor
struct NamePrompt {
  let session: HostSession
  /// Names what is being named, so its text isn't offered for something else.
  let draftKey: String
  var title: String
  var hint: String?
  var current: String
  var save = String(localized: "common.save", defaultValue: "Save")
  var field: (UITextField) -> Void = { _ in }
  /// Once the field is on screen, to select part of it.
  var shown: (UITextField) -> Void = { _ in }
  var allows: (String) -> Bool = { _ in true }
  /// The host already has this name, though its reply never came.
  var isTaken: (String) -> Bool = { _ in false }
  var failure: (Error) -> String
  /// Throws what the prompt then says; the same name isn't sent.
  var write: (String) async throws -> Void


  private enum State: Equatable {
    case fresh
    case failed(String)
    case unconfirmed(String)
  }

  func present(from presenter: UIViewController?) { present(from: presenter, .fresh) }

  private func present(from presenter: UIViewController?, _ state: State) {
    guard let presenter else { return }
    var state = state
    let alert = UIAlertController(title: title, message: hint, preferredStyle: .alert)
    var watch: Task<Void, Never>?
    let typed = { [weak alert] in alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    alert.addAction(
      UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel) { _ in
        watch?.cancel()
        let waits = if case .unconfirmed = state { true } else { !isOnline }
        NameDrafts.shared.words[draftKey] = waits && typed() != current ? typed() : nil
      })
    let send = UIAlertAction(
      title: { if case .failed = state { String(localized: "common.retry", defaultValue: "Retry") } else { save } }(), style: .default
    ) { [weak presenter] _ in
      watch?.cancel()
      let name = typed()
      guard name != current || state != .fresh else {
        NameDrafts.shared.words[draftKey] = nil
        return
      }
      NameDrafts.shared.words[draftKey] = name
      Task {
        do {
          try await write(name)
          if NameDrafts.shared.words[draftKey] == name { NameDrafts.shared.words[draftKey] = nil }
          Haptics.select()
        } catch let error as ConnectionError {
          switch error {
          case .notSent: present(from: presenter, .fresh)
          case .interrupted, .timedOut: present(from: presenter, .unconfirmed(name))
          default: present(from: presenter, .failed(failure(error)))
          }
        } catch {
          present(from: presenter, .failed(failure(error)))
        }
      }
    }
    alert.addAction(send)
    alert.preferredAction = send
    let refresh = { [weak alert, weak send] in
      send?.isEnabled = isOnline && allows(typed()) && { if case .unconfirmed = state { false } else { true } }()
      let host = session.name
      let says: String? =
        switch state {
        case .unconfirmed:
          String(
            format: String(
              localized: "hostMutation.renameUnconfirmed", defaultValue: "Not confirmed yet. Orca checks the name when %1$@ is back."), host)
        case _ where !isOnline:
          String(
            format: String(
              localized: "hostMutation.renameOffline", defaultValue: "%1$@ is offline. Your text stays here until you can save."), host)
        case .failed(let words): words
        case .fresh: hint
        }
      if alert?.message != says { alert?.message = says }
    }
    alert.addTextField { field in
      field.text = NameDrafts.shared.words[draftKey] ?? current
      field.returnKeyType = .done
      self.field(field)
      field.addAction(UIAction { _ in refresh() }, for: .editingChanged)
    }
    refresh()
    presenter.topPresenter.present(alert, animated: true) { [weak alert] in
      if let field = alert?.textFields?.first { shown(field) }
    }
    watch = Task { [weak alert] in
      for await online in Observations({ session.connectionState == .connected }) {
        guard !Task.isCancelled, alert != nil else { return }
        if online, case .unconfirmed(let name) = state {
          // The list that says whether it took arrives a moment after the connection.
          for _ in 0..<10 where !isTaken(name) {
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
          }
          if isTaken(name) {
            NameDrafts.shared.words[draftKey] = nil
            alert?.dismiss(animated: true)
            return
          }
          state = .fresh
        }
        refresh()
      }
    }
  }

  private var isOnline: Bool { session.connectionState == .connected }
}
