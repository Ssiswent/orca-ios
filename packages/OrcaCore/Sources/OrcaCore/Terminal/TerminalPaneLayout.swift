import Foundation

/// Which terminals share the screen and how. Mirrors `mobile-terminal-pane-layout.ts` in stablyai/orca, by tab
/// rather than by terminal, so a tab whose terminal the host restarted keeps its pane.
public enum TerminalPaneLayout: String, Sendable, CaseIterable {
  case auto
  case sideBySide = "side-by-side"
  case stacked

  public static let columnsMinWidth = 600.0

  /// A phone held upright only splits into rows; columns of it are too narrow to read.
  public static func fitsSideBySide(windowWidth: Double) -> Bool { windowWidth >= columnsMinWidth }

  public func isSideBySide(width: Double, height: Double, windowWidth: Double) -> Bool {
    switch self {
    case .auto: width >= Self.columnsMinWidth && width > height
    case .sideBySide: Self.fitsSideBySide(windowWidth: windowWidth)
    case .stacked: false
    }
  }

  /// The tabs on screen: the pair while it holds the active one, else the active one beside what is left of it.
  public static func visible(active: String, pair: [String]?, open: [String]) -> [String] {
    let left = (pair ?? []).filter(open.contains)
    if left.contains(active) { return left.count == 2 ? left : [active] }
    return [active] + left.prefix(1)
  }
}
