import Foundation

/// Adding a project from the phone (project-admission-operations.ts). The rules, such as the folder a URL clones
/// into and which names are taken, stay the host's.
public enum ProjectAdmissionCapability {
  public static let admit = "mobile.project-admission.v1"
  public static let cancelClone = "mobile.clone-cancel.v1"
}

/// Where new projects go on a host, and its home, so paths read with `~`.
public struct HostPlaces: Sendable, Equatable {
  public var home: String
  public var isWindows: Bool
  public var defaultParent: String

  public init(home: String, isWindows: Bool, defaultParent: String) {
    self.home = home
    self.isWindows = isWindows
    self.defaultParent = defaultParent
  }

  public func path(_ name: String, in parent: String) -> String { HostPath.child(name, of: parent, isWindows: isWindows) }
  public func shown(_ path: String) -> String { HostPath.shown(path, home: home) }
}

/// Paths on a host, by its own rules (host-browse-paths.ts, host-folder-paths.ts).
public enum HostPath {
  private static func isDrive(_ path: String) -> Bool {
    path.range(of: #"^[A-Za-z]:([\\/]|$)"#, options: .regularExpression) != nil
  }

  /// A Windows host's `/` lists its drives; nothing there is a folder.
  public static func isDriveList(_ path: String, isWindows: Bool) -> Bool { isWindows && path == "/" }

  public static func child(_ name: String, of path: String, isWindows: Bool) -> String {
    if isWindows, path == "/", isDrive(name) { return String(name.prefix(2)) + "\\" }
    let separator = isWindows && isDrive(path) ? "\\" : "/"
    return path.hasSuffix(separator) || path.hasSuffix("/") ? path + name : path + separator + name
  }

  /// The folder above; nil at the root. A drive's is the drive list.
  public static func parent(_ path: String, isWindows: Bool) -> String? {
    guard path != "/", !path.isEmpty else { return nil }
    if isWindows, isDrive(path) {
      let trimmed = trimmed(path, separators: "\\/")
      guard trimmed.count > 2, let cut = trimmed.lastIndex(where: { $0 == "\\" || $0 == "/" }) else { return "/" }
      let parent = String(trimmed[..<cut])
      return parent.count == 2 ? parent + "\\" : parent
    }
    let trimmed = trimmed(path, separators: "/")
    guard let cut = trimmed.lastIndex(of: "/") else { return "/" }
    return cut == trimmed.startIndex ? "/" : String(trimmed[..<cut])
  }

  /// On POSIX a backslash is part of a name.
  public static func name(_ path: String, isWindows: Bool) -> String {
    let separators = isWindows ? "\\/" : "/"
    return trimmed(path, separators: separators).split { separators.contains($0) }.last.map(String.init) ?? path
  }

  /// "/Users/k/code" as "~/code".
  public static func shown(_ path: String, home: String?) -> String {
    guard let home, !home.isEmpty else { return path }
    let root = trimmed(home, separators: "\\/")
    let ignoresCase = isDrive(home)
    guard ignoresCase ? path.lowercased().hasPrefix(root.lowercased()) : path.hasPrefix(root) else { return path }
    let rest = path.dropFirst(root.count)
    if rest.isEmpty { return "~" }
    return rest.first == "/" || (ignoresCase && rest.first == "\\") ? "~" + rest : path
  }

  private static func trimmed(_ path: String, separators: String) -> String {
    var path = path
    while path.count > 1, let last = path.last, separators.contains(last) { path.removeLast() }
    return path
  }
}

public struct CloneTarget: Sendable, Equatable {
  public var url: String
  public var destination: String
  /// Nil lets the host name the folder from the URL.
  public var folderName: String?

  public init(url: String, destination: String, folderName: String?) {
    self.url = url
    self.destination = destination
    self.folderName = folderName
  }

  var json: [String: JSONValue] {
    var json: [String: JSONValue] = ["url": .string(url), "destination": .string(destination)]
    if let folderName { json["folderName"] = .string(folderName) }
    return json
  }
}

/// The folder a clone would land in, and whether it is free.
public struct CloneTargetCheck: Sendable, Equatable {
  public var folderName: String
  public var isFree: Bool
  /// It exists and is empty; a host can't undo a clone into one, so it isn't offered to be cancelled.
  public var isExistingFolder: Bool
}

public enum GitAccess {
  // "Not found" counts: GitHub and GitLab answer a private repository without access as missing.
  private static let patterns = [
    #"could not read (Username|Password)"#, #"terminal prompts disabled"#, #"Authentication failed"#,
    #"HTTP Basic: Access denied"#, #"Invalid username or password"#, #"unable to get password"#,
    #"The requested URL returned error: 40[134]"#, #"Permission denied \(publickey"#, #"Host key verification failed"#,
    #"Could not read from remote repository"#, #"Repository not found"#, #"repository '[^']*' not found"#,
    #"The project you were looking for could not be found"#,
  ]

