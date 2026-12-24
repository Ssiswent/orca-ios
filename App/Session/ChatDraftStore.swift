import OrcaCore
import UIKit

/// What someone wrote into a chat and hasn't sent, per session (mobile-native-chat-draft-inputs.ts): the words, the
/// attachments and the skills picked, kept on disk so they outlive the app.
@MainActor
enum ChatDraftStore {
  static func load(_ sessionId: String) -> ComposerStore.Draft {
    let draft = ComposerStore(sessionId: sessionId).draft()
    // Where earlier versions kept the words.
    let key = "orca.chatDraft.\(sessionId)"
    guard draft.isEmpty, let text = UserDefaults.standard.string(forKey: key) else { return draft }
    UserDefaults.standard.removeObject(forKey: key)
    return .init(text: text)
  }

  /// Dictated words that came after the chat was closed, added to what was left in it.
  static func add(_ words: String, to sessionId: String) {
    let store = ComposerStore(sessionId: sessionId)
    var draft = store.draft()
    draft.text = DictationText.insert(words, into: draft.text, at: NSRange(location: draft.text.utf16.count, length: 0)).text
    store.save(draft: draft)
  }

  static func save(_ sessionId: String, text: String, attachments: [OutgoingAttachment], skills: [PickedSkill] = []) {
    ComposerStore(sessionId: sessionId).save(draft: .init(text: text, attachments: attachments, skills: skills))
  }
}
