@testable import BookPlayer
@testable import BookPlayerKit
import Combine
import Foundation
import Testing

/// "Last place together" (Start Testing af0d15e8): every phone remembers the group's place per book,
/// and the next share of that book starts there, whoever shares it.
@MainActor
@Suite("Listen Together last place together")
struct ListenTogetherLastPlaceTests {
  private let book = BookFingerprint(
    title: "Dune", author: "Frank Herbert", duration: 3600,
    files: [.init(bookStart: 0, duration: 3600, byteSize: 50_000_000)], sampleHash: "abc")
  private let otherBook = BookFingerprint(
    title: "Emma", author: "Jane Austen", duration: 1800,
    files: [.init(bookStart: 0, duration: 1800, byteSize: 20_000_000)], sampleHash: "def")
  private let date = Date(timeIntervalSince1970: 1_000_000)
  private let placeBeforeNote = "Your place before Listen Together"

  private func withDefaults(_ body: (UserDefaults) async throws -> Void) async rethrows {
    let name = "LastPlaceTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try await body(defaults)
  }

  // MARK: The store

  @Test func aRecordedPlaceIsFoundForTheSameBook() async {
    await withDefaults { defaults in
      let store = ListenTogetherLastPlaceStore(defaults: defaults)
      #expect(store.place(for: book) == nil)
      store.record(600, for: book, at: date)
      #expect(store.place(for: book) == 600)
      #expect(store.place(for: otherBook) == nil, "another book has no place")
    }
  }

  @Test func eachBookKeepsOnePlace() async {
    await withDefaults { defaults in
      let store = ListenTogetherLastPlaceStore(defaults: defaults)
      store.record(600, for: book, at: date)
      store.record(900, for: book, at: date.addingTimeInterval(60))
      #expect(store.place(for: book) == 900)
      #expect(store.entries.count == 1)
    }
  }

  /// The listener's own copy has other tags (another sample hash) but the same recording.
  @Test func anotherCopyOfTheSameRecordingFindsThePlace() async {
    await withDefaults { defaults in
      let store = ListenTogetherLastPlaceStore(defaults: defaults)
      store.record(600, for: book, at: date)
      let ownCopy = BookFingerprint(
        title: "Dune ", author: "frank herbert", duration: 3601,
        files: [.init(bookStart: 0, duration: 3601, byteSize: 50_100_000)], sampleHash: "zzz")
      #expect(store.place(for: ownCopy) == 600)
    }
  }

  @Test func onlyTheNewestBooksAreKept() async {
    await withDefaults { defaults in
      let store = ListenTogetherLastPlaceStore(defaults: defaults)
      for index in 0...ListenTogetherLastPlaceStore.limit {
        let fingerprint = BookFingerprint(
          title: "Book \(index)", author: "A", duration: Double(100 + index * 10),
          files: [.init(bookStart: 0, duration: Double(100 + index * 10), byteSize: 1000)], sampleHash: "\(index)")
        store.record(Double(index), for: fingerprint, at: date.addingTimeInterval(Double(index)))
      }
      #expect(store.entries.count == ListenTogetherLastPlaceStore.limit)
      #expect(store.entries.first?.fingerprint.sampleHash == "\(ListenTogetherLastPlaceStore.limit)")
      #expect(!store.entries.contains { $0.fingerprint.sampleHash == "0" }, "the oldest is forgotten")
    }
  }

  @Test(arguments: [-1, Double.nan, Double.infinity])
  func anImpossiblePlaceIsNotKept(_ place: Double) async {
    await withDefaults { defaults in
      let store = ListenTogetherLastPlaceStore(defaults: defaults)
      store.record(place, for: book, at: date)
      #expect(store.place(for: book) == nil)
    }
  }

  // MARK: The recorder

  @Test func theRecorderWritesEveryFewSecondsAndAlwaysAtTheEnd() async {
    await withDefaults { defaults in
      let recorder = ListenTogetherLastPlaceRecorder(store: ListenTogetherLastPlaceStore(defaults: defaults))
      recorder.record(100, at: date)
      #expect(recorder.store.place(for: book) == nil, "nothing without a book")
      recorder.begin(book)
      recorder.record(100, at: date)
      recorder.record(103, at: date)
      #expect(recorder.store.place(for: book) == 100, "under 5 s of movement waits")
      recorder.record(105, at: date)
      #expect(recorder.store.place(for: book) == 105)
      recorder.record(106, at: date, immediately: true)
      #expect(recorder.store.place(for: book) == 106, "the final write always runs")
      recorder.end()
      recorder.record(500, at: date, immediately: true)
      #expect(recorder.store.place(for: book) == 106, "nothing after the session ends")
    }
  }

