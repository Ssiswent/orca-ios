import Foundation

/// A reply larger than one frame, which the host keeps for this client to read in parts
/// (rpc/runtime-rpc-staged-reply.ts). Offsets and lengths count UTF-16 units.
struct StagedReply {
  static let clientCapability = "rpc.staged-reply.v1"
  static let code = "reply_staged"
  static let readMethod = "rpc.readStagedReply"
  static let maxLength = 32 * 1024 * 1024

  let replyId: String
  let length: Int
  private(set) var offset = 0
  private var text = ""

  init(_ data: JSONValue?) throws {
    guard let replyId = data?["replyId"]?.stringValue, let length = data?["length"]?.intValue, length > 0 else {
      throw RPCError.incompatibleReply(method: Self.readMethod)
    }
    guard length <= Self.maxLength else {
      throw RPCError(code: "reply_too_large", message: "The result is larger than this client reads.", data: nil)
    }
    self.replyId = replyId
    self.length = length
  }

  var isComplete: Bool { offset >= length }

  mutating func append(_ part: JSONValue) throws {
    guard let next = part["text"]?.stringValue, !next.isEmpty, offset + next.utf16.count <= length else {
      throw RPCError.incompatibleReply(method: Self.readMethod)
    }
    text += next
    offset += next.utf16.count
  }

  /// The joined text is the whole reply envelope the request would have had.
  func result(for id: String) throws -> JSONValue {
    guard let reply = JSONValue.parse(text), reply["id"]?.stringValue == id, let ok = reply["ok"]?.boolValue else {
      throw RPCError.incompatibleReply(method: Self.readMethod)
    }
    guard ok else { throw RPCError(reply: reply) }
    return reply["result"] ?? .null
  }
}

extension RPCError {
  init(reply: JSONValue) {
    self.init(
      code: reply["error"]?["code"]?.stringValue ?? "unknown", message: reply["error"]?["message"]?.stringValue ?? "",
      data: reply["error"]?["data"])
  }

  /// The host answered with a shape this app cannot read: neither done nor refused.
  static func incompatibleReply(method: String) -> RPCError {
    RPCError(code: "incompatible_reply", message: "The host sent a reply this app could not read (\(method))", data: nil)
  }

  /// The host is older than the method, or keeps it from phones.
  public var isMethodUnavailable: Bool {
    code == "method_not_found" || code == "forbidden" || message.contains("not available to mobile clients")
  }
}
