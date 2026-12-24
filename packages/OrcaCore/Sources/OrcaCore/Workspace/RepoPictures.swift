import Foundation

/// Project icons that are links, which the desktop reads for the phone (repo-icon-data-urls-contract.ts).
enum RepoPictures {
  /// A project's key in `repo.list`'s `repoIconIds`: one project can be registered on two hosts.
  static func key(_ repo: JSONValue) -> String? {
    guard let id = repo["id"]?.stringValue else { return nil }
    let named = repo["executionHostId"]?.stringValue?.trimmingCharacters(in: .whitespaces)
    let connection = repo["connectionId"]?.stringValue?.trimmingCharacters(in: .whitespaces)
    let host =
      if let named, !named.isEmpty { named } else if let connection, !connection.isEmpty { "ssh:\(encode(connection))" } else { "local" }
    return "\(host)|\(id)"
  }

  /// The ids of the pictures still to be read.
  static func linked(_ reply: JSONValue) -> [String] {
    let ids = reply["repoIconIds"]
    var seen: Set<String> = []
    return (reply["repos"]?.arrayValue ?? []).compactMap { repo in
      isLink(repo) ? key(repo).flatMap { ids?[$0]?.stringValue } : nil
    }.filter { seen.insert($0).inserted }
  }

  /// `reply` with each link that has been read replaced by its picture.
  static func fill(_ reply: JSONValue, from pictures: [String: String?]) -> JSONValue {
    guard !pictures.isEmpty, var fields = reply.objectValue, let repos = fields["repos"]?.arrayValue, let ids = fields["repoIconIds"] else {
      return reply
    }
    fields["repos"] = .array(
      repos.map { repo in
        guard isLink(repo), let id = key(repo).flatMap({ ids[$0]?.stringValue }), let picture = pictures[id] ?? nil,
          var row = repo.objectValue, var icon = row["repoIcon"]?.objectValue
        else { return repo }
        icon["src"] = .string(picture)
        row["repoIcon"] = .object(icon)
        return .object(row)
      })
    return .object(fields)
  }

  private static func isLink(_ repo: JSONValue) -> Bool {
    repo["repoIcon"]?["type"]?.stringValue == "image" && repo["repoIcon"]?["src"]?.stringValue?.hasPrefix("data:") == false
  }

  private static func encode(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: .init(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"))
      ?? text
  }
}
