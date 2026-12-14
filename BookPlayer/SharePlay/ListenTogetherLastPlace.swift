import BookPlayerKit
import Foundation

/// "Last place together" (Becky, Dec 13 2026, Start Testing af0d15e8): every phone in a Listen Together
/// session remembers where the group was in each book, so the next share of that book starts there,
/// whoever shares it. One place per book, found by its fingerprint (`BookFingerprintMatcher`), so a
/// listener's own copy and the sharer's copy count as the same book. Kept on this device only.
struct ListenTogetherLastPlaceStore {
  struct Entry: Codable, Equatable {
    let fingerprint: BookFingerprint
    /// Seconds on the book's timeline (the sharer's; matching copies agree within 2 s per file).
    let place: TimeInterval
    let date: Date
  }

  static let key = "listenTogetherLastPlaces"
  /// The most recent books kept; older ones are forgotten.
  static let limit = 50

  let defaults: UserDefaults

  var entries: [Entry] {
    guard let data = defaults.data(forKey: Self.key),
      let entries = try? JSONDecoder().decode([Entry].self, from: data)
    else { return [] }
    return entries
  }

  /// The group's last place in this book, or nil if this phone never listened to it together.
  func place(for fingerprint: BookFingerprint) -> TimeInterval? {
    entries.first { BookFingerprintMatcher.matches(shared: fingerprint, candidate: $0.fingerprint) }?.place
  }

  /// Replaces the book's place (one per book) and keeps the newest `limit` books, newest first.
  func record(_ place: TimeInterval, for fingerprint: BookFingerprint, at date: Date) {
    guard place.isFinite, place >= 0 else { return }
    var kept = entries.filter { !BookFingerprintMatcher.matches(shared: fingerprint, candidate: $0.fingerprint) }
    kept.insert(Entry(fingerprint: fingerprint, place: place, date: date), at: 0)
    if kept.count > Self.limit { kept.removeLast(kept.count - Self.limit) }
    guard let data = try? JSONEncoder().encode(kept) else { return }
    defaults.set(data, forKey: Self.key)
  }
}

/// The running session's side of "Last place together": which book it is, and writes of the group's
/// place at most every `minimumChange` seconds of movement (the final one at the end always runs).
@MainActor
final class ListenTogetherLastPlaceRecorder {
  static let minimumChange: TimeInterval = 5

  let store: ListenTogetherLastPlaceStore
  private(set) var fingerprint: BookFingerprint?
  private var lastWritten: TimeInterval?

  init(store: ListenTogetherLastPlaceStore) {
    self.store = store
  }

  /// A session starts with this book. Nil (no fingerprint) records nothing.
  func begin(_ fingerprint: BookFingerprint?) {
    self.fingerprint = fingerprint
    lastWritten = nil
  }

  func record(_ place: TimeInterval?, at date: Date, immediately: Bool = false) {
    guard let fingerprint, let place, place.isFinite, place >= 0 else { return }
    if !immediately, let lastWritten, abs(place - lastWritten) < Self.minimumChange { return }
    lastWritten = place
    store.record(place, for: fingerprint, at: date)
  }

  func end() {
    fingerprint = nil
    lastWritten = nil
  }
}

extension SharePlaySessionService {
  /// Where a new share of `item` starts: the group's last place in this book if this phone has one,
  /// else the sharer's own place (as before). When the group's place is used and the sharer's own place
  /// is more than `ownPlaceBookmarkThreshold` away, the own place is kept as the "Your place before
  /// Listen Together" bookmark first, and the book is moved to the group's place (the player, when it
  /// holds the book, else the saved progress), so the sharer's player and the group start together.
  func startPlace(for item: PlayableItem, fingerprint: BookFingerprint?) -> TimeInterval {
    let ownPlace = groupPosition(for: item)
    guard let fingerprint, let stored = lastPlace.store.place(for: fingerprint) else { return ownPlace }
    let together = min(max(0, stored), item.duration)
    guard abs(together - ownPlace) > 0.5 else { return ownPlace }
    if abs(together - ownPlace) > Self.ownPlaceBookmarkThreshold {
      keepSharersPlaceAsBookmark(ownPlace, item: item)
    }
    if let current = playerManager.currentItem, current.uuid == item.uuid {
      playerManager.jumpTo(together, recordBookmark: false)
    } else {
      progressLibrary?.updatePlaybackTime(
        relativePath: item.relativePath, time: together, date: now(), scheduleSave: true)
    }
    item.currentTime = together
    Self.logger.info("Listen Together: starting at the group's last place in this book")
    return together
  }

  /// The group's place as this phone knows it, written at most every few seconds, or at once at the end.
  /// The sharer's is its player's place in the shared book, once a listener has been in step there (a
  /// share nobody joined is not a place together); a listener's is known only once it has the group's
  /// timing (never the 0 it shows while finding the place).
  func recordLastPlace(immediately: Bool = false) {
    switch role {
    case .sharer:
      guard let target = sharerTarget, target.hasEverBeenEstablished, target.holdsSharedBook else { return }
      lastPlace.record(target.bookTime, at: now(), immediately: immediately)
    case .listener:
      guard bridge?.hasGroupTiming == true, let listener else { return }
      lastPlace.record(listener.positionForSaving, at: now(), immediately: immediately)
    case nil:
      return
    }
  }

  private func keepSharersPlaceAsBookmark(_ place: TimeInterval, item: PlayableItem) {
    guard let library = progressLibrary else { return }
    let note = "listen_together_bookmark_place_before".localized
    let existing = library.getBookmarks(of: .user, relativePath: item.relativePath) ?? []
    guard !existing.contains(where: { $0.note == note && abs($0.time - floor(place)) < 2 }) else { return }
    guard let bookmark = library.createBookmark(
      at: place, relativePath: item.relativePath, uuid: item.uuid, type: .user)
    else { return }
    library.addNote(note, bookmark: bookmark)
    Self.logger.info("Listen Together: kept the sharer's own place as a bookmark")
  }
}