  // MARK: Starting a share

  @Test func aShareStartsAtTheGroupsLastPlaceAndKeepsTheOwnPlaceAsABookmark() async throws {
    try await withDefaults { defaults in
      ListenTogetherLastPlaceStore(defaults: defaults).record(600, for: book, at: date)
      let session = SessionFixture(defaults: defaults)
      defer { session.endAll() }
      let item = PlayableItem.stub(currentTime: 1234, duration: 3600)
      session.playerManager.currentItem = item
      let bookmark = SimpleBookmark(time: 1234, note: nil, type: .user, relativePath: item.relativePath, uuid: item.uuid)
      session.library.createBookmarkAtRelativePathUuidTypeReturnValue = bookmark
      let service = session.makeService()
      #expect(service.startSharingSession(with: FakeTransport(), item: item, shareID: UUID(), fingerprint: book))

      #expect(service.sharerTarget?.startPosition == 600)
      #expect(service.sharerTarget?.bookTime == 600)
      #expect(session.playerManager.jumpToRecordBookmarkReceivedInvocations.map(\.time) == [600])
      #expect(session.playerManager.jumpToRecordBookmarkReceivedArguments?.recordBookmark == false)
      let created = try #require(session.library.createBookmarkAtRelativePathUuidTypeReceivedArguments)
      #expect(created.time == 1234)
      #expect(created.relativePath == item.relativePath)
      #expect(created.type == .user)
      #expect(session.library.addNoteBookmarkReceivedArguments?.note == placeBeforeNote)
      #expect(session.control.transitions.first?.time == 600, "the group is asked to start there")
    }
  }

  @Test func anOwnPlaceWithin30SecondsGetsNoBookmark() async {
    await withDefaults { defaults in
      ListenTogetherLastPlaceStore(defaults: defaults).record(1220, for: book, at: date)
      let session = SessionFixture(defaults: defaults)
      defer { session.endAll() }
      let item = PlayableItem.stub(currentTime: 1234, duration: 3600)
      session.playerManager.currentItem = item
      let service = session.makeService()
      service.startSharingSession(with: FakeTransport(), item: item, shareID: UUID(), fingerprint: book)
      #expect(service.sharerTarget?.startPosition == 1220)
      #expect(!session.library.createBookmarkAtRelativePathUuidTypeCalled)
    }
  }

  @Test func withoutAPlaceTogetherTheShareStartsAtTheOwnPlace() async {
    await withDefaults { defaults in
      ListenTogetherLastPlaceStore(defaults: defaults).record(600, for: otherBook, at: date)
      let session = SessionFixture(defaults: defaults)
      defer { session.endAll() }
      let item = PlayableItem.stub(currentTime: 1234, duration: 3600)
      session.playerManager.currentItem = item
      let service = session.makeService()
      service.startSharingSession(with: FakeTransport(), item: item, shareID: UUID(), fingerprint: book)
      #expect(service.sharerTarget?.startPosition == 1234)
      #expect(!session.playerManager.jumpToRecordBookmarkCalled)
      #expect(!session.library.createBookmarkAtRelativePathUuidTypeCalled)
    }
  }

  @Test func aBookNotInThePlayerHasItsSavedPlaceMoved() async {
    await withDefaults { defaults in
      ListenTogetherLastPlaceStore(defaults: defaults).record(600, for: book, at: date)
      let session = SessionFixture(defaults: defaults)
      defer { session.endAll() }
      let item = PlayableItem.stub(currentTime: 1234, duration: 3600)
      session.playerManager.currentItem = nil
      let service = session.makeService()
      service.startSharingSession(with: FakeTransport(), item: item, shareID: UUID(), fingerprint: book)
      #expect(service.sharerTarget?.startPosition == 600)
      #expect(!session.playerManager.jumpToRecordBookmarkCalled)
      let saved = session.library.updatePlaybackTimeRelativePathTimeDateScheduleSaveReceivedArguments
      #expect(saved?.relativePath == item.relativePath)
      #expect(saved?.time == 600)
      #expect(item.currentTime == 600)
    }
  }

