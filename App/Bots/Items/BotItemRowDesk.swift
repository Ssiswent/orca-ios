import OrcaCore
import UIKit

/// What an item's row does wherever it is listed, in a bot's Items and in a group's: how it is drawn, the answers it
/// takes and its long-press menu.
@MainActor
final class BotItemRowDesk {
  private let session: HostSession
  private let moves: () -> BotItemMoves
  private let homeOf: (BotItem) -> String
  private var loaders: [String: ChatImageLoader] = [:]
  var onOpen: (BotItem) -> Void = { _ in }
  /// Its chat, or its bot's Home Chat when that chat is gone.
  var onOpenChat: (BotItem) -> Void = { _ in }

  /// `homeOf`: the workspace of the item's bot, which holds its pictures.
  init(session: HostSession, homeOf: @escaping (BotItem) -> String, moves: @escaping () -> BotItemMoves) {
    self.session = session
    self.homeOf = homeOf
    self.moves = moves
  }

  private func images(_ item: BotItem) -> ChatImageLoader {
    let home = homeOf(item)
    if let loader = loaders[home] { return loader }
    let loader = ChatImageLoader(api: session.api, worktreeId: home)
    loaders[home] = loader
    return loader
  }

  /// `prompts` answers what it can from the row; `onOpen` shows the rest.
  static func ask(_ ask: BotAsk, prompts: BotAskPrompts? = nil, width: CGFloat = 0, onOpen: @escaping () -> Void = {})
    -> BotItemRowConfiguration
  {
    var row = BotItemRowConfiguration(
      glyph: .image((ask.approval ? Lucide.shield : .circleHelp).image(size: 17), Palette.agentQuestion), title: ask.title)
    row.line = ask.text
    row.trailing = ask.at > 0 ? RelativeTime.short(ask.at) : nil
    row.width = width
    guard let prompts, let prompt = ask.prompt else { return row }
    row.lines = 3
    row.consent = prompt.consent.map { consent in
      .init(prompt: consent, opened: prompts.isOpened(prompt)) { [weak prompts] in prompts?.toggle(prompt) }
    }
    row.chips = prompt.choices.map { choice in
      .init(label: choice.label, quiet: choice.quiet) { [weak prompts] in prompts?.answer(ask, prompt, choice) }
    }
    if prompt.opens {
      row.chips.append(
        .init(
          label: prompt.choices.isEmpty
            ? String(localized: "bots.needs.answer", defaultValue: "Answer…") : String(localized: "chat.ask.other", defaultValue: "Other…"),
          quiet: !prompt.choices.isEmpty, action: onOpen))
    }
    return row
  }

  /// `checked` while items are being selected.
  func configuration(
    _ item: BotItem, in group: BotItemsModel.Group, unseen: Bool, checked: Bool?, dead: Bool, width: CGFloat
  ) -> BotItemRowConfiguration {
    let quiet = group == .stale || group == .snoozed
    let asking = group == .needsYou
    let glyph: BotItemRowConfiguration.Glyph
    if let checked {
      glyph = .image((checked ? Lucide.circleCheck : .circle).image(size: 18), checked ? Palette.textPrimary : Palette.textMuted)
    } else if asking {
      glyph = .image(Lucide.circleHelp.image(size: 17), Palette.agentQuestion)
    } else if item.status == .working, item.isLive, !quiet {
      glyph = .spinner
    } else {
      glyph = .image(BotItemStatusText.glyph(item.status, faded: quiet), nil)
    }
    var row = BotItemRowConfiguration(glyph: glyph, number: item.number, title: item.title)
    row.dimmed = quiet
    row.unseen = unseen
    row.strong = row.unseen
    row.line = asking ? BotItemStatusText.question(item) : group != .snoozed && item.status == .waiting ? item.waitText : nil
    row.trailing =
      group == .snoozed
      ? item.snoozedUntil.map {
        String(localized: "bots.items.snooze.rowUntil", defaultValue: "until \(BotItemStatusText.snoozeTime($0))")
      }
      : RelativeTime.short(item.activityAt(now: Date().timeIntervalSince1970 * 1000))
    guard asking else { return row }
    row.lines = 2
    if let path = item.question?.images.first?.path, !dead {
      let images = images(item)
      row.thumbnail = images.cached(path).map { .image($0) } ?? .load { again in await images.image(path, again: again) }
    }
    if checked == nil, !dead {
      row.chips = chips(item)
      if !row.chips.isEmpty { row.lines = 3 }
    }
    row.width = width
    return row
  }

