import OrcaCore
import UIKit

/// The Google and Composio setup cards. Each draws from the host's record, so another device's answer moves it on.
extension ChatViewController {
  private typealias Look = ChatCardLook

  /// One of a setup's further options, as its sheet lists it.
  private struct Option {
    var id: String
    var title: String
    var detail: String?
    var destructive = false
  }

  private func rows(_ options: [Option], _ press: @escaping (String, UIView) -> Void) -> [ChatCardSheet.Row] {
    options.map { option in
      guard let detail = option.detail else { return .action(option.title, destructive: option.destructive) { press(option.id, $0) } }
      return .entry(.icon(.chevronRight), .muted, title: option.title, detail: detail, value: nil, open: { [weak self] in
        if let view = self?.view { press(option.id, view) }
      })
    }
  }

  private static var moreOptions: String { String(localized: "chat.card.moreOptions", defaultValue: "More options") }
  private static var connect: String { String(localized: "tasks.tasksCreateDrawers.connect", defaultValue: "Connect") }

  // MARK: Google

  private static let modes = ["do-it-for-me", "guide-here", "guide-browser"]
  /// Three or more names make a button too long, so it says Sign in again.
  private static let allowNamesUpTo = 2

  private func serviceNames(_ services: [GoogleSetupRun.Service]) -> String { services.map(serviceName).formatted(.list(type: .and)) }

  private func serviceName(_ service: GoogleSetupRun.Service) -> String {
    switch service {
    case .gmail: String(localized: "chat.botCards.google.choice.gmail", defaultValue: "Gmail")
    case .calendar: String(localized: "chat.botCards.google.choice.calendar", defaultValue: "Calendar")
    case .files: String(localized: "chat.botCards.google.choice.files", defaultValue: "Drive, Docs and Sheets")
    }
  }

  private func stepTitle(_ step: GoogleSetupRun.Step, _ run: GoogleSetupRun) -> String {
    switch step {
    case .account: String(localized: "chat.botCards.google.step.account", defaultValue: "Sign in to Google")
    case .project: String(localized: "chat.botCards.google.step.project", defaultValue: "Create a project")
    case .apis: String(localized: "chat.botCards.google.step.apis", defaultValue: "Turn on \(serviceNames(run.services))")
    case .branding: String(localized: "chat.botCards.google.step.branding", defaultValue: "Set up Google’s sign-in screen")
    case .links: String(localized: "chat.botCards.google.step.links", defaultValue: "Add your app’s links")
    case .publish: String(localized: "chat.botCards.google.step.publish", defaultValue: "Publish the app")
    case .client: String(localized: "chat.botCards.google.step.client", defaultValue: "Create the app’s key")
    case .connect: String(localized: "chat.botCards.google.step.connect", defaultValue: "Connect and check")
    }
  }

  private func stepNotes(_ step: GoogleSetupRun.Step, _ kind: String?) -> [String] {
    switch step {
    case .account, .connect: return []
    case .project:
      return [
        String(localized: "chat.botCards.google.notes.project.account", defaultValue: "Check the account at the top right is the one you want."),
        String(localized: "chat.botCards.google.notes.project.create", defaultValue: "Click <b>Create</b>. The name doesn’t matter."),
      ]
    case .apis:
      return [
        String(localized: "chat.botCards.google.notes.apis.project", defaultValue: "Check the project at the top is the one you just made."),
        String(localized: "chat.botCards.google.notes.apis.enable", defaultValue: "Click <b>Next</b>, then <b>Enable</b>."),
      ]
    case .branding:
      let audience =
        switch kind {
        case "personal": String(localized: "chat.botCards.google.notes.branding.isExternal", defaultValue: "Audience <b>External</b>")
        case "work": String(localized: "chat.botCards.google.notes.branding.isInternal", defaultValue: "Audience <b>Internal</b>")
        default:
          String(
            localized: "chat.botCards.google.notes.branding.isEither", defaultValue: "Audience <b>External</b> for Gmail, <b>Internal</b> for work")
        }
      return [
        String(localized: "chat.botCards.google.notes.branding.begin", defaultValue: "Click <b>Get started</b>"),
        String(localized: "chat.botCards.google.notes.branding.app", defaultValue: "App name <b>Orca</b>"),
        String(
          localized: "chat.botCards.google.notes.branding.emails", defaultValue: "Your own email for <b>support</b> and <b>contact</b>"), audience,
        String(localized: "chat.botCards.google.notes.branding.accept", defaultValue: "Tick <b>I agree</b>, then <b>Create</b>"),
      ]
    case .links:
      return [
        String(
          localized: "chat.botCards.google.notes.links.domain",
          defaultValue: "Under <b>App domain</b>, paste the home page and privacy policy links."),
        String(localized: "chat.botCards.google.notes.links.authorized", defaultValue: "Under <b>Authorized domains</b>, add the domain."),
        String(localized: "chat.botCards.google.notes.links.save", defaultValue: "Click <b>Save</b>."),
      ]
    case .publish:
      return [
        String(localized: "chat.botCards.google.notes.publish.publish", defaultValue: "Click <b>Publish app</b>, then <b>Confirm</b>."),
        String(localized: "chat.botCards.google.notes.publish.why", defaultValue: "A published app keeps you signed in past 7 days."),
      ]
    case .client:
      return [
        String(
          localized: "chat.botCards.google.notes.client.type", defaultValue: "Application type: <b>Desktop app</b>, then <b>Create</b>."),
        String(
          localized: "chat.botCards.google.notes.client.agent",
          defaultValue: "If you see <b>Use this client for an AI-powered agent</b>, tick it."),
        String(localized: "chat.botCards.google.notes.client.download", defaultValue: "Click <b>Download JSON</b>. Orca saves the key."),
      ]
    }
  }

