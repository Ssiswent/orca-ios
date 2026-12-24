import Foundation

/// A pairing the desktop may already have agreed to while the phone hasn't saved it: written before each thing the
/// desktop is asked to keep, cleared once the host is saved (pairing/mobile-relay-pairing-journal.ts). Without it an
/// app killed in between leaves a phone the desktop lists and that doesn't know the desktop.
public struct PairingJournal: Sendable, Equatable, Codable {
  public var id = UUID()
  public var offer: PairingOffer
  var name: String
  public internal(set) var startedAt = Date()
  /// The relay credential the desktop is asked to install.
  var install: RelayCredentialBundle.Pending?
  /// The token that takes the scanned code's place.
  var deviceToken: String?

  init(offer: PairingOffer, name: String) {
    self.offer = offer
    self.name = name
  }

  /// Past the invite, and a while for an outage, nothing of it can be finished any more.
  static let keptFor: TimeInterval = 20 * 60

  func isExpired(now: Date = Date()) -> Bool {
    let invited = offer.relay.map { Date(timeIntervalSince1970: Double($0.inviteExpiresAt) / 1000 + 10 * 60) } ?? .distantPast
    return now > max(startedAt.addingTimeInterval(Self.keptFor), invited)
  }
}

/// The one journal, in the Keychain: it holds the credentials being set up.
public actor PairingJournalStore {
  private let storage: any SecretStorage

  public init(storage: any SecretStorage = KeychainStorage(account: "pairing-journal")) {
    self.storage = storage
  }

  public func load() throws -> PairingJournal? {
    guard let data = try storage.read(), !data.isEmpty else { return nil }
    return try? JSONDecoder().decode(PairingJournal.self, from: data)
  }

  func save(_ journal: PairingJournal) throws { try storage.write(JSONEncoder().encode(journal)) }

  /// Clears the journal unless a later pairing took its place.
  public func clear(_ id: UUID) throws {
    if try load()?.id == id { try storage.write(Data()) }
  }
}
