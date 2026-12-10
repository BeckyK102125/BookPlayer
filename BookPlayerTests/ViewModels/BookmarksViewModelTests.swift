//
//  BookmarksViewModelTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

@testable import BookPlayer
@testable import BookPlayerKit
import Combine
import XCTest

@MainActor
final class BookmarksViewModelTests: XCTestCase {
  private var playerManagerMock: PlayerManagerProtocolMock!
  private var libraryServiceMock: LibraryServiceProtocolMock!
  private var syncServiceMock: SyncServiceProtocolMock!
  /// What the library sends when it writes a book's bookmarks
  private var bookmarksUpdates: PassthroughSubject<String, Never>!

  override func setUp() {
    super.setUp()
    playerManagerMock = PlayerManagerProtocolMock()
    libraryServiceMock = LibraryServiceProtocolMock()
    syncServiceMock = BookmarkSyncServiceMock(gate: nil)
    bookmarksUpdates = PassthroughSubject<String, Never>()
    libraryServiceMock.bookmarksUpdatePublisher = bookmarksUpdates.eraseToAnyPublisher()

    playerManagerMock.currentItemPublisherReturnValue = Just(Self.makeItem(relativePath: "book.m4b"))
      .eraseToAnyPublisher()
  }

  private static func makeItem(relativePath: String) -> PlayableItem {
    PlayableItem(
      title: "title",
      author: "author",
      chapters: [
        PlayableChapter(
          title: "chapter 1",
          author: "author",
          start: 0,
          duration: 100,
          relativePath: relativePath,
          remoteURL: nil,
          externalURL: nil,
          index: 0
        )
      ],
      currentTime: 0,
      duration: 100,
      relativePath: relativePath,
      uuid: "uuid-\(relativePath)",
      parentFolder: nil,
      percentCompleted: 0,
      lastPlayDate: nil,
      isFinished: false,
      isBoundBook: false
    )
  }

  private func makeSUT() -> BookmarksViewModel {
    BookmarksViewModel(
      playerManager: playerManagerMock,
      libraryService: libraryServiceMock,
      syncService: syncServiceMock
    )
  }

