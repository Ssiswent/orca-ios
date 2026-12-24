import Foundation

/// How a model list is offered (legacy-agent-models.ts): the current ones, the superseded ones behind More models, and
/// an alias left out where the version it runs is listed too.
public struct ChatModelGroups: Sendable, Equatable {
  public var current: [ChatOptions.Model]
  public var legacy: [ChatOptions.Model]
  /// Listed only when searched.
  public var hidden: [ChatOptions.Model]

  private enum Class { case legacy, hidden }

  public init(_ models: [ChatOptions.Model], agent: String?, selected: String?) {
    let models = models.filter { !$0.id.isEmpty }
    let listed = models.filter { !$0.isRunningOnly }
    let classes: [String: Class] =
      switch agent {
      case "claude"?, "claude-agent-teams"?: Self.claude(listed)
      case "codex"?: Self.codex(listed)
      default: [:]
      }
    current = []
    legacy = []
    hidden = []
    // The default is never put away.
    for model in models {
      switch model.isDefault ? nil : classes[model.id] {
      case .legacy?: legacy.append(model)
      case .hidden? where model.id != selected: hidden.append(model)
      default: current.append(model)
      }
    }
    // Older versions beside the family they belong to, in the order the newest are in.
    let family = { (model: ChatOptions.Model) in Self.versionedFamily(Self.familyFirst(model.id)) }
    if legacy.contains(where: { family($0) != nil }) {
      var order: [String?] = []
      for key in current.map(family).filter({ $0 != nil }) + legacy.map(family) where !order.contains(key) { order.append(key) }
      legacy = order.flatMap { key in legacy.filter { family($0) == key } }
    }
  }

  // MARK: Codex: `gpt-6.1-sol`

  // Superseded within its family (6-sol by 6.1-sol) or by a newer major line, and no newer than the oldest one kept.
  private static func codex(_ models: [ChatOptions.Model]) -> [String: Class] {
    struct Name {
      var prefix: String
      var version: [Int]
      var family: String
    }
    var names: [String: Name] = [:]
    for model in models {
      guard let found = model.id.wholeMatch(of: /([a-z]+)-(\d+(?:\.\d+)*)(?:-([a-z][a-z0-9-]*))?/) else { continue }
      names[model.id] = Name(prefix: String(found.1), version: numbers(found.2), family: found.3.map(String.init) ?? "")
    }
    func superseded(_ own: Name) -> Bool {
      names.values.contains {
        $0.prefix == own.prefix && (($0.family == own.family && older(own.version, $0.version)) || $0.version[0] > own.version[0])
      }
    }
    var classes: [String: Class] = [:]
    for (id, own) in names where superseded(own) {
      let kept = names.values.filter { $0.prefix == own.prefix && !superseded($0) }.map(\.version)
      if let oldest = kept.min(by: older), !older(oldest, own.version) { classes[id] = .legacy }
    }
    return classes
  }

  // MARK: Claude: `opus`, `claude-opus-5-5`, `claude-opus-5-5[1m]`

  private static func claude(_ models: [ChatOptions.Model]) -> [String: Class] {
    let selfResolved = Set(models.filter { $0.resolvedModel == $0.id }.map(\.id))
    var versions: [String: (family: String, version: [Int])] = [:]
    var newest: [String: [Int]] = [:]
    for model in models {
      let resolved = model.resolvedModel ?? model.id
      let id = familyFirst(model.id)
      guard model.id == resolved || model.id == resolved + "[1m]", let family = versionedFamily(id),
        let release = id.wholeMatch(of: /claude-[a-z]+-(\d+)(?:-(\d{1,2}))?(?:-\d{8})?(?:\[1m\])?/)
      else { continue }
      let version = [Int(release.1) ?? 0, release.2.flatMap { Int($0) } ?? 0]
      versions[model.id] = (family, version)
      if newest[family].map({ older($0, version) }) ?? true { newest[family] = version }
    }
    var classes: [String: Class] = [:]
    // One routed through a provider is a choice of its own.
    for model in models where !model.id.contains("/") {
      let family = model.id.wholeMatch(of: /([a-z]+)(\[1m\])?/).map { $0.1 + ($0.2 ?? "") }.map(String.init)
      if let own = versions[model.id] {
        if older(own.version, newest[own.family] ?? []) { classes[model.id] = .legacy }
      } else if let resolved = model.resolvedModel, resolved != model.id {
        guard selfResolved.contains(resolved) else { continue }
        classes[model.id] = family != nil && versionedFamily(resolved) == family ? .hidden : .legacy
      } else if let family, newest[family] != nil {
        classes[model.id] = .legacy
      }
    }
    return classes
  }

  private static func versionedFamily(_ id: String) -> String? {
    id.wholeMatch(of: /claude-([a-z]+)-\d[\d-]*(\[1m\])?/).map { String($0.1) + ($0.2.map(String.init) ?? "") }
  }

  /// `claude-3-5-sonnet` as `claude-sonnet-3-5`.
  private static func familyFirst(_ id: String) -> String {
    id.replacing(/^claude-(\d+(?:-\d+)?)-([a-z]+)(?=-\d{8}|\[|$)/) { "claude-\($0.2)-\($0.1)" }
  }

  private static func numbers(_ text: Substring) -> [Int] { text.split(separator: ".").compactMap { Int($0) } }

  private static func older(_ a: [Int], _ b: [Int]) -> Bool {
    for index in 0..<max(a.count, b.count) {
      let (one, two) = (index < a.count ? a[index] : 0, index < b.count ? b[index] : 0)
      if one != two { return one < two }
    }
    return false
  }
}
