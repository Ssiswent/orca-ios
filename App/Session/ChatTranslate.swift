import NaturalLanguage
import SwiftUI
import Translation
import UIKit

/// The system's translation of words in a chat.
@MainActor
enum ChatTranslate {
  static let title = String(localized: "orcaios.chat.translate", defaultValue: "Translate")

  static func action(title: String = title, _ perform: @escaping () -> Void) -> UIAction {
    UIAction(title: title, image: UIImage(systemName: "translate")) { _ in perform() }
  }

  /// A selection's menu without the system's own command, which it lists but doesn't show for text drawn by hand.
  static func removed(from elements: [UIMenuElement]) -> [UIMenuElement] {
    elements.compactMap { element in
      if let menu = element as? UIMenu {
        let children = removed(from: menu.children)
        return children.isEmpty ? nil : menu.replacingChildren(children)
      }
      let command = (element as? UICommand).map { NSStringFromSelector($0.action).lowercased() }
      return command?.contains("translate") == true ? nil : element
    }
  }

  /// The words on a page of their own, in the reader's language, over everything else.
  static func show(_ text: String, from source: UIView) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, let owner = source.owner else { return }
    var top = owner
    while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
    Haptics.select()
    weak var shown: UIViewController?
    let page = UIHostingController(rootView: TranslatePage(text: text) { shown?.dismiss(animated: true) })
    shown = page
    page.modalPresentationStyle = .fullScreen
    top.present(page, animated: true)
  }
}

private struct TranslatePage: View {
  let paragraphs: [String]
  let onClose: () -> Void
  private let source: Locale.Language?
  @AppStorage("orca.translate.target") private var chosen = ""
  @AppStorage("orca.translate.original") private var showsOriginal = false
  @State private var translated: [Int: String] = [:]
  @State private var languages: [Locale.Language] = []
  @State private var isDone = false
  @State private var failure: String?

  init(text: String, onClose: @escaping () -> Void) {
    paragraphs = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      .map { $0.hasPrefix("- ") || $0.hasPrefix("* ") ? "• " + $0.dropFirst(2) : $0 }
    self.onClose = onClose
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    // A few words can be anything: then the system asks.
    source = recognizer.languageHypotheses(withMaximum: 1).first { $0.value > 0.6 }
      .map { Locale.Language(identifier: $0.key.rawValue) }
  }

  /// Without the region, which the phone's settings add to it.
  private var own: Locale.Language {
    let language = Locale.Language(identifier: Locale.preferredLanguages.first ?? "zh-Hans")
    return Locale.Language(languageCode: language.languageCode, script: language.languageCode == .chinese ? language.script : nil, region: nil)
  }

  /// The language picked last, else the phone's; words already in it go to English, or from English to Chinese.
  private var target: Locale.Language {
    let wanted = chosen.isEmpty ? own : Locale.Language(identifier: chosen)
    guard let source, source.languageCode == wanted.languageCode else { return wanted }
    return Locale.Language(identifier: source.languageCode == .english ? "zh-Hans" : "en")
  }

  private func name(_ language: Locale.Language) -> String {
    Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let failure { failed(failure) }
          ForEach(paragraphs.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 6) {
              if let words = translated[index] {
                Text(words).font(.title3).foregroundStyle(Color(Palette.textPrimary))
              }
              if showsOriginal || translated[index] == nil {
                Text(paragraphs[index]).font(translated[index] == nil ? .title3 : .callout)
                  .foregroundStyle(Color(Palette.textMuted))
              }
            }
            .lineSpacing(5)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .frame(maxWidth: 720)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
      }
      .background(Color(Palette.bgBase))
      .navigationTitle(ChatTranslate.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) { Button(role: .close, action: onClose) }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if !isDone, failure == nil { ProgressView() }
          Toggle(isOn: $showsOriginal) {
            Label(String(localized: "orcaios.translate.original", defaultValue: "Show original"), systemImage: "text.alignleft")
          }
          Button(String(localized: "common.copy", defaultValue: "Copy"), systemImage: "doc.on.doc") {
            UIPasteboard.general.string = paragraphs.indices.compactMap { translated[$0] }.joined(separator: "\n\n")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
          }
          .disabled(translated.isEmpty)
          Menu(name(target), systemImage: "globe") {
            ForEach(languages, id: \.maximalIdentifier) { language in
              Button {
                chosen = language.minimalIdentifier
              } label: {
                if language.isEquivalent(to: target) { Label(name(language), systemImage: "checkmark") } else { Text(name(language)) }
              }
            }
          }
        }
      }
    }
    .translationTask(source: source, target: target) { session in await translate(with: session) }
    .task {
      languages = await LanguageAvailability().supportedLanguages.sorted { name($0).localizedCompare(name($1)) == .orderedAscending }
    }
  }

  private func failed(_ words: String) -> some View {
    Text(words).font(.callout).foregroundStyle(Color(Palette.statusRed)).frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Paragraph by paragraph, each shown as it comes.
  private func translate(with session: TranslationSession) async {
    translated = [:]
    isDone = false
    failure = nil
    let requests = paragraphs.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
    do {
      for try await response in session.translate(batch: requests) {
        if let index = response.clientIdentifier.flatMap(Int.init) { translated[index] = response.targetText }
      }
      isDone = true
    } catch is CancellationError {
      // Another language was picked.
    } catch {
      failure = String(localized: "orcaios.translate.failed", defaultValue: "Couldn’t translate this. Download the language in Settings › Apps › Translate, then try again.")
    }
  }
}

private extension UIView {
  /// The page this view is drawn in.
  var owner: UIViewController? {
    var next: UIResponder? = self
    while let responder = next {
      if let page = responder as? UIViewController { return page }
      next = responder.next
    }
    return nil
  }
}
