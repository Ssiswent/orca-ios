import Foundation

/// The threads of a MetricKit call stack tree as text, the crashed one first. Frames name a binary, its UUID
/// and an offset, which is what a dSYM needs and holds nothing of the user's.
public enum CrashStack {
  public static func text(_ json: Data, maxFrames: Int = 64, maxThreads: Int = 4) -> String {
    guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let stacks = root["callStacks"] as? [[String: Any]]
    else { return "" }
    let blamed = { (stack: [String: Any]) in stack["threadAttributed"] as? Bool == true }
    let ordered = stacks.filter(blamed) + stacks.filter { !blamed($0) }
    return ordered.prefix(maxThreads).enumerated().map { index, stack in
      var lines = [blamed(stack) ? "Crashed thread:" : "Thread \(index):"]
      var frames = stack["callStackRootFrames"] as? [[String: Any]] ?? []
      while let frame = frames.first, lines.count <= maxFrames {
        let binary = frame["binaryName"] as? String ?? "?"
        let uuid = (frame["binaryUUID"] as? String).map { " \($0)" } ?? ""
        let offset = (frame["offsetIntoBinaryTextSegment"] as? NSNumber)?.stringValue ?? "?"
        lines.append("\(lines.count - 1)  \(binary)\(uuid) +\(offset)")
        frames = frame["subFrames"] as? [[String: Any]] ?? []
      }
      return lines.joined(separator: "\n")
    }.joined(separator: "\n\n")
  }
}