  // MARK: Saying where the share starts (SR15-01)

  /// Starts a share with this phone's own place at 1234 s and, when given, the group's place stored.
  private func startShare(
    groupPlace: TimeInterval?, defaults: UserDefaults
  ) -> (SessionFixture, SharePlaySessionService, UUID) {
    if let groupPlace { ListenTogetherLastPlaceStore(defaults: defaults).record(groupPlace, for: book, at: date) }
    let session = SessionFixture(defaults: defaults)
    let item = PlayableItem.stub(currentTime: 1234, duration: 3600)
    session.playerManager.currentItem = item
    session.library.createBookmarkAtRelativePathUuidTypeReturnValue = SimpleBookmark(
      time: 1234, note: nil, type: .user, relativePath: item.relativePath, uuid: item.uuid)
    let service = session.makeService()
    let shareID = UUID()
    service.startSharingSession(with: FakeTransport(), item: item, shareID: shareID, fingerprint: book)
    return (session, service, shareID)
  }

  @Test func aMoveOfMoreThan30SecondsSaysWhereAndNamesTheBookmarkOnce() async {
    await withDefaults { defaults in
      let (session, service, shareID) = startShare(groupPlace: 600, defaults: defaults)
      defer { session.endAll() }
      let expected = String(
        format: "listen_together_start_place_bookmark_announcement".localized, TimeParser.formatTime(600))
      #expect(expected.contains(placeBeforeNote))
      #expect(service.shareStartAnnouncement(forShare: shareID, late: false) == expected, "FaceTime start")
      #expect(service.shareStartAnnouncement(forShare: shareID, late: false) == nil, "said once")
    }
  }

  @Test func aSmallMoveSaysWhereWithoutTheBookmark() async {
    await withDefaults { defaults in
      let (session, service, shareID) = startShare(groupPlace: 1220, defaults: defaults)
      defer { session.endAll() }
      let expected = String(format: "listen_together_start_place_announcement".localized, TimeParser.formatTime(1220))
      #expect(service.shareStartAnnouncement(forShare: shareID, late: false) == expected)
    }
  }

  @Test func withoutAPlaceTogetherNothingNewIsSaid() async {
    await withDefaults { defaults in
      let (session, service, shareID) = startShare(groupPlace: nil, defaults: defaults)
      defer { session.endAll() }
      #expect(service.shareStartAnnouncement(forShare: shareID, late: false) == nil)
      #expect(
        service.shareStartAnnouncement(forShare: shareID, late: true)
          == "listen_together_started_late_announcement".localized)
    }
  }

  @Test func listenTogetherStartedAndTheStartPlaceAreOneAnnouncement() async {
    await withDefaults { defaults in
      let (session, service, shareID) = startShare(groupPlace: 600, defaults: defaults)
      defer { session.endAll() }
      let notice = String(
        format: "listen_together_start_place_bookmark_announcement".localized, TimeParser.formatTime(600))
      #expect(
        service.shareStartAnnouncement(forShare: shareID, late: true)
          == "listen_together_started_late_announcement".localized + " " + notice)
    }
  }

  // MARK: Recording during a session

  @Test func theSharerRecordsOnlyOnceAListenerIsInStep() async {
    await withDefaults { defaults in
      let session = SessionFixture(defaults: defaults)
      defer { session.endAll() }
      let item = PlayableItem.stub(currentTime: 1234, duration: 3600)
      session.playerManager.currentItem = item
      let service = session.makeService(), transport = FakeTransport()
      service.startSharingSession(with: transport, item: item, shareID: UUID(), fingerprint: book)
      let store = ListenTogetherLastPlaceStore(defaults: defaults)
      session.timers.advance(by: .seconds(6))
      #expect(store.place(for: book) == nil, "a share nobody joined is no place together")

      let me = UUID(), becky = UUID()
      transport.emit(.participantsChanged(count: 1, ids: [me]))
      await session.waitUntil { service.hasParticipantBaseline }
      transport.emit(.participantsChanged(count: 2, ids: [me, becky]))
      await session.waitUntil { service.participantCount == 2 }
      transport.emit(.inStep(at: 1234, from: becky))
      await session.waitUntil { service.sharerTarget?.isGroupEstablished == true }
      session.timers.advance(by: .seconds(6))
      #expect(store.place(for: book) == 1234, "the heartbeat records the group's place")

      item.currentTime = 1302
      service.end()
      #expect(store.place(for: book) == 1302, "the end records the last place")
    }
  }

  @Test func aListenerRecordsTheGroupsPlaceOnceItIsKnown() async {
    await withDefaults { defaults in
      let session = SessionFixture(defaults: defaults)
      defer { session.endAll() }
      let service = session.makeService(), transport = FakeTransport(), id = UUID()
      #expect(service.startListening(with: transport, shareID: id, shared: book))
      transport.emit(.message(.manifest(SessionFixture.manifest(id))))
      await session.waitUntil { service.listener != nil }
      let store = ListenTogetherLastPlaceStore(defaults: defaults)
      service.leave()
      #expect(store.place(for: book) == nil, "never the place shown while finding the group's place")

      let rejoined = session.makeService(), second = FakeTransport(), secondID = UUID()
      rejoined.startListening(with: second, shareID: secondID, shared: book)
      second.emit(.message(.manifest(SessionFixture.manifest(secondID))))
      await session.waitUntil { rejoined.listener != nil }
      rejoined.bridge?.handleSeek(itemTime: 12)
      let expected = rejoined.listener?.positionForSaving
      rejoined.leave()
      #expect(expected != nil)
      #expect(store.place(for: book) == expected)
    }
  }
}