  private func blockerWords(_ blocker: GoogleSetupBlocker, _ run: GoogleSetupRun) -> String {
    let services = serviceNames(blocker.services)
    let email = blocker.email ?? "", signedIn = blocker.signedIn ?? "", wanted = blocker.wanted ?? ""
    switch blocker.kind {
    case "stopped":
      guard let reason = blocker.reason else { return String(localized: "chat.botCards.google.blocker.stopped", defaultValue: "Setup stopped.") }
      return String(localized: "chat.botCards.google.blocker.stoppedWhy", defaultValue: "Setup stopped: \(reason)")
    case "paused":
      return String(localized: "chat.botCards.google.blocker.pausedHere", defaultValue: "Paused here. Everything so far is saved.")
    case "needs-user":
      if let note = blocker.note { return note }
      let step = stepTitle(blocker.step ?? .account, run)
      return String(localized: "chat.botCards.google.blocker.yourTurn", defaultValue: "Your turn: \(step).")
    case "no-key": return String(localized: "chat.botCards.google.blocker.noKey", defaultValue: "Orca needs the app’s key first.")
    case "key-gone":
      return String(
        localized: "chat.botCards.google.blocker.keyGone", defaultValue: "This app’s key no longer works: it was removed in Google Cloud.")
    case "key-other-project":
      let key = blocker.keyProject ?? "", project = blocker.project ?? ""
      return String(
        localized: "chat.botCards.google.blocker.keyOtherProject", defaultValue: "The saved key is for project \(key), not \(project).")
    case "other-account":
      return String(
        localized: "chat.botCards.google.blocker.otherAccount", defaultValue: "You signed in as \(signedIn); this setup was for \(wanted).")
    case "signed-out": return String(localized: "chat.botCards.google.blocker.signedOut", defaultValue: "The sign-in for \(email) ended.")
    case "needs-permission":
      return String(
        localized: "chat.botCards.google.blocker.needsPermission",
        defaultValue: "Almost there: allow \(services). Google shows a box for each one; tick them all.")
    case "api-off":
      return String(localized: "chat.botCards.google.blocker.apiOff", defaultValue: "\(services) is turned off in Google Cloud.")
    case "admin-blocked":
      return String(localized: "chat.botCards.google.blocker.adminBlocked", defaultValue: "Your company’s Google admin blocked \(services).")
    default: return String(localized: "chat.botCards.google.blocker.checkFailed", defaultValue: "Orca couldn’t check \(services).")
    }
  }

  private func actionWords(_ action: GoogleSetupBlocker.Action) -> String {
    let email = action.email ?? ""
    let again = String(localized: "chat.botCards.google.action.signInAgain", defaultValue: "Sign in again")
    switch action.id {
    case "make-new-key": return String(localized: "chat.botCards.google.action.makeNewKey", defaultValue: "Make a new key")
    case "import-key": return String(localized: "chat.botCards.google.action.importKey", defaultValue: "Import a key file")
    case "allow":
      let services = serviceNames(action.services)
      return action.services.count > Self.allowNamesUpTo
        ? again : String(localized: "chat.botCards.google.action.allow", defaultValue: "Allow \(services)")
    case "continue-without": return String(localized: "chat.botCards.google.action.continueWithout", defaultValue: "Continue without them")
    case "keep-account": return String(localized: "chat.botCards.google.action.keep", defaultValue: "Keep \(email)")
    case "sign-in-again":
      return email.isEmpty ? again : String(localized: "chat.botCards.google.action.signInAs", defaultValue: "Sign in as \(email)")
    case "turn-on": return String(localized: "chat.botCards.google.action.turnOn", defaultValue: "Turn on")
    case "copy-for-admin": return String(localized: "chat.botCards.google.action.copyForAdmin", defaultValue: "Copy for your admin")
    case "check-again": return String(localized: "chat.botCards.google.action.checkAgain", defaultValue: "Check again")
    case "continue": return String(localized: "chat.botCards.google.action.continue", defaultValue: "Continue")
    case "start-over": return String(localized: "chat.botCards.google.action.startOver", defaultValue: "Start over")
    case "let-me": return Self.letMe
    default: return Self.done
    }
  }

  private static var letMe: String { String(localized: "chat.botCards.google.letMe", defaultValue: "Let me do this one") }
  private static var done: String { String(localized: "chat.botCards.google.done", defaultValue: "Done") }

  private var canSignInToGoogle: Bool { onGoogleSignIn != nil && cards.supports(HostCapability.googlePhoneSignIn) }

  /// What a press on a blocker's button does here; nil when only the computer can.
  private func repair(_ action: GoogleSetupBlocker.Action, _ run: GoogleSetupRun) -> String? {
    if action.id == "sign-in-again", canSignInToGoogle, (action.email ?? run.account) == run.account { return "signIn" }
    return action.answer(run) != nil || ["copy-for-admin", "check-again"].contains(action.id) ? "fix:\(action.id)" : nil
  }