  /// One question with single picks answers from its row, on a desktop that ties the reply to the question; anything
  /// else opens the item.
  private func chips(_ item: BotItem) -> [BotItemRowConfiguration.Chip] {
    guard session.status?.supports(HostCapability.botItemQuestionId) == true,
      let ask = BotItemOpenAsk(item, events: [], asks: BotItemAsks(status: item.status, events: []))
    else { return [] }
    let single = ask.shape.decisions.count == 1 && !ask.shape.decisions[0].multi ? ask.shape.decisions[0].replies : []
    let replies = single.enumerated().map { index, reply in
      BotItemRowConfiguration.Chip(label: reply.label) { [weak self] in self?.answer(item, ask, reply: index, reply.label) }
    }
    let other = BotItemRowConfiguration.Chip(
      label: replies.isEmpty
        ? String(localized: "bots.needs.answer", defaultValue: "Answer…")
        : String(localized: "chat.ask.other", defaultValue: "Other…"), quiet: !replies.isEmpty
    ) { [weak self] in self?.onOpen(item) }
    return replies + [other]
  }

  private func answer(_ item: BotItem, _ ask: BotItemOpenAsk, reply: Int, _ label: String) {
    let session = session
    let moves = moves()
    BotNeedsYouAnswers.shared.hold(
      BotNeedsYouAnswers.key(item), toast: String(localized: "bots.needs.sent", defaultValue: "Sent “\(label)”")
    ) {
      let changed = String(localized: "bots.needs.changed", defaultValue: "It changed before your answer went. Check it again.")
      do {
        // The same ask must still wait, also on hosts that don't refuse an answer to one that ended.
        guard let now = try await session.api.botItem(uid: item.uid), now.item.status.isOpen,
          BotItemOpenAsk(now.item, events: now.events, asks: BotItemAsks(status: now.item.status, events: now.events))?.askId
            == ask.askId
        else { return changed }
      } catch let error as RPCError where error.code == "not_found" {
        return changed
      } catch {
        return session.connectionState == .connected
          ? String(localized: "common.loadError.generic", defaultValue: "Something went wrong. Try again.")
          : moves.why(.notSent)
      }
      var comment = BotItemComment(text: label)
      comment.questionId = ask.askId
      // The same reply to the same ask is one comment, however often a lost answer is sent again.
      comment.requestId = "needs-you:\(ask.askId):\(reply)"
      do throws(BotItemWriteFailure) {
        try await session.api.commentOnBotItem(uid: item.uid, comment, status: session.status)
        return nil
      } catch {
        if case .refused("item_changed", let message) = error, message.isEmpty {
          return String(localized: "bots.items.ask.replaced", defaultValue: "The agent asked a new question. Read it, then reply.")
        }
        return moves.why(error)
      }
    }
  }

  func menu(_ item: BotItem, onSelect: (() -> Void)? = nil) -> UIMenu {
    let moves = moves()
    var actions: [UIMenuElement] = []
    if let onSelect {
      actions.append(
        UIAction(title: String(localized: "bots.items.menu.select", defaultValue: "Select"), image: Lucide.circleCheck.image(size: 18)) {
          _ in onSelect()
        })
    }
    if item.status.isOpen {
      actions.append(
        UIAction(title: String(localized: "bots.items.menu.done", defaultValue: "Done"), image: Lucide.check.image(size: 18)) { _ in
          moves.move([item], to: .done)
        })
    }
    actions.append(
      moves.moveMenu(
        [item], title: String(localized: "bots.items.menu.changeStatus", defaultValue: "Change status"),
        image: Lucide.circleDashed.image(size: 18)))
    if item.status.isOpen { actions.append(moves.snoozeMenu([item])) }
    actions.append(
      UIAction(
        title: String(localized: "bots.items.menu.openChat", defaultValue: "Open \(BotItemStatusText.chat(item))"),
        image: (item.chatKind == "home" || item.chatGone ? Lucide.house : .messageSquare).image(size: 18)
      ) { [weak self] _ in self?.onOpenChat(item)
      })
    guard item.status.isOpen else { return UIMenu(children: actions) }
    let cancel = UIAction(
      title: String(localized: "bots.items.menu.cancelShort", defaultValue: "Cancel"), image: Lucide.circleSlash.image(size: 18),
      attributes: .destructive
    ) { _ in moves.move([item], to: .canceled) }
    return UIMenu(children: [
      UIMenu(options: .displayInline, children: actions), UIMenu(options: .displayInline, children: [cancel]),
    ])
  }
}