/// A sharer or listener service on a fake clock, with mocks for the player and the library.
@MainActor
private final class SessionFixture {
  let defaults: UserDefaults
  let playerManager = PlayerManagerProtocolMock()
  let library = LibraryServiceProtocolMock()
  let timers = ManualScheduler()
  let control = LastPlaceControl()
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent("LastPlace-\(UUID())")
  private var services: [SharePlaySessionService] = []
  private let base = Date(timeIntervalSince1970: 1_000_000)

  init(defaults: UserDefaults) {
    self.defaults = defaults
    playerManager.isPlayingPublisherReturnValue = Just(false).eraseToAnyPublisher()
    playerManager.currentSpeedPublisherReturnValue = Just(Float(1)).eraseToAnyPublisher()
    playerManager.underlyingIsPlaying = false
    playerManager.underlyingCurrentSpeed = 1
  }

  func makeService() -> SharePlaySessionService {
    let service = SharePlaySessionService(
      playerManager: playerManager,
      storage: ShareStorage(root: root),
      announcer: ListenTogetherAnnouncer(post: { _ in }),
      defaults: defaults,
      progressLibrary: library,
      appSystem: FakeAppSystem())
    service.scheduleSessionTimer = timers.schedule
    service.schedule = timers.schedule
    service.messages.schedule = timers.schedule
    service.messages.postNotification = { _, _ in false }
    let timers = self.timers, base = self.base
    service.now = {
      let elapsed = timers.now.components
      return base.addingTimeInterval(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
    }
    let control = self.control
    service.coordinatorControlFactory = { control }
    services.append(service)
    return service
  }

  func endAll() {
    services.forEach { $0.end() }
    services = []
    try? FileManager.default.removeItem(at: root)
  }

  func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  static func manifest(_ id: UUID) -> SharedBookManifest {
    SharedBookManifest(
      shareID: id, title: "Dune", author: "Frank Herbert", duration: 20,
      chapters: [SharedChapter(title: "One", start: 0, duration: 20)],
      pieces: (0..<2).map { SharedPiece(index: $0, bookStart: Double($0) * 10, duration: 10, byteSize: 1) })
  }
}

/// Records the bridge's proposals to the coordinator.
@MainActor
private final class LastPlaceControl: ListenTogetherCoordinatorControlling {
  struct Transition: Equatable {
    let identifier: String?
    let time: TimeInterval?
    let rate: Float
  }

  var transitions: [Transition] = []

  func coordinateRateChange(to rate: Float) {}
  func coordinateSeek(to bookTime: TimeInterval) {}
  func beginStallSuspension() -> () -> Void { {} }
  func transitionToItem(withIdentifier identifier: String?, proposingTime time: TimeInterval?, rate: Float) {
    transitions.append(Transition(identifier: identifier, time: time, rate: rate))
  }
  func reapplyCurrentItemState() {}
}
