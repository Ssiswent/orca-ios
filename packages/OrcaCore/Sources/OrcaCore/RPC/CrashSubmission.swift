import Foundation

/// A crash report as the person reads it under Details, and as it is sent after their tap
/// (diagnostics/crash/mobile-crash-report.ts).
public enum CrashSubmission {
  static let maxNotes = 8000
  static let maxText = 64_000
  private static let cut = "\n\n[Crash report truncated to fit feedback endpoint limits.]"

  /// The person's words go under the report's opening lines, ahead of the stack that a limit would cut first.
  public static func text(_ report: String, notes: String = "") -> String {
    let parts = report.split(separator: "\n\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
    var blocks = ["[Crash Report]", parts[0]]
    let words = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    if !words.isEmpty {
      var kept = ConnectionLogRedaction.redact(String(words.prefix(maxNotes * 2)))
      if kept.count > maxNotes { kept = kept.prefix(maxNotes - 3) + "..." }
      // Indented, so what is typed can't pass for a section of the report.
      let lines = kept.split(whereSeparator: \.isNewline).map { "  \($0)" }
      blocks.append((["User notes:", "--- begin user notes ---"] + lines + ["--- end user notes ---"]).joined(separator: "\n"))
    }
    if parts.count > 1, !parts[1].isEmpty { blocks.append(parts[1]) }
    let text = blocks.joined(separator: "\n\n")
    guard text.utf8.count > maxText else { return text }
    return ConnectionDiagnosticsSubmission.clamp(text, maxText - cut.utf8.count) + cut
  }

  /// Tells one crash from another of its kind; nil when there is no stack to tell by.
  public static func signature(reason: String, facts: [String], stack: String) -> String? {
    guard !stack.isEmpty else { return nil }
    let hash = ([reason] + facts + [stack]).joined(separator: "\0").utf8.reduce(into: UInt64(14_695_981_039_346_656_037)) { hash, byte in
      hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
    }
    return String(hash, radix: 16)
  }

  /// Nil once it was sent; otherwise what went wrong.
  public static func submit(
    _ text: String, appVersion: String, osRelease: String, device: String, session: URLSession = .shared
  ) async -> String? {
    await OrcaFeedback.post(
      text, type: "crash", appVersion: appVersion, platform: "ios", osRelease: osRelease, device: device, session: session)
  }
}
