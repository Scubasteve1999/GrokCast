import Foundation
import SwiftData

/// Whether Sky Check must swap the visible thread.
/// Same selected-city identity keeps the thread; a new identity does not inherit it.
enum BriefingThreadScope {
  static func shouldReplace(boundLocationID: UUID?, selectedLocationID: UUID?) -> Bool {
    boundLocationID != selectedLocationID
  }
}

/// Dedicated SwiftData store for persisting Grok AI conversation history.
/// Threads are keyed by selected `SavedLocation.id`. In-memory history in the
/// ViewModel remains the source of truth at runtime for the bound city.
/// Sky Check photo turns persist a capped JPEG thumb (`SkyCheckPersistedThumbnail`);
/// camera/library originals and `lastStormImageData` never enter this store.
final class GrokAIConversationStore {
  private let modelContainer: ModelContainer?
  /// Nil only if SwiftData can't even open an in-memory store; history is then
  /// simply not persisted (loads return empty, saves are no-ops) instead of crashing.
  private let modelContext: ModelContext?

  convenience init() {
    self.init(inMemory: false)
  }

  init(inMemory: Bool) {
    do {
      let schema = Schema([ChatMessageEntity.self])

      // Force the store into the *main app's* Application Support (not the app group).
      // App group containers in simulator often don't have Library/Application Support
      // pre-created or have stricter sandbox rules for write-create, causing the
      // "Sandbox access to file-write-create denied" + "No such file or directory" errors
      // even for a named store.
      let supportDir = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
      ).first!
      try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
      let storeURL = supportDir.appendingPathComponent("GrokAIConversations.store")

      let configuration = inMemory
        ? ModelConfiguration(isStoredInMemoryOnly: true)
        : ModelConfiguration(url: storeURL)
      let container = try ModelContainer(for: schema, configurations: configuration)
      modelContainer = container
      modelContext = ModelContext(container)
    } catch {
      // Failed to create persistent ModelContainer, falling back to in-memory (log removed)
      let schema = Schema([ChatMessageEntity.self])
      let fallbackConfig = ModelConfiguration(isStoredInMemoryOnly: true)
      if let container = try? ModelContainer(for: schema, configurations: fallbackConfig) {
        modelContainer = container
        modelContext = ModelContext(container)
      } else {
        modelContainer = nil
        modelContext = nil
      }
    }
  }

  /// Loads messages for one selected city. Legacy rows with no location are dropped.
  /// Order is last-save array order (`sequenceIndex`), not timestamp alone —
  /// batch-created turns can share the same `Date()`.
  func loadHistory(for locationID: UUID?) throws -> [ChatMessage] {
    try discardUnscopedMessages()
    guard let locationID, let modelContext else { return [] }
    let descriptor = FetchDescriptor<ChatMessageEntity>(
      predicate: #Predicate { $0.locationID == locationID }
    )
    let entities = try modelContext.fetch(descriptor)
    return Self.messagesInPersistedOrder(entities).map { $0.toChatMessage() }
  }

  /// Replaces the persisted thread for one city. Other cities are left intact.
  /// User-turn thumbs are compressed + capped; other cities are not rewritten.
  /// Writes `sequenceIndex` from array order so equal timestamps stay stable.
  func saveHistory(_ messages: [ChatMessage], for locationID: UUID) throws {
    guard let modelContext else { return }
    try discardUnscopedMessages()
    try deleteAllPersisted(for: locationID, withoutSaving: true)

    let thumbs = SkyCheckPersistedThumbnail.byMessageID(in: messages)
    for (index, message) in messages.enumerated() {
      modelContext.insert(
        ChatMessageEntity(
          from: message,
          locationID: locationID,
          thumbnailData: thumbs[message.id],
          sequenceIndex: index
        )
      )
    }
    try modelContext.save()
  }

  /// Save-array order first; missing indices fall back to timestamp, then id.
  static func messagesInPersistedOrder(_ entities: [ChatMessageEntity]) -> [ChatMessageEntity] {
    entities.sorted { lhs, rhs in
      switch (lhs.sequenceIndex, rhs.sequenceIndex) {
      case let (left?, right?) where left != right:
        return left < right
      default:
        if lhs.timestamp != rhs.timestamp {
          return lhs.timestamp < rhs.timestamp
        }
        return lhs.id.uuidString < rhs.id.uuidString
      }
    }
  }

  /// Clears the persisted thread for one city.
  func deleteAll(for locationID: UUID) throws {
    try deleteAllPersisted(for: locationID, withoutSaving: false)
  }

  private func discardUnscopedMessages() throws {
    guard let modelContext else { return }
    let descriptor = FetchDescriptor<ChatMessageEntity>()
    let entities = try modelContext.fetch(descriptor)
    let unscoped = entities.filter { $0.locationID == nil }
    guard !unscoped.isEmpty else { return }
    for entity in unscoped {
      modelContext.delete(entity)
    }
    try modelContext.save()
  }

  private func deleteAllPersisted(for locationID: UUID, withoutSaving: Bool) throws {
    guard let modelContext else { return }
    let descriptor = FetchDescriptor<ChatMessageEntity>(
      predicate: #Predicate { $0.locationID == locationID }
    )
    let entities = try modelContext.fetch(descriptor)
    for entity in entities {
      modelContext.delete(entity)
    }
    if !withoutSaving {
      try modelContext.save()
    }
  }
}