  /// The buttons that get a stuck setup going, and what only the computer can do.
  private func repairs(_ blocker: GoogleSetupBlocker?, _ run: GoogleSetupRun, _ key: String) -> (options: [Option], note: String?) {
    let pressed = (blocker?.actions ?? []).map { ($0, repair($0, run)) }
    let elsewhere = pressed.first { $0.1 == nil }.map { action, _ in
      let words = actionWords(action)
      return String(localized: "chat.botCards.google.action.orOnComputer", defaultValue: "\(words) in Orca on your computer")
    }
    return (pressed.compactMap { action, id in id.map { Option(id: $0, title: actionWords(action)) } }, cards.notes[key] ?? elsewhere)
  }

  private func googleTitle(_ run: GoogleSetupRun, _ face: GoogleSetupRun.Face, _ bot: String) -> String {
    switch face {
    case .path: String(localized: "chat.botCards.google.connectTitle", defaultValue: "Connect Google")
    case .account: String(localized: "chat.botCards.google.account.which", defaultValue: "Which Google account?")
    case .services: String(localized: "chat.botCards.google.services.canUse", defaultValue: "What can \(bot) use?")
    case .stuck(let blocker) where blocker.kind == "paused": String(localized: "chat.botCards.google.paused", defaultValue: "Google setup is paused")
    case .step(let step, _): stepTitle(step, run)
    case .connect(let blocker?) where blocker.kind == "other-account":
      String(localized: "chat.botCards.google.connect.whichAccount", defaultValue: "Which account should \(bot) use?")
    case .connect(_?): String(localized: "chat.botCards.google.connect.signIn", defaultValue: "Sign in to Google")
    case .connect(nil): String(localized: "chat.botCards.google.connect.finish", defaultValue: "Sign in to finish")
    case .progress, .stuck, .connected, .stopped: Self.settingUp
    }
  }

  private static var settingUp: String { String(localized: "chat.botCards.google.progress.heading", defaultValue: "Setting up Google") }

  private func stepCount(_ run: GoogleSetupRun) -> String {
    let steps = run.shownSteps
    let open = steps.firstIndex { run.status($0) != "done" }
    return "\(open.map { $0 + 1 } ?? steps.count)/\(steps.count)"
  }

  private func googlePicks(_ key: String, _ run: GoogleSetupRun) -> Set<String> {
    cards.picks[key] ?? Set((run.answeredServices ?? [.gmail, .calendar]).map(\.rawValue))
  }