  /// Git couldn't sign in to the repository, or it is missing.
  public static func isFailure(_ message: String) -> Bool {
    patterns.contains { message.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
  }

  /// The service to sign in to: GitHub, GitLab, or the URL's host.
  public static func service(for url: String) -> String {
    let host = GitAccess.host(url)
    switch host {
    case "github.com": return "GitHub"
    case "gitlab.com": return "GitLab"
    default: return host
    }
  }

  private static func host(_ url: String) -> String {
    if let host = URLComponents(string: url)?.host, !host.isEmpty { return host.lowercased() }
    // scp form: git@host:owner/repo
    let after = url.split(separator: "@", maxSplits: 1).last.map(String.init) ?? url
    return after.prefix { $0 != ":" && $0 != "/" }.lowercased()
  }
}

public enum CloneCancelOutcome: String, Sendable { case cancelled, finished, unconfirmed }

extension HostAPI {
  public func hostPlaces() async throws -> HostPlaces {
    async let home = browseDirectory("~")
    async let parent = connection.request("repo.defaultCreateParent", [:])
    let (directory, reply) = try await (home, parent)
    guard let path = reply["parentPath"]?.stringValue else { throw Self.malformed("repo.defaultCreateParent") }
    return HostPlaces(home: directory.path, isWindows: directory.windows, defaultParent: path)
  }

  /// Registers a folder the host already has.
  public func addProject(path: String, isGit: Bool) async throws -> Repo {
    let reply = try await connection.request(
      "repo.add", ["path": .string(path), "kind": isGit ? "git" : "folder"], timeout: .seconds(15))
    return try Self.repo(reply, "repo.add")
  }

  /// Makes a folder with an empty Git repository in it. A refusal arrives as data.
  public func createProject(name: String, in parent: String) async throws -> Repo {
    let reply = try await connection.request(
      "repo.create", ["parentPath": .string(parent), "name": .string(name), "kind": "git"], timeout: .seconds(60))
    if let error = reply["error"]?.stringValue { throw RPCError(code: "repo_create_refused", message: error, data: nil) }
    return try Self.repo(reply, "repo.create")
  }

  public func checkCloneTarget(_ target: CloneTarget) async throws -> CloneTargetCheck {
    let reply = try await connection.request("repo.checkCloneTarget", .object(target.json))
    guard let check = reply["target"], let name = check["folderName"]?.stringValue else { throw Self.malformed("repo.checkCloneTarget") }
    return CloneTargetCheck(
      folderName: name, isFree: check["status"] == "free", isExistingFolder: check["existingDirectory"]?.boolValue == true)
  }

  /// Nil when it was cancelled. `operationId` is what `cancelClone` names it by.
  func clone(_ target: CloneTarget, operationId: String?) async throws -> Repo? {
    var params = target.json
    if let operationId { params["operationId"] = .string(operationId) }
    let method = operationId == nil ? "repo.clone" : "repo.cloneCancellable"
    let reply = try await connection.request(method, .object(params), timeout: .seconds(600))
    if reply["cancelled"]?.boolValue == true { return nil }
    return try Self.repo(reply, method)
  }

  func cancelClone(_ operationId: String) async -> CloneCancelOutcome {
    guard
      let reply = try? await connection.request(
        "repo.cloneCancel", ["operationId": .string(operationId)], timeout: .seconds(30))
    else { return .unconfirmed }
    return reply["outcome"]?.stringValue.flatMap(CloneCancelOutcome.init)
      ?? (reply["cancelled"]?.boolValue == true ? .cancelled : .unconfirmed)
  }

  private static func repo(_ reply: JSONValue, _ method: String) throws -> Repo {
    guard let repo = reply["repo"].flatMap(Repo.init) else { throw malformed(method) }
    return repo
  }

  private static func malformed(_ method: String) -> RPCError {
    RPCError(code: "invalid_response", message: "\(method) returned an unexpected answer.", data: nil)
  }
}
