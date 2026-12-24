/// A plugin's skill goes by two names, `/plugin:name` and `/name`, and an agent may record either for the other
/// (native-chat-command-envelope.ts).
enum ChatSkillName {
  static func short(_ text: String) -> String {
    guard text.hasPrefix("/") else { return text }
    return text.replacing(/^\/[^\s\/]{1,256}:(?=[^\s\/:])/, with: "/")
  }
}
