import OrcaCore
import UIKit

/// The Settings rows that lead to what the bot can reach, what it knows and who it is shared with.
extension BotSettingsViewController {
  func accessRows(_ bot: Bot) -> [Row] {
    [
      .value(
        title: String(localized: "bots.tools.title", defaultValue: "Tools"),
        subtitle: route.tools.failed
          ? String(localized: "bots.settings.readFailed", defaultValue: "Couldn’t load")
          : route.tools.line(agent: BotRowText.agentName(bot.agent)) ?? " ", navigates: true
      ) { [weak self] in self?.open(.tools) },
      .value(
        title: String(localized: "bots.skills.title", defaultValue: "Skills"),
        value: route.home.skills.map {
          $0.sourceCount > 0 ? String($0.sourceCount) : String(localized: "bots.settings.none", defaultValue: "None")
        }, navigates: true
      ) { [weak self] in self?.open(.skills) }
    ]
  }

  func knowledgeSections(_ bot: Bot) -> [Section] {
    [
      Section(
        header: String(localized: "bots.settings.soulAndMemory", defaultValue: "Soul and memory"),
        rows: [
          .value(title: String(localized: "bots.soul.title", defaultValue: "Soul"), navigates: true) { [weak self] in
            self?.open(.soul)
          },
          .value(
            title: String(localized: "bots.memory.title", defaultValue: "Memory"),
            value: route.home.topics.map {
              String(localized: "bots.settings.memoryFiles", defaultValue: "\($0.topics.count + 1) files")
            }, navigates: true
          ) { [weak self] in self?.open(.memory) },
        ])
    ]
  }

  func sharingSections(_ bot: Bot) -> [Section] { [] }
}