  private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline, !condition() {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  func testBookmarkWrittenForTheBook_reloadsTheList() async throws {
    let sut = makeSUT()
    let bookmark = SimpleBookmark(time: 10, note: nil, type: .user, relativePath: "book.m4b", uuid: "uuid")
    libraryServiceMock.getBookmarksOfRelativePathClosure = { type, _ in
      type == .user ? [bookmark] : []
    }

    bookmarksUpdates.send("book.m4b")

    try await waitUntil { sut.userBookmarks.count == 1 }
    XCTAssertEqual(sut.userBookmarks.map(\.time), [10])
  }

  func testBurstOfBookmarkWrites_reloadsOnce() async throws {
    let sut = makeSUT()
    let callsAfterLoading = libraryServiceMock.getBookmarksOfRelativePathCallsCount
    let bookmark = SimpleBookmark(time: 10, note: nil, type: .user, relativePath: "book.m4b", uuid: "uuid")
    libraryServiceMock.getBookmarksOfRelativePathClosure = { type, _ in
      type == .user ? [bookmark] : []
    }

    for _ in 0..<5 {
      bookmarksUpdates.send("book.m4b")
    }

    try await waitUntil { sut.userBookmarks.count == 1 }
    try await Task.sleep(for: .milliseconds(300))
    /// One reload reads the four bookmark types once each
    XCTAssertEqual(libraryServiceMock.getBookmarksOfRelativePathCallsCount, callsAfterLoading + 4)
  }

  func testBookmarkWrittenForAnotherBook_doesNotReload() async throws {
    let sut = makeSUT()
    let callsAfterLoading = libraryServiceMock.getBookmarksOfRelativePathCallsCount

    bookmarksUpdates.send("another book.m4b")
    try await Task.sleep(for: .milliseconds(200))

    withExtendedLifetime(sut) {
      XCTAssertEqual(libraryServiceMock.getBookmarksOfRelativePathCallsCount, callsAfterLoading)
    }
  }

  /// BP-20261112-19: book A's cloud answer arriving after the player moved to book B
  func testLateBookmarkSyncForPreviousBook_doesNotReplaceTheNewBooksList() async throws {
    let currentItem = CurrentValueSubject<PlayableItem?, Never>(Self.makeItem(relativePath: "a.m4b"))
    playerManagerMock.currentItemPublisherReturnValue = currentItem.eraseToAnyPublisher()
    let gate = SyncGate()
    syncServiceMock = BookmarkSyncServiceMock(gate: gate)
    let sut = makeSUT()
    try await waitUntil { gate.isWaiting(for: "a.m4b") }

    currentItem.send(Self.makeItem(relativePath: "b.m4b"))
    try await waitUntil { gate.isWaiting(for: "b.m4b") }
    let bookmarkB = SimpleBookmark(time: 20, note: nil, type: .user, relativePath: "b.m4b", uuid: "b")
    gate.resume("b.m4b", with: [bookmarkB])
    try await waitUntil { sut.userBookmarks == [bookmarkB] }

    let bookmarkA = SimpleBookmark(time: 10, note: nil, type: .user, relativePath: "a.m4b", uuid: "a")
    gate.resume("a.m4b", with: [bookmarkA])
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(sut.userBookmarks, [bookmarkB])
  }

  /// The row label gets no book name (Becky, Dec 10) because of this: the lists are replaced with the
  /// new book's in the same step that changes the book, so no row of the previous book is left to
  /// pick. The guard and its announcement only cover a tap inside that same frame.
  func testChangingBook_replacesBothListsInTheSameStep() {
    let currentItem = CurrentValueSubject<PlayableItem?, Never>(Self.makeItem(relativePath: "a.m4b"))
    playerManagerMock.currentItemPublisherReturnValue = currentItem.eraseToAnyPublisher()
    libraryServiceMock.getBookmarksOfRelativePathClosure = { type, relativePath in
      [SimpleBookmark(time: 10, note: nil, type: type, relativePath: relativePath, uuid: "\(type)-\(relativePath)")]
    }
    let sut = makeSUT()
    XCTAssertEqual(Set((sut.userBookmarks + sut.automaticBookmarks).map(\.relativePath)), ["a.m4b"])

    currentItem.send(Self.makeItem(relativePath: "b.m4b"))

    // Checked synchronously, before any run loop turn: nothing from a.m4b survives the change
    XCTAssertEqual(sut.currentItem?.relativePath, "b.m4b")
    XCTAssertEqual(Set(sut.userBookmarks.map(\.relativePath)), ["b.m4b"])
    XCTAssertEqual(Set(sut.automaticBookmarks.map(\.relativePath)), ["b.m4b"])

    currentItem.send(nil)
    XCTAssertTrue(sut.userBookmarks.isEmpty)
    XCTAssertTrue(sut.automaticBookmarks.isEmpty)
  }

  func testSelectingThePreviousBooksBookmark_doesNotMoveTheNewBook() {
    let currentItem = CurrentValueSubject<PlayableItem?, Never>(Self.makeItem(relativePath: "a.m4b"))
    playerManagerMock.currentItemPublisherReturnValue = currentItem.eraseToAnyPublisher()
    let sut = makeSUT()
    var announcements = [String]()
    sut.announce = { announcements.append($0) }
    currentItem.send(Self.makeItem(relativePath: "b.m4b"))

    sut.handleBookmarkSelected(
      SimpleBookmark(time: 10, note: nil, type: .user, relativePath: "a.m4b", uuid: "a")
    )
    XCTAssertFalse(playerManagerMock.jumpToRecordBookmarkCalled)
    XCTAssertEqual(announcements, ["bookmark_from_previous_book".localized])

    sut.handleBookmarkSelected(
      SimpleBookmark(time: 20, note: nil, type: .user, relativePath: "b.m4b", uuid: "b")
    )
    XCTAssertEqual(playerManagerMock.jumpToRecordBookmarkReceivedArguments?.time ?? 0, 20.01, accuracy: 0.0001)
    XCTAssertEqual(announcements.count, 1, "the current book's bookmark plays without an announcement")
  }
}

/// Answers bookmark syncs without the generated mock's bookkeeping: it counts each call in plain stored
/// properties, and overlapping calls (they run off the main actor, one per book the player moves to) write those
/// at once, which Thread Sanitizer stops on. With a gate, each answer waits for the test; without one, it's nil.
private final class BookmarkSyncServiceMock: SyncServiceProtocolMock {
  private let gate: SyncGate?

  init(gate: SyncGate?) {
    self.gate = gate
  }

  override func syncBookmarksList(relativePath: String) async throws -> [SimpleBookmark]? {
    guard let gate else { return nil }
    return await gate.wait(for: relativePath)
  }
}

/// Holds each bookmark sync until the test answers it, so answers can arrive out of order
@MainActor
private final class SyncGate {
  private var continuations = [String: CheckedContinuation<[SimpleBookmark]?, Never>]()

  func wait(for relativePath: String) async -> [SimpleBookmark]? {
    await withCheckedContinuation { continuations[relativePath] = $0 }
  }

  func isWaiting(for relativePath: String) -> Bool {
    continuations[relativePath] != nil
  }

  func resume(_ relativePath: String, with bookmarks: [SimpleBookmark]?) {
    continuations.removeValue(forKey: relativePath)?.resume(returning: bookmarks)
  }
}
