import OrcaCore

/// "2 files edited · 4 commands", with the failures said apart.
extension TurnSummary {
  var words: String {
    let said = clauses.map { Self.words($0.category, $0.count) }
    let started: String? =
      switch workers {
      case 0: nil
      case 1: String(localized: "chat.turnSummary.worker", defaultValue: "1 worker")
      default: String(localized: "chat.turnSummary.workers", defaultValue: "\(String(workers)) workers")
      }
    return (said + [started].compactMap { $0 }).joined(separator: " · ")
  }

  var failedWords: String? {
    failed > 0 ? String(localized: "chat.turnSummary.failed", defaultValue: "\(String(failed)) failed") : nil
  }

  private static func words(_ category: ToolLine.Category, _ count: Int) -> String {
    let number = String(count)
    let one = count == 1
    switch category {
    case .fileChange:
      return one
        ? String(localized: "chat.turnSummary.fileEdited", defaultValue: "1 file edited")
        : String(localized: "chat.turnSummary.filesEdited", defaultValue: "\(number) files edited")
    case .read:
      return one
        ? String(localized: "chat.turnSummary.fileRead", defaultValue: "1 file read")
        : String(localized: "chat.turnSummary.filesRead", defaultValue: "\(number) files read")
    case .search:
      return one
        ? String(localized: "chat.turnSummary.search", defaultValue: "1 search")
        : String(localized: "chat.turnSummary.searches", defaultValue: "\(number) searches")
    case .listFiles:
      return one
        ? String(localized: "chat.turnSummary.folderListed", defaultValue: "1 folder listed")
        : String(localized: "chat.turnSummary.foldersListed", defaultValue: "\(number) folders listed")
    case .command:
      return one
        ? String(localized: "chat.turnSummary.command", defaultValue: "1 command")
        : String(localized: "chat.turnSummary.commands", defaultValue: "\(number) commands")
    case .webSearch:
      return one
        ? String(localized: "chat.turnSummary.webSearch", defaultValue: "1 web search")
        : String(localized: "chat.turnSummary.webSearches", defaultValue: "\(number) web searches")
    case .browser:
      return one
        ? String(localized: "chat.turnSummary.browserStep", defaultValue: "1 browser step")
        : String(localized: "chat.turnSummary.browserSteps", defaultValue: "\(number) browser steps")
    case .integration:
      return one
        ? String(localized: "chat.turnSummary.integrationCall", defaultValue: "1 integration call")
        : String(localized: "chat.turnSummary.integrationCalls", defaultValue: "\(number) integration calls")
    case .subagent:
      return one
        ? String(localized: "chat.turnSummary.agent", defaultValue: "1 agent")
        : String(localized: "chat.turnSummary.agents", defaultValue: "\(number) agents")
    case .plan: return String(localized: "chat.turnSummary.planUpdated", defaultValue: "plan updated")
    case .other:
      return one
        ? String(localized: "chat.turnSummary.tool", defaultValue: "1 tool")
        : String(localized: "chat.turnSummary.tools", defaultValue: "\(number) tools")
    }
  }
}
