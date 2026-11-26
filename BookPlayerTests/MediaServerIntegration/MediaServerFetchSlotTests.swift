//
//  MediaServerFetchSlotTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

@testable import BookPlayer
import XCTest

/// BP-20261112-17, -18: a replaced or cancelled library fetch never applies its results or shows
/// its error, and only the current fetch frees the slot.
@MainActor
final class MediaServerFetchSlotTests: XCTestCase {
  func testReplacedFetch_finishingLate_neverAppliesAndKeepsTheSlotBusy() async {
    let slot = MediaServerFetchSlot()
    let oldGate = FetchGate()
    let newGate = FetchGate()
    let oldReturned = expectation(description: "old fetch returned")
    let newReturned = expectation(description: "new fetch returned")
    let log = FetchLog()

    slot.start {
      defer { oldReturned.fulfill() }
      try await oldGate.wait()
      return { log.entries.append("old") }
    } onError: { _ in
      log.entries.append("old error")
    }
    slot.start {
      defer { newReturned.fulfill() }
      try await newGate.wait()
      return { log.entries.append("new") }
    } onError: { _ in
      log.entries.append("new error")
    }

    // The old request finishes after it was replaced, with a result rather than a cancellation
    oldGate.finish()
    await fulfillment(of: [oldReturned], timeout: 5)

    XCTAssertEqual(log.entries, [])
    XCTAssertTrue(slot.isBusy, "the old fetch freed the slot while its replacement runs")

    newGate.finish()
    await fulfillment(of: [newReturned], timeout: 5)

    XCTAssertEqual(log.entries, ["new"])
    XCTAssertFalse(slot.isBusy)
  }

  func testCancelledFetch_failingWithURLErrorCancelled_showsNoError() async {
    let slot = MediaServerFetchSlot()
    let gate = FetchGate()
    let returned = expectation(description: "fetch returned")
    let log = FetchLog()

    slot.start {
      defer { returned.fulfill() }
      try await gate.wait()
      return {}
    } onError: {
      log.entries.append("error: \($0)")
    }
    slot.cancel()

    gate.finish(.failure(URLError(.cancelled)))
    await fulfillment(of: [returned], timeout: 5)

    XCTAssertEqual(log.entries, [])
    XCTAssertFalse(slot.isBusy)
  }

  func testCurrentFetch_failing_reportsTheError() async {
    let slot = MediaServerFetchSlot()
    let gate = FetchGate()
    let returned = expectation(description: "fetch returned")
    let log = FetchLog()

    slot.start {
      defer { returned.fulfill() }
      try await gate.wait()
      return {}
    } onError: {
      log.entries.append("\(($0 as? URLError)?.code.rawValue ?? 0)")
    }

    gate.finish(.failure(URLError(.notConnectedToInternet)))
    await fulfillment(of: [returned], timeout: 5)

    XCTAssertEqual(log.entries, ["\(URLError.Code.notConnectedToInternet.rawValue)"])
    XCTAssertFalse(slot.isBusy)
  }
}

/// What the fetches applied or reported, in order
@MainActor
private final class FetchLog {
  var entries: [String] = []
}

/// Holds a fetch until the test finishes it, whether or not the fetch is already waiting
@MainActor
private final class FetchGate {
  private var result: Result<Void, any Error>?
  private var continuation: CheckedContinuation<Void, any Error>?

  func wait() async throws {
    if let result { return try result.get() }
    try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func finish(_ result: Result<Void, any Error> = .success(())) {
    if let continuation {
      self.continuation = nil
      continuation.resume(with: result)
    } else {
      self.result = result
    }
  }
}
