import Foundation

/// The desktop's terminal preferences a phone's terminal follows. Older hosts leave some out, which means the
/// desktop's defaults. Mirrors `terminal-host-settings.ts` in stablyai/orca.
public struct TerminalHostSettings: Sendable, Equatable {
  /// The desktop allows more; a phone holds one buffer per open terminal.
  static let phoneRowsLimit = 10_000

  public var scrollbackRows = 5000
  /// What ends a word for a double tap.
  public var wordSeparator = " ()[]{}',\"`"
  public var scrollsOnInput = true
  public var copyTrimsGutter = true

  public init() {}

  init(_ settings: JSONValue?) {
    if let rows = settings?["terminalScrollbackRows"]?.doubleValue, rows.isFinite {
      scrollbackRows = Int(min(max(rows.rounded(.down), 1000), Double(Self.phoneRowsLimit)))
    }
    wordSeparator = settings?["terminalWordSeparator"]?.stringValue ?? wordSeparator
    scrollsOnInput = settings?["terminalScrollOnUserInput"]?.boolValue ?? scrollsOnInput
    copyTrimsGutter = settings?["terminalCopyTrimsGutter"]?.boolValue ?? copyTrimsGutter
  }

  /// Drops the indent every line of a selection shares, which is an agent's frame and not the text's.
  public static func trimmingGutter(_ selection: String) -> String {
    var lines = selection.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    let gutter = lines.compactMap { line -> Int? in
      let indent = line.prefix { $0 == " " }.count
      return indent < line.count ? indent : nil
    }.min() ?? 0
    guard gutter > 0 else { return selection }
    for index in lines.indices { lines[index] = String(lines[index].dropFirst(gutter)) }
    return lines.joined(separator: "\n")
  }
}

extension HostAPI {
  public func terminalHostSettings() async throws -> TerminalHostSettings {
    TerminalHostSettings(try await connection.request("settings.get", [:])["settings"])
  }
}
