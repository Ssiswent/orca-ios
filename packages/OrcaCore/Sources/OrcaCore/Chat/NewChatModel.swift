import Foundation

/// The model and effort last picked by hand in a chat, which that agent's next new chat on the same host starts
/// with. A host told nothing leaves it to the agent, and Claude Code then takes its own default.
public enum NewChatModel {
  private static let key = "orca.newChatModels"

  public static func options(agent: String, host: UUID, in defaults: UserDefaults = .standard) -> [String: String] {
    (defaults.dictionary(forKey: key)?[place(agent, host)] as? [String: String]) ?? [:]
  }

  /// `picked` is the option just chosen; the other of the pair is what the chat runs on now.
  public static func remember(
    _ picked: String, _ value: String, running options: ChatOptions?, agent: String, host: UUID, in defaults: UserDefaults = .standard
  ) {
    guard picked == "model" || picked == "effort", !value.isEmpty else { return }
    guard let model = picked == "model" ? value : options?.model, !model.isEmpty else { return }
    var saved = ["model": model]
    if picked == "effort" {
      saved["effort"] = value
    } else if let effort = options?.effort, options?.models.first(where: { $0.id == model })?.efforts.contains(where: { $0.id == effort }) == true {
      saved["effort"] = effort
    }
    var all = defaults.dictionary(forKey: key) ?? [:]
    all[place(agent, host)] = saved
    defaults.set(all, forKey: key)
  }

  private static func place(_ agent: String, _ host: UUID) -> String { host.uuidString + "/" + agent }
}
