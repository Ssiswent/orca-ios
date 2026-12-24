import OrcaCore
import UIKit

/// The Settings rows that lead to what the bot can reach, what it knows and who it is shared with.
extension BotSettingsViewController {
  func accessRows(_ bot: Bot) -> [Row] { [] }
  func knowledgeSections(_ bot: Bot) -> [Section] { [] }
  func sharingSections(_ bot: Bot) -> [Section] { [] }
}
