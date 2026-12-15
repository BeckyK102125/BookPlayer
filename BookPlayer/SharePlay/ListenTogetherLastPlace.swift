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
  /// What to say once the share has started, when `startPlace` moved the sharer to the group's place
  /// (SR15-01). Taken once by `shareStartAnnouncement`.
  var startNotice: String?

  init(store: ListenTogetherLastPlaceStore) {
    self.store = store
  }

  /// A session starts with this book. Nil (no fingerprint) records nothing.
  func begin(_ fingerprint: BookFingerprint?) {
    self.fingerprint = fingerprint
    lastWritten = nil
    startNotice = nil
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
    let keptBookmark = abs(together - ownPlace) > Self.ownPlaceBookmarkThreshold
      && keepSharersPlaceAsBookmark(ownPlace, item: item)
    let noticeKey = keptBookmark
      ? "listen_together_start_place_bookmark_announcement" : "listen_together_start_place_announcement"
    lastPlace.startNotice = String(format: noticeKey.localized, TimeParser.formatTime(together))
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

  /// What is said once the sharer's own session has started: "Listen Together started" (when
  /// `startedAnnouncement` says it) and the start-place notice, as one announcement so neither cuts
  /// the other off. The notice is also said on a FaceTime start, where nothing else is (SR15-01).
  func shareStartAnnouncement(forShare shareID: UUID, late: Bool) -> String? {
    let notice = lastPlace.startNotice
    lastPlace.startNotice = nil
    let parts = [startedAnnouncement(forShare: shareID, late: late), notice].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }

  /// True when the sharer's own place is saved as the bookmark, newly or already (the same bookmark
  /// from an earlier share), so the announcement can say where it is.
  private func keepSharersPlaceAsBookmark(_ place: TimeInterval, item: PlayableItem) -> Bool {
    guard let library = progressLibrary else { return false }
    let note = "listen_together_bookmark_place_before".localized
    let existing = library.getBookmarks(of: .user, relativePath: item.relativePath) ?? []
    guard !existing.contains(where: { $0.note == note && abs($0.time - floor(place)) < 2 }) else { return true }
    guard let bookmark = library.createBookmark(
      at: place, relativePath: item.relativePath, uuid: item.uuid, type: .user)
    else { return false }
    library.addNote(note, bookmark: bookmark)
    Self.logger.info("Listen Together: kept the sharer's own place as a bookmark")
    return true
  }
}
