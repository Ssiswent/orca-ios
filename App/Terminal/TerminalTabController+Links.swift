import GhosttyKit
import GhosttyTerminal
import OrcaCore
import UIKit

extension TerminalTabController {
  // MARK: Tapped links

  /// Opens what is printed under a tap: a link a program wrote, an address, or a path to a file on the host.
  /// False leaves the tap to the terminal.
  func openLink(at point: CGPoint) -> Bool {
    guard model?.phase == .live, let grid = hostGrid, cellPixels.width > 0 else { return false }
    let col = Int(point.x * scale / cellPixels.width)
    let row = Int(point.y * scale / cellPixels.height)
    let screen = TerminalScreenText(session.readViewportText() ?? "", cols: grid.cols, rows: grid.rows)
    if let uri = writtenLink(row: row, col: col, on: screen) ?? printedLink(at: point, row: row, on: screen) {
      if let url = URL(string: uri), url.isFileURL {
        openPath(url.path(percentEncoded: false), at: point)
      } else if let url = URL(string: uri) {
        open(url, at: point)
      }
      return true
    }
    switch screen.link(row: row, col: col) {
    case .url(let text):
      guard let url = URL(string: text) else { return false }
      open(url, at: point)
      return true
    case .path(let path):
      openPath(path, at: point)
      return true
    case nil:
      return false
    }
  }

  /// A hyperlink from the snapshot (OSC 8), as long as the text it was on is still there.
  private func writtenLink(row: Int, col: Int, on screen: TerminalScreenText) -> String? {
    guard let model, let top = scrollTop else { return nil }
    let link = model.links.first { $0.row == top + row && col >= $0.startCol && col < $0.endCol }
    guard let link, linkLabels[link.row * 10_000 + link.startCol] == screen.text(row: row, from: link.startCol, to: link.endCol) else {
      return nil
    }
    return link.uri
  }

  /// A hyperlink printed since (OSC 8), which only the emulator knows: it names the link under a pointer held with
  /// Command. It also finds addresses in plain text, which are read here instead.
  private func printedLink(at point: CGPoint, row: Int, on screen: TerminalScreenText) -> String? {
    guard let surface = terminal.surface, screen.rows.indices.contains(row) else { return nil }
    hoveredLink = nil
    // Shift keeps the pointer from a program that follows the mouse.
    surface.sendMousePos(x: point.x, y: point.y, modifiers: surface.isMouseCaptured ? [.super_, .shift] : .super_)
    let link = hoveredLink
    surface.sendMousePos(x: -1, y: -1, modifiers: [])
    hoveredLink = nil
    guard let link, !screen.text(row: row, from: 0, to: .max).contains(link) else { return nil }
    return link
  }

  /// Notes what the links on screen read, just after a snapshot is drawn.
  func noteLinkLabels() {
    linkLabels = [:]
    guard let model, !model.links.isEmpty, let grid = hostGrid, let top = scrollTop else { return }
    let screen = TerminalScreenText(session.readViewportText() ?? "", cols: grid.cols, rows: grid.rows)
    for link in model.links where link.row >= top && link.row < top + screen.rows.count {
      linkLabels[link.row * 10_000 + link.startCol] = screen.text(row: link.row - top, from: link.startCol, to: link.endCol)
    }
  }

  /// Follows the browser preference, asking beside the link itself.
  func open(_ url: URL, at point: CGPoint) {
    linkAnchor.frame = CGRect(origin: view.convert(point, from: terminal), size: CGSize(width: 1, height: 1))
    if let onOpenLink, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
      onOpenLink(url, linkAnchor)
    } else {
      links.open(url, from: self, anchor: linkAnchor)
    }
  }

  private func openPath(_ path: String, at point: CGPoint) {
    guard !resolvingPath, let model else { return }
    resolvingPath = true
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    let bare = path.replacing(/(:\d+){1,2}$/, with: "")
    Task { [weak self, api, worktreeId, handle] in
      let found = try? await api.resolvePath(worktreeId: worktreeId, pathText: bare, terminal: (handle, model.cwd))
      guard let self else { return }
      self.resolvingPath = false
      guard let found else {
        // Nothing there: the tap does what it would have done anywhere else.
        self.tapThrough(at: point)
        return
      }
      self.onOpenFile?(found)
    }
  }

  private func tapThrough(at point: CGPoint) {
    if let surface = terminal.surface, surface.isMouseCaptured {
      surface.sendMousePos(x: point.x, y: point.y, modifiers: [])
      surface.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, modifiers: [])
      surface.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, modifiers: [])
    } else {
      terminal.toggleSoftwareKeyboard()
    }
  }

  /// A link the emulator opens itself, such as one Command-clicked with a pointer.
  func terminalShouldHandleOpenURL(_ url: String, kind: TerminalOpenURLKind) -> Bool {
    guard let link = URL(string: url), ["http", "https"].contains(link.scheme?.lowercased() ?? "") else { return false }
    open(link, at: CGPoint(x: terminal.bounds.midX, y: terminal.bounds.midY))
    return true
  }
}

extension ResolvedPath {
  /// Shows what a tapped path led to, on the workspace's own stack.
  @MainActor
  func open(in session: HostSession, worktreeId: String, from presenter: UIViewController) {
    let next: UIViewController =
      switch self {
      case .worktree(let id, _, true): FileExplorerViewController(session: session, worktreeId: id)
      case .worktree(let id, let path, false): FilePreviewViewController(session: session, worktreeId: id, path: path)
      case .absolute(let grant):
        FilePreviewViewController(session: session, worktreeId: worktreeId, path: grant.absolutePath, artifact: grant)
      }
    presenter.navigationController?.pushViewController(next, animated: true)
  }
}