  func googleLook(_ item: TranscriptItem, _ setup: GoogleSetupCard) -> ChatCardLook {
    guard let bot = cards.bot(setup.botId)?.name else { return finishOnComputer(composio: false) }
    guard let reading = cards.googleSetup(setup.botId) else { return Look(mark: .source("google"), title: Self.settingUp) }
    guard let run = reading.run else { return finishOnComputer(composio: false) }
    guard run.id == setup.runId else {
      return Look(mark: .source("google"), title: String(localized: "chat.botCards.google.endedCapsule", defaultValue: "Google setup ended"))
    }
    let key = setup.key
    let face = run.face(setup, blocker: reading.blocker, changing: cards.changing[key])
    var look = Look(mark: .source("google"), isCard: true, title: googleTitle(run, face, bot))
    if cards.folded.contains(key), face != .connected, face != .stopped {
      let works = switch face { case .progress, .stuck: true; default: false }
      return Look(mark: .source("google"), title: works ? look.title : savedForLater("Google"), opens: true)
    }
    let busy = cards.isBusy(key)
    func button(_ id: String, _ title: String, _ style: ChatCardLook.Button.Style = .quiet, enabled: Bool = true) -> ChatCardLook.Button {
      .init(id: id, title: title, style: style, enabled: enabled && !busy, busy: cards.isBusy(key, id))
    }
    let onComputer = String(localized: "chat.botCards.google.connect.inOrca", defaultValue: "In Orca on your computer")
    look.opens = run.isActive
    let refused = cards.problems[key]
    look.problem = refused
    func stuck(_ blocker: GoogleSetupBlocker) {
      let repair = repairs(blocker, run, key)
      if refused == nil {
        look.problem = blockerWords(blocker, run)
        look.problemIsAmber = blocker.isAmber
      }
      look.buttons = repair.options.prefix(2).enumerated().map { button($1.id, $1.title, $0 == 0 ? .filled : .quiet) }
      look.note = repair.note
    }
    switch face {
    case .connected:
      let accounts = cards.googleStatus()?.accounts
      let account = run.account.flatMap { email in accounts?.first { $0.email.lowercased() == email.lowercased() } }
        ?? (run.account == nil ? accounts?.first : nil)
      let ready = account?.ready ?? run.services
      return Look(
        mark: .source("google"), title: String(localized: "chat.botCards.google.connected.heading", defaultValue: "Google connected"),
        preview: [run.account ?? account?.email, ready.isEmpty ? nil : serviceNames(ready)].compactMap { $0 }.joined(separator: " · "))
    case .stopped:
      return Look(mark: .source("google"), title: String(localized: "chat.botCards.google.capsule.stopped", defaultValue: "Google setup stopped"))
    case .path:
      look.text = String(localized: "chat.botCards.google.connectHow", defaultValue: "\(bot) sets it up for you in Google Cloud.")
      look.buttons = [button("path:do-it-for-me", Self.connect, .filled)]
    case .account: look.buttons = run.accounts.map { button("account:\($0)", $0) }
    case .services:
      look.text = String(localized: "chat.botCards.google.services.changesToo", defaultValue: "It can read and change what you pick.")
      look.note = String(localized: "chat.botCards.google.services.findsNames", defaultValue: "It also looks up names in your contacts.")
      let picks = googlePicks(key, run)
      look.entries = GoogleSetupRun.Service.allCases.map {
        .init(id: busy ? nil : "pick:\($0.rawValue)", mark: .icon(.square), title: serviceName($0), isOn: picks.contains($0.rawValue))
      }
      look.buttons = [
        button("services", String(localized: "chat.botCards.google.continue", defaultValue: "Continue"), .filled, enabled: !picks.isEmpty)
      ]
    case .progress:
      let asks = run.shownSteps.first { run.shownStatus($0) == "needs-user" }
      look.text = asks.map {
        run.steps[$0]?.note ?? String(localized: "chat.botCards.google.progress.waiting", defaultValue: "Waiting for you")
      } ?? String(localized: "chat.botCards.google.keepChatting", defaultValue: "You can keep chatting.")
      look.preview = stepCount(run)
    case .stuck(let blocker):
      look.opens = true
      look.text = String(localized: "chat.botCards.google.savedSoFar", defaultValue: "Everything so far is saved.")
      stuck(blocker)
      if blocker.kind == "paused" { look.problem = refused }
    case .step(let step, _):
      look.text = run.steps[step]?.note ?? onComputer
      look.preview = stepCount(run)
      look.entries = stepNotes(step, run.kind).map { .init(mark: .icon(.chevronRight), title: $0) }
      look.buttons = [button("step:done:\(step.rawValue)", Self.done, .filled)]
      // Only the person can agree to Google's terms.
      if step != .branding {
        look.buttons.append(
          button("step:take-over:\(step.rawValue)", String(localized: "chat.botCards.google.letBot", defaultValue: "Let \(bot) do it")))
      }
    case .connect(let blocker?) where blocker.kind == "other-account":
      let signedIn = blocker.signedIn ?? "", wanted = blocker.wanted ?? ""
      let press = { (id: String) in blocker.actions.first { $0.id == id }.flatMap { self.repair($0, run) } }
      let again = press("sign-in-again")
      look.text = again != nil
        ? String(localized: "chat.botCards.google.connect.signedInAs", defaultValue: "You signed in as \(signedIn).")
        : String(localized: "chat.botCards.google.connect.orOnComputer", defaultValue: "To use \(wanted), sign in on your computer.")
      look.buttons = [press("keep-account").map { button($0, signedIn) }, again.map { button($0, wanted) }].compactMap { $0 }
    case .connect(let blocker):
      look.text = canSignInToGoogle ? run.account : onComputer
      if let blocker {
        stuck(blocker)
      } else {
        look.preview = stepCount(run)
        if canSignInToGoogle { look.buttons = [button("signIn", String(localized: "chat.notice.signIn", defaultValue: "Sign in"), .filled)] }
      }
    }
    if look.opens { look.buttons.append(button("more", Self.moreOptions, .plain)) }
    look.buttons.append(.init(id: "later", title: Self.notNow, style: .plain, enabled: !busy))
    return look
  }

  private func modeOption(_ mode: String, _ bot: String) -> Option {
    switch mode {
    case "do-it-for-me":
      Option(
        id: "path:\(mode)", title: String(localized: "chat.botCards.google.path.doIt", defaultValue: "Do it for me"),
        detail: String(localized: "chat.botCards.google.path.doItNote", defaultValue: "\(bot) clicks through it"))
    case "guide-here":
      Option(
        id: "path:\(mode)", title: String(localized: "chat.botCards.google.path.guideHere", defaultValue: "Guide me here"),
        detail: String(localized: "chat.botCards.google.path.guideHereHow", defaultValue: "You click, in Orca"))
    default:
      Option(
        id: "path:\(mode)", title: String(localized: "chat.botCards.google.path.guideBrowser", defaultValue: "Guide me in my browser"),
        detail: String(localized: "chat.botCards.google.path.guideBrowserHow", defaultValue: "You click, with a step at a time here"))
    }
  }

