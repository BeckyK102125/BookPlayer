//
//  HardcoverStatusOrderTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

@testable import BookPlayer
@testable import BookPlayerKit
import XCTest

/// A book's status updates reach Hardcover and the library in the order they were asked for, and
/// an answer that arrives after the book was linked to another Hardcover book leaves that link
/// alone (BP-20261112-16)
final class HardcoverStatusOrderTests: HardcoverAPITestCase {
  private var library: StatusLibrary { libraryService as! StatusLibrary }

  override func makeLibraryService() -> LibraryServiceProtocolMock {
    StatusLibrary()
  }

  override func setUp() {
    super.setUp()
    library.book = SimpleHardcoverBook(
      id: 12345,
      artworkURL: nil,
      title: "Book",
      author: "Author",
      status: .library,
      userBookID: 77
    )
    HardcoverAPIStub.answer("InsertUserBook", with: #"{"data":{"insert_user_book":{"id":77}}}"#)
    HardcoverAPIStub.delay("InsertUserBook", by: 0.5) { Self.statusId(in: $0) == 2 }
  }

  func testReadAskedForWhileCurrentlyReadingIsOnItsWayEndsAsRead() async {
    let reading = Task { await sut.updateExternalResources(for: "book.m4b", to: .reading) }
    await waitForStatusRequest(2)

    await sut.updateExternalResources(for: "book.m4b", to: .read)
    await reading.value

    XCTAssertEqual(statusRequests(), [2, 3], "Read is sent once Currently Reading has been answered")
    XCTAssertEqual(library.savedStatuses, [.reading, .read])
    XCTAssertEqual(library.book?.status, .read)
  }

  func testALinkChosenWhileAStatusIsOnItsWayStands() async {
    let reading = Task { await sut.updateExternalResources(for: "book.m4b", to: .reading) }
    await waitForStatusRequest(2)

    library.book = SimpleHardcoverBook(id: 999, artworkURL: nil, title: "Other", author: "Author", status: .library)
    await reading.value

    XCTAssertEqual(library.book?.id, 999)
    XCTAssertEqual(library.book?.status, .library)
    XCTAssertEqual(library.savedStatuses, [], "The late answer belongs to the old link")
  }

  // MARK: - Helpers

  private static func statusId(in variables: [String: Any]) -> Int? {
    (variables["object"] as? [String: Any])?["status_id"] as? Int
  }

  private func statusRequests() -> [Int] {
    HardcoverAPIStub.variables(of: "InsertUserBook").compactMap(Self.statusId(in:))
  }

  private func waitForStatusRequest(_ status: Int) async {
    let deadline = Date().addingTimeInterval(2)
    while !statusRequests().contains(status), Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(statusRequests().contains(status), "Status \(status) was never sent")
  }
}

/// One book linked to Hardcover book 12345, its Hardcover reference kept behind a lock. It
/// overrides the generated methods, whose call counters aren't safe across threads
private final class StatusLibrary: LibraryServiceProtocolMock {
  private let lock = NSLock()
  private var _book: SimpleHardcoverBook?
  private var _savedStatuses = [HardcoverBook.Status]()

  var book: SimpleHardcoverBook? {
    get { lock.withLock { _book } }
    set { lock.withLock { _book = newValue } }
  }

  var savedStatuses: [HardcoverBook.Status] {
    lock.withLock { _savedStatuses }
  }

  override func getHardcoverBook(for relativePath: String) async -> SimpleHardcoverBook? {
    book
  }

  override func setHardcoverBook(_ hardcoverBook: SimpleHardcoverBook?, for relativePath: String) async {
    lock.withLock {
      _book = hardcoverBook
      if let status = hardcoverBook?.status {
        _savedStatuses.append(status)
      }
    }
  }

  override func getExternalResources(for relativePath: String) async -> [SimpleExternalResource] {
    [
      SimpleExternalResource(
        providerName: ExternalResource.ProviderName.hardcover.rawValue,
        providerId: "12345",
        syncStatus: ExternalResource.SyncStatus.stream.rawValue,
        lastSyncedAt: nil
      )
    ]
  }
}
