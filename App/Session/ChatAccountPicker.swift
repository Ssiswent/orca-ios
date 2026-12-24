import OrcaCore
import UIKit

/// A chat's Switch account: its agent's logins on the computer, with how much each has left
/// (MobileChatProviderAccountSheet.tsx, MobileAntigravityChatAccountSheet.tsx). Without a login to pick, or
/// for one to sign in again, the computer's Accounts page opens instead.
@MainActor
enum ChatAccountPicker {
  static func open(agent: String, session: HostSession, sessionId: String, from controller: UIViewController, accounts: @escaping () -> Void) {
    guard session.connectionState == .connected else { return accounts() }
    if agent == "antigravity" { return openAntigravity(session: session, sessionId: sessionId, from: controller) }
    guard agent == "claude" || agent == "codex" else { return accounts() }
    let api = session.api
    Task { [weak controller] in
      guard let snapshot = try? await api.accounts() else { return accounts() }
      let order = try? await api.accountOrder()
      let arranged = order.map(snapshot.arranged) ?? snapshot
      let saved = agent == "claude" ? arranged.claude : arranged.codex
      guard let controller, !saved.accounts.isEmpty else { return accounts() }
      let name = UsageCopy.providerName(agent)
      let sheet = TaskSheetViewController(
        title: String(localized: "chat.usageLimit.providerAccounts", defaultValue: "\(name) account")
      ) { sheet in
        [
          TaskSheetSection(
            footer: String(
              localized: "chat.usageLimit.providerAccountsNote",
              defaultValue: "Changes the account for every \(name) chat on this computer."),
            rows: rows(saved, agent: agent) { [weak sheet] pick in
              sheet?.dismiss(animated: true) {
                switch pick {
                case .signIn: accounts()
                case .login(let id): select(api, agent: agent, id: id, in: saved)
                }
              }
            })
        ]
      }
      controller.presentTaskSheet(sheet)
    }
  }

  private enum Pick {
    case login(String?)
    case signIn
  }

  private static func rows(_ saved: ProviderAccounts, agent: String, pick: @escaping (Pick) -> Void) -> [TaskSheetRow] {
    let selected = saved.selectedAccountId
    let system = TaskSheetRow(
      title: String(localized: "accounts.screen.default", defaultValue: "System default"),
      subtitle: usage(saved.systemDefaultUsage(provider: agent).usage), selected: selected == nil,
      action: selected == nil ? nil : { pick(.login(nil)) })
    return [system]
      + saved.accounts.map { account in
        let title = account.primaryLabel
        let isOut = saved.isSignedOut(account)
        let details = [
          title == account.email ? nil : account.email,
          agent == "codex" ? HostAccountsViewController.codexDetail(account, among: saved.accounts) : nil,
          isOut ? String(localized: "accounts.screen.signedOut", defaultValue: "Signed out") : usage(saved.usage(of: account).usage),
        ]
        return TaskSheetRow(
          title: title, subtitle: details.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
          selected: account.id == selected,
          action: isOut ? { pick(.signIn) } : account.id == selected ? nil : { pick(.login(account.id)) })
      }
  }

  private static func usage(_ usage: ProviderUsage?) -> String? {
    guard let usage, let used = usage.fullestPercent else { return nil }
    if let until = usage.outUntil, until > Date().timeIntervalSince1970 * 1000 {
      return String(localized: "chat.usageLimit.accountOutUntil", defaultValue: "Out until \(ChatNoticeWords.clock(until))")
    }
    let shown = min(100, max(0, used))
    switch UsagePercentageDisplay.current {
    case .used:
      return String(
        format: String(localized: "chat.usageLimit.accountPercentUsed", defaultValue: "%1$@%% used"), "\(Int(shown.rounded()))")
    case .remaining:
      return String(
        format: String(localized: "accounts.usage.percentLeft", defaultValue: "%1$@%% left"), "\(Int((100 - shown).rounded()))")
    }
  }

  private static func select(_ api: HostAPI, agent: String, id: String?, in saved: ProviderAccounts) {
    Task {
      do {
        try await api.selectAccount(provider: agent, accountId: id, in: saved)
      } catch {
        fail(String(localized: "accounts.screen.switchFailed", defaultValue: "Could not switch account"), error)
      }
    }
  }

  private static func fail(_ title: String, _ error: Error) {
    let reason = (error as? RPCError)?.message ?? error.localizedDescription
    Toast.shared.show(reason.isEmpty ? title : "\(title) \(reason)", kind: .error, lines: 3)
  }

  private static func openAntigravity(session: HostSession, sessionId: String, from controller: UIViewController) {
    let api = session.api
    let failed = String(localized: "accounts.screen.antigravitySwitchFailed", defaultValue: "Antigravity account update failed.")
    let unnamed = String(localized: "accounts.screen.antigravitySaved", defaultValue: "Saved Google account")
    Task { [weak controller] in
      let listed: AntigravityAccounts
      do { listed = try await api.antigravityAccounts() } catch { return fail(failed, error) }
      guard let controller, !listed.accounts.isEmpty else { return }
      let selected = listed.selectedId ?? listed.activeId
      let sheet = TaskSheetViewController(title: String(localized: "chat.usageLimit.accounts", defaultValue: "Accounts")) { sheet in
        let rows = listed.accounts.map { account in
          let title = [account.displayName, account.email].compactMap { $0 }.first { !$0.isEmpty } ?? unnamed
          return TaskSheetRow(
            title: title, subtitle: account.email == title ? nil : account.email, selected: account.id == selected,
            action: account.id == selected
              ? nil
              : { [weak sheet] in
                sheet?.dismiss(animated: true)
                Task {
                  do {
                    // The chat may have moved on since the switch was offered.
                    guard ChatOptions(try await api.chatOptions(sessionId: sessionId)).canSwitchAntigravityAccount else {
                      Toast.shared.show(
                        String(
                          localized: "chat.usageLimit.accountUnavailable",
                          defaultValue: "This chat cannot move to another account. Hand it off to another agent instead."), lines: 3)
                      return
                    }
                    _ = try await api.selectAntigravityAccount(account.id)
                    Toast.shared.show(
                      String(
                        format: String(
                          localized: "accounts.screen.antigravitySwitched",
                          defaultValue: "Switched to %1$@. New chats use it now. Chats running a turn switch at their next message."),
                        title), lines: 3, seconds: 4)
                  } catch { fail(failed, error) }
                }
              })
        }
        return [TaskSheetSection(rows: rows)]
      }
      controller.presentTaskSheet(sheet)
    }
  }
}