  /// The setup's steps and everything else that can be done now, read again as it moves.
  private func googleGroups(_ item: TranscriptItem, _ setup: GoogleSetupCard) -> [ChatCardSheet.Group] {
    guard let reading = cards.googleSetup(setup.botId), let run = reading.run, run.id == setup.runId,
      let bot = cards.bot(setup.botId)?.name
    else { return [] }
    let face = run.face(setup, blocker: reading.blocker, changing: cards.changing[setup.key])
    let press = { [weak self] (id: String, source: UIView) -> Void in
      self?.dismiss(animated: true) { self?.pressGoogle(item, setup, id, source) }
    }
    let ways = { (options: [Option]) in self.rows(options) { id, source in
      // A line with a note has closed the sheet already.
      if id.hasPrefix("path:"), id != "path:not-now" { self.pressGoogle(item, setup, id, source) } else { press(id, source) }
    } }
    let leave = Option(
      id: "path:not-now",
      title: face == .path
        ? String(localized: "chat.botCards.google.dontSetUp", defaultValue: "Don’t set up Google")
        : String(localized: "chat.botCards.google.stopSetup", defaultValue: "Stop setup"), destructive: true)
    if face == .path {
      return [
        .init(
          String(localized: "chat.botCards.google.path.title", defaultValue: "How should we set it up?"),
          footer: String(localized: "chat.botCards.google.path.stays", defaultValue: "Your sign-in stays on your computer."),
          ways(Self.modes.map { modeOption($0, bot) })), .init(ways([leave])),
      ]
    }
    var groups: [ChatCardSheet.Group] = []
    var options: [Option] = []
    var isStuck = false
    let repair: (options: [Option], note: String?)
    switch face {
    case .stuck(let blocker):
      isStuck = true
      repair = repairs(blocker, run, setup.key)
      options += repair.options.dropFirst(2)
    case .step(_, let blocker?):
      repair = repairs(blocker, run, setup.key)
      options += repair.options
      groups.append(.init([.text([blockerWords(blocker, run), repair.note].compactMap { $0 }.joined(separator: " "))]))
    default: break
    }
    switch face {
    case .progress, .stuck, .step:
      groups.append(
        .init(
          run.shownSteps.map { step in
            let status = run.shownStatus(step)
            let look: (ChatCardLook.Mark, ChatCardLook.Tone) =
              switch status {
              case "done": (.icon(.check), .green)
              case "active" where !isStuck: (.spinner, .muted)
              case "needs-user": (.icon(.hand), .amber)
              case "failed": (.icon(.circleAlert), .red)
              default: (.icon(.circle), .muted)
              }
            return .entry(
              look.0, look.1, title: stepTitle(step, run), detail: status == run.status(step) ? run.steps[step]?.note : nil, value: nil, open: nil)
          }))
    default: break
    }
    if case .step = face {} else if [.progress].contains(face) || isStuck {
      if let step = run.takeable, reading.blocker?.actions.contains(where: { $0.id == "let-me" }) != true {
        options.append(Option(id: "step:let-me:\(step.rawValue)", title: Self.letMe))
      }
      if run.canSwitchAccount {
        options.append(Option(id: "account:other", title: String(localized: "chat.botCards.google.otherAccount", defaultValue: "Switch account")))
      }
    }
    if run.isChangeable, cards.changing[setup.key] == nil {
      if run.answeredServices != nil {
        options.append(
          Option(id: "change:services", title: String(localized: "chat.botCards.google.changeServices", defaultValue: "Change what \(bot) can use")))
      }
      if run.answers["account"] != nil, run.accounts.count > 1 {
        options.append(
          Option(id: "change:account", title: String(localized: "chat.botCards.google.changeAccount", defaultValue: "Use another Google account")))
      }
      if run.answers["path"] != nil { options += Self.modes.filter { $0 != run.mode }.map { modeOption($0, bot) } }
    }
    if !options.isEmpty { groups.append(.init(ways(options))) }
    if run.isActive { groups.append(.init(ways([leave]))) }
    return groups
  }

  func pressGoogle(_ item: TranscriptItem, _ setup: GoogleSetupCard, _ action: String, _ source: UIView) {
    let store = cards
    let key = setup.key
    guard let reading = store.google[setup.botId], let run = reading.run, run.id == setup.runId else {
      return openSheet(finishOnComputer(composio: false).title, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
    }
    func answer(_ card: String, _ values: [String], anyCopy: Bool = false) {
      store.press(key, action) {
        store.google[setup.botId] = try await store.api.answerGoogleSetup(run, card: card, values: values, anyCopy: anyCopy)
        store.changing[key] = nil
        store.picks[key] = nil
      }
    }
    let parts = action.split(separator: ":", maxSplits: 1).map(String.init)
    let value = parts.count > 1 ? parts[1] : ""
    switch parts[0] {
    case "path": answer("path", [value])
    case "account": answer("account", [value])
    case "services":
      let picks = googlePicks(key, run)
      answer("services", GoogleSetupRun.Service.allCases.map(\.rawValue).filter(picks.contains))
    case "step": answer("step", value.split(separator: ":").map(String.init))
    case "pick":
      UISelectionFeedbackGenerator().selectionChanged()
      store.picks[key] = googlePicks(key, run).symmetricDifference([value])
    case "change":
      store.picks[key] = nil
      store.changing[key] = value == "account" ? .account : .services
    case "signIn": onGoogleSignIn?(run)
    case "later":
      // A choice opened again goes back to the setup as it was.
      if store.changing.removeValue(forKey: key) == nil { store.folded.insert(key) }
    case "fix":
      guard let fix = reading.blocker?.actions.first(where: { $0.id == value }) else { return }
      if let given = fix.answer(run) { return answer(given.card, given.values) }
      if value == "copy-for-admin" {
        store.press(key, action) {
          guard let clientId = try await store.api.googleStatus().clientId else { return }
          UIPasteboard.general.string = String(
            localized: "chat.botCards.google.adminRequest",
            defaultValue:
              "Please mark this Google app as Trusted in the Admin console (Security › API controls › Manage third-party app access): \(clientId)")
          store.notes[key] = String(localized: "chat.botCards.google.copied", defaultValue: "Copied. Send it to your Google admin.")
        }
      } else {
        store.press(key, action) {
          store.googleAccounts = try await store.api.googleStatus(check: true)
          store.google[setup.botId] = try await store.api.answerGoogleSetup(run, card: "step", values: ["resume"], anyCopy: true)
        }
      }
    default:
      if store.folded.remove(key) != nil { return }
      openSheet(Self.settingUp, at: nil) { [weak self] in self?.googleGroups(item, setup) ?? [] }
    }
  }

  // MARK: Composio

  private func composioMark(_ setup: ComposioSetupCard) -> ChatCardLook.Mark {
    switch setup.card {
    case "key": .icon(.keyRound)
    case "events": .icon(.webhook)
    default: setup.app?.logo.map { .remote($0) } ?? .icon(.plug)
    }
  }

  private func events(_ setup: ComposioSetupCard) -> (state: ComposioEvents?, byHand: String?) {
    let state = cards.composioEvents(setup)
    // Unpicked, an unsigned events hook means by hand was chosen before.
    let picked = cards.picks["events:\(setup.hookId ?? "")"]
    let byHand = picked.map { $0.contains("hand") } ?? (state?.isSigned == false)
    return (state, byHand ? state?.hookId : nil)
  }

  func composioLook(_ item: TranscriptItem, _ setup: ComposioSetupCard) -> ChatCardLook {
    guard let bot = cards.bot(setup.botId)?.name else { return finishOnComputer(composio: true) }
    let key = item.id
    let state = cards.composioState(setup.botId)
    let mark = composioMark(setup)
    let app = setup.app?.name ?? ""
    let slug = setup.app?.slug
    let busy = cards.isBusy(key)
    var look = Look(mark: mark, isCard: true, title: "", problem: cards.problems[key])
    func button(_ id: String, _ title: String, _ style: ChatCardLook.Button.Style = .quiet, enabled: Bool = true) -> ChatCardLook.Button {
      .init(id: id, title: title, style: style, enabled: enabled && !busy, busy: cards.isBusy(key, id))
    }
    let later = ChatCardLook.Button(id: "later", title: Self.notNow, style: .plain, enabled: !busy)
    func folded(_ what: String) -> ChatCardLook? {
      cards.folded.contains(key) ? Look(mark: mark, title: savedForLater(what), opens: true) : nil
    }
    let openComposio = String(localized: "chat.botCards.composio.byHandOpen", defaultValue: "Open Composio")
    switch setup.card {
    case "key":
      if state?.key == "ok" {
        return Look(
          mark: .icon(.check), title: String(localized: "chat.botCards.composio.capsule.keyAdded", defaultValue: "Composio key added"), opens: true)
      }
      if let line = folded("Composio") { return line }
      let replaces = state?.key == "rejected"
      let host = cards.host?.name ?? String(localized: "chat.botCards.composio.yourComputer", defaultValue: "your computer")
      look.title = replaces
        ? String(localized: "chat.botCards.composio.keyRejectedTitle", defaultValue: "Replace your Composio key")
        : String(localized: "chat.botCards.composio.keyTitle", defaultValue: "Add your Composio key")
      look.text = String(localized: "chat.botCards.composio.keyForAll", defaultValue: "For all your bots. Stays on \(host).")
      if replaces, look.problem == nil {
        look.problem = String(localized: "chat.botCards.composio.keyStopped", defaultValue: "The old key stopped working")
      }
      look.buttons = [
        button("key", Self.keyButton(replaces), .filled),
        button("getKey", String(localized: "chat.botCards.composio.getKey", defaultValue: "Get a key")), later,
      ]
    case "connect":
      if state?.connections?.contains(where: { $0.app == slug && $0.isActive }) == true {
        return Look(mark: mark, title: String(localized: "chat.botCards.composio.capsule.connected", defaultValue: "\(app) connected"))
      }
      if let line = folded(app) { return line }
      let pending = slug.flatMap { state?.pending[$0] }
      let keyMissing = state.map { $0.key != "ok" } ?? false
      if pending == nil, !keyMissing, cards.needsOwnerSetUp(setup) {
        look.title = String(localized: "chat.botCards.composio.setUpFirst", defaultValue: "Set up \(app) in Composio")
        look.text = cards.opened.contains(key) && !busy
          ? String(localized: "chat.botCards.composio.notSetUpYet", defaultValue: "Not set up yet")
          : String(localized: "chat.botCards.composio.setUpOnce", defaultValue: "You do this once")
        look.entries = [
          .init(
            mark: .icon(.chevronRight),
            title: String(
              localized: "chat.botCards.composio.setUpMakeApp",
              defaultValue: "Make a developer app for \(app). Composio’s <b>\(app) page</b> shows how"),
            trailing: .init(
              id: "guide", title: String(localized: "chat.botCards.composio.appGuide", defaultValue: "\(app) page"), style: .plain)),
          .init(
            mark: .icon(.chevronRight),
            title: String(
              localized: "chat.botCards.composio.setUpAddConfig",
              defaultValue: "In Composio’s <b>Auth Configs</b>, add one for \(app) with that app’s keys")),
        ]
        look.buttons = [
          button("configs", openComposio, .filled),
          button("check", String(localized: "chat.botCards.composio.checkAgain", defaultValue: "Check again")), later,
        ]
        return look
      }
      look.title = String(localized: "chat.botCards.composio.connectTitle", defaultValue: "Connect \(app)")
      if pending != nil {
        look.text = String(localized: "chat.botCards.composio.finishInBrowser", defaultValue: "Finish in your browser")
        look.buttons = [
          button("page", String(localized: "chat.botCards.composio.openAgain", defaultValue: "Open again")),
          button("cancel", String(localized: "chat.botCards.composio.stopWaiting", defaultValue: "Stop waiting")),
        ]
      } else if keyMissing {
        look.text = String(localized: "chat.botCards.composio.keyFirst", defaultValue: "Add your Composio key first.")
      } else {
        look.text = String(localized: "chat.botCards.composio.connectKept", defaultValue: "Composio keeps the sign-in, not Orca.")
        look.buttons = [button("connect", Self.connect, .filled, enabled: state != nil)]
        if look.problem != nil { look.buttons.append(button("configs", openComposio)) }
      }
      look.buttons.append(later)
    case "ready":
      let signIns = state?.connections?.filter { $0.app == slug } ?? []
      let live = signIns.first(where: \.isActive)
      // The card was true when written; the key, the bot's tool or the sign-in may be gone since.
      if let state, state.key != "ok" || !state.added || (!signIns.isEmpty && live == nil) {
        return Look(
          mark: .icon(.unplug), tone: .amber, isCard: true,
          title: String(localized: "chat.botCards.composio.goneTitle", defaultValue: "\(bot) can’t use \(app) now"),
          text: String(localized: "chat.botCards.composio.goneDetail", defaultValue: "Set it up again from the bot’s Tools."))
      }
      look.isCard = false
      look.title = String(localized: "chat.botCards.composio.readyTitle", defaultValue: "\(bot) can now use \(app)")
      look.preview = live?.label
      look.opens = true
      if onOpenBotPage != nil {
        look.buttons = [.init(id: "browse", title: String(localized: "chat.botCards.composio.browse", defaultValue: "Browse more apps"))]
      } else {
        look.note = Self.browseOnComputer
      }
    default:
      guard let trigger = setup.trigger?.name else { return finishOnComputer(composio: true) }
      let (state, byHand) = events(setup)
      if state?.target == "ours", state?.isOn == true {
        return Look(
          mark: .icon(.webhook),
          title: String(localized: "chat.botCards.composio.capsule.eventsDone", defaultValue: "Composio calls \(bot) on \(trigger)"))
      }
      if let line = folded("“\(trigger)”") { return line }
      look.title = String(localized: "chat.botCards.composio.eventsStart", defaultValue: "Start \(bot) on “\(trigger)”")
      look.opens = true
      let takesOver = String(
        localized: "chat.botCards.composio.eventsTakesOver",
        defaultValue: "Composio sends its events to another address now. That one will stop getting them.")
      let unread = state == nil ? cards.problems["composioEvents:\(setup.hookId ?? "")"] : nil
      look.problem = look.problem ?? unread
      if state?.target == "other" {
        if look.problem == nil {
          look.problem = takesOver
          look.problemIsAmber = true
        } else {
          look.note = takesOver
        }
      }
      if let byHand {
        look.entries = [
          String(localized: "chat.botCards.composio.byHandCopyLink", defaultValue: "Tap <b>Copy link</b>"),
          String(localized: "chat.botCards.composio.byHandPasteUrl", defaultValue: "In Composio’s settings, paste it under <b>Webhooks</b>"),
          String(localized: "chat.botCards.composio.byHandFinish", defaultValue: "Come back and tap <b>Done</b>"),
        ].map { .init(mark: .icon(.chevronRight), title: $0) }
        look.buttons = [
          button("handDone", String(localized: "chat.botCards.composio.byHandDone", defaultValue: "Done"), .filled),
          button(
            "link",
            cards.copiedHooks.contains(byHand)
              ? String(localized: "chat.botCards.webhook.copied", defaultValue: "Copied")
              : String(localized: "chat.card.copyLink", defaultValue: "Copy link")),
        ]
      } else {
        look.text = String(localized: "chat.botCards.composio.eventsWhy", defaultValue: "Composio tells \(bot) each time.")
        look.buttons = [
          button(
            "events",
            state?.target == "other"
              ? String(localized: "chat.botCards.composio.replaceShort", defaultValue: "Replace")
              : String(localized: "chat.botCards.composio.setUpShort", defaultValue: "Set up"), .filled, enabled: state != nil || unread != nil)
        ]
      }
      look.buttons += [button("more", Self.moreOptions), later]
    }
    return look
  }

  private static func keyButton(_ replaces: Bool) -> String {
    replaces
      ? String(localized: "chat.botCards.composio.replaceKey", defaultValue: "Replace key")
      : String(localized: "chat.botCards.composio.addKey", defaultValue: "Add key")
  }

  private static var browseOnComputer: String {
    String(
      localized: "chat.botCards.composio.browseOnComputer", defaultValue: "Browse more apps from the bot’s Tools in Orca on your computer.")
  }

  func pressComposio(_ item: TranscriptItem, _ setup: ComposioSetupCard, _ action: String, _ source: UIView) {
    let store = cards
    let key = item.id
    let botId = setup.botId
    let page = { (url: URL?) -> Void in if let url { UIApplication.shared.open(url) } }
    guard store.bot(botId) != nil else {
      return openSheet(finishOnComputer(composio: true).title, at: item.observedAt) { [.init([.text(Self.hostText(item))])] }
    }
    if action != "later", store.folded.remove(key) != nil { return }
    let setUpEvents = { (replace: Bool, byHand: String?) -> Void in
      store.press(key, action) {
        try await store.api.setUpComposioEvents(setup, replace: replace, byHand: byHand)
        store.composioEvents[setup.hookId ?? ""] = try await store.api.composioEvents(setup)
      }
    }
    switch action {
    case "later":
      if setup.card == "key" {
        store.press(key, action) {
          try await store.api.declineComposioKey(botId: botId)
          store.folded.insert(key)
        }
      } else {
        store.folded.insert(key)
      }
    case "getKey": page(ComposioSetupCard.keysPage)
    case "guide": page(setup.app?.guide)
    case "configs": page(ComposioSetupCard.authConfigsPage)
    case "page": page(setup.app.flatMap { store.composio[botId]?.pending[$0.slug] })
    case "check":
      store.press(key, action) {
        guard let app = setup.app else { return }
        store.ownerSetUps["\(botId)#\(app.slug)"] = try await store.api.composioSignIn(botId: botId, app: app.slug) == "own"
        store.opened.insert(key)
      }
    case "connect":
      store.press(key, action) {
        let url = try await store.api.connectComposio(setup)
        store.reread("composio:\(botId)")
        page(url)
      }
    case "cancel":
      store.press(key, action) {
        try await store.api.cancelComposioConnect(botId: botId, app: setup.app?.slug ?? "")
        store.reread("composio:\(botId)")
      }
    case "browse": onOpenBotPage?(botId, .addConnector)
    case "events": setUpEvents(store.composioEvents[setup.hookId ?? ""]?.target == "other", nil)
    case "handDone": setUpEvents(false, events(setup).byHand)
    case "byHand":
      store.press(key, action) {
        try await store.api.composioEventsByHand(setup)
        store.composioEvents[setup.hookId ?? ""] = try await store.api.composioEvents(setup)
        store.picks["events:\(setup.hookId ?? "")"] = ["hand"]
      }
    case "buttons":
      store.problems[key] = nil
      store.picks["events:\(setup.hookId ?? "")"] = []
    case "settings": page(ComposioSetupCard.settingsPage)
    case "link": if let hook = events(setup).byHand { pressWebhook(key, hook, "url") }
    default:
      switch setup.card {
      case "key": askForKey(setup, item.id)
      case "events": openEventsOptions(item, setup)
      case "ready":
        let look = composioLook(item, setup)
        let label = store.composio[botId]?.connections?.first { $0.app == setup.app?.slug && $0.isActive }?.label
        let custody = label.map {
          String(localized: "chat.botCards.composio.readyAs", defaultValue: "As \($0). Your app sign-ins are held by Composio.")
        } ?? String(localized: "chat.botCards.composio.custody", defaultValue: "Your app sign-ins are held by Composio.")
        openSheet(look.title, at: item.observedAt) { [.init([.text(custody)])] }
      default: break
      }
    }
  }

  private func askForKey(_ setup: ComposioSetupCard, _ key: String) {
    let store = cards
    let added = store.composio[setup.botId]?.key == "ok"
    let host = store.host?.name ?? String(localized: "chat.botCards.composio.yourComputer", defaultValue: "your computer")
    let title = Self.keyButton(added || store.composio[setup.botId]?.key == "rejected")
    let sheet = ChatCardFieldSheet(
      .init(
        title: title, label: String(localized: "chat.botCards.composio.keyLabel", defaultValue: "Composio API key"),
        placeholder: String(localized: "chat.botCards.composio.keyPlaceholder", defaultValue: "Paste your key"),
        note: String(localized: "chat.botCards.composio.keyForAll", defaultValue: "For all your bots. Stays on \(host)."),
        button: String(localized: "common.save", defaultValue: "Save"), secure: true,
        link: (
          String(localized: "chat.botCards.composio.getKey", defaultValue: "Get a key"), { UIApplication.shared.open(ComposioSetupCard.keysPage) }
        ))
    ) { typed in
      do {
        // A setup card's key moves its bot's chat on; a replaced one only takes its place.
        try await store.api.setComposioKey(typed, card: added ? nil : setup)
        store.problems[key] = nil
        store.reread("composio:\(setup.botId)")
        return nil
      } catch { return store.words(error) }
    }
    present(sheet.inSheet(), animated: true)
  }

  private func openEventsOptions(_ item: TranscriptItem, _ setup: ComposioSetupCard) {
    let byHand = events(setup).byHand != nil
    let open = Option(id: "settings", title: String(localized: "chat.botCards.composio.byHandOpen", defaultValue: "Open Composio"))
    let options = byHand
      ? [open, Option(id: "buttons", title: String(localized: "chat.botCards.composio.eventsUseButtons", defaultValue: "Let Orca set it up"))]
      : [Option(id: "byHand", title: String(localized: "chat.botCards.composio.setUpByHand", defaultValue: "Set it up by hand")), open]
    openSheet(Self.moreOptions, at: nil) { [weak self] in
      guard let self else { return [] }
      return [
        .init(self.rows(options) { id, source in self.dismiss(animated: true) { self.pressComposio(item, setup, id, source) } })
      ]
    }
  }
}
