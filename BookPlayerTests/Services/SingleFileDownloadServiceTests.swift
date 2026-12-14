//
//  SingleFileDownloadServiceTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import Combine
import Foundation
import XCTest

@testable import BookPlayer
@testable import BookPlayerKit

/// BP-20261112-14: one download at a time, even while the first task is still being created,
/// and each finished file goes to the folder its own request asked for.
@MainActor
final class SingleFileDownloadServiceTests: XCTestCase {
  /// Holds each task creation until the test releases it
  private final class HeldDownloadClient: NetworkClientMock, @unchecked Sendable {
    // Safe: every stored property is read and written under `lock`
    private let lock = NSLock()
    private var _requested = [String]()
    private var _gates = [String: CheckedContinuation<Void, Never>]()
    private var _tasks = [String: URLSessionTask]()

    var requested: [String] { lock.withLock { _requested } }

    func isHolding(_ taskDescription: String) -> Bool {
      lock.withLock { _gates[taskDescription] != nil }
    }

    func task(for taskDescription: String) -> URLSessionTask? {
      lock.withLock { _tasks[taskDescription] }
    }

    func release(_ taskDescription: String) {
      let gate = lock.withLock { _gates.removeValue(forKey: taskDescription) }
      gate?.resume()
    }

    override func download(
      request: URLRequest,
      taskDescription: String?,
      session: URLSession
    ) async -> URLSessionTask {
      let description = taskDescription ?? ""
      // Never resumed: the test delivers its end through the service's delegate
      let task = URLSession.shared.downloadTask(with: request)
      task.taskDescription = description
      lock.withLock {
        _requested.append(description)
        _tasks[description] = task
      }
      await withCheckedContinuation { continuation in
        lock.withLock { _gates[description] = continuation }
      }
      return task
    }
  }

  private var client: HeldDownloadClient!
  private var service: SingleFileDownloadService!
  private var createdFolders = [URL]()

  private let urlA = URL(string: "https://media.example/a.mp3")!
  private let urlB = URL(string: "https://media.example/b.mp3")!
  private var descriptionA: String { SingleFileDownloadService.taskDescription(for: urlA) }
  private var descriptionB: String { SingleFileDownloadService.taskDescription(for: urlB) }

  override func setUp() {
    super.setUp()
    client = HeldDownloadClient(mockedResponse: Empty())
    service = SingleFileDownloadService(networkClient: client)
  }

  override func tearDown() {
    client.release(descriptionA)
    client.release(descriptionB)
    for folder in createdFolders {
      try? FileManager.default.removeItem(at: folder)
    }
    service = nil
    client = nil
    super.tearDown()
  }

  func testASecondStartWaitsWhileTheFirstTaskIsBeingCreated() async throws {
    service.handleDownload(urlA)
    try await waitUntil { client.isHolding(descriptionA) }

    service.handleDownload(urlB)
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(client.requested, [descriptionA], "B must not start while A's task is still being created")
    XCTAssertTrue(service.isDownloading)
  }

  func testTheNextDownloadStartsWhenTheCurrentOneEnds() async throws {
    // No folder: the file goes to Documents itself
    createdFolders = [DataManager.getDocumentsFolderURL().appendingPathComponent("a.mp3")]
    service.handleDownload(urlA)
    service.handleDownload(urlB)
    try await waitUntil { client.isHolding(descriptionA) }
    client.release(descriptionA)

    try finish(descriptionA, fileNamed: "a.mp3")
    try await waitUntil { client.isHolding(descriptionB) }

    XCTAssertEqual(client.requested, [descriptionA, descriptionB])
  }

  /// A download can end before creating its task returns: it still lands in its own folder,
  /// and the next one starts
  func testAFileThatFinishesBeforeItsTaskReturnsGoesToItsOwnFolder() async throws {
    let folderA = "BP14-A-\(UUID().uuidString)"
    let folderB = "BP14-B-\(UUID().uuidString)"
    createdFolders = [folderA, folderB].map { DataManager.getDocumentsFolderURL().appendingPathComponent($0) }

    service.handleDownload(urlA, folderName: folderA)
    service.handleDownload(urlB, folderName: folderB)
    try await waitUntil { client.isHolding(descriptionA) }

    try finish(descriptionA, fileNamed: "a.mp3")
    client.release(descriptionA)
    try await waitUntil { client.isHolding(descriptionB) }
    client.release(descriptionB)
    try finish(descriptionB, fileNamed: "b.mp3")

    let fileManager = FileManager.default
    XCTAssertTrue(fileManager.fileExists(atPath: createdFolders[0].appendingPathComponent("a.mp3").path))
    XCTAssertTrue(fileManager.fileExists(atPath: createdFolders[1].appendingPathComponent("b.mp3").path))
    XCTAssertFalse(fileManager.fileExists(atPath: createdFolders[1].appendingPathComponent("a.mp3").path))
  }

  // MARK: - AQL20-02, AQL20-03: the folder a media server names

  func testServerNamesBecomeOneNameInsideDocuments() {
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("Fantasy"), "Fantasy")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("  Book 1.m4b "), "Book 1.m4b")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("Sci-Fi/Fantasy"), "Sci-Fi - Fantasy")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("../../var"), "var")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("a/../b"), "a - b")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent(".hidden"), "hidden")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("Mr. Smith..."), "Mr. Smith...")
    XCTAssertNil(SingleFileDownloadService.safePathComponent(".."))
    XCTAssertNil(SingleFileDownloadService.safePathComponent("."))
    XCTAssertNil(SingleFileDownloadService.safePathComponent("/"))
    // Dots mixed with spaces (SR13-01)
    XCTAssertNil(SingleFileDownloadService.safePathComponent(". .."))
    XCTAssertNil(SingleFileDownloadService.safePathComponent(". ."))
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("a/. .."), "a")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent(". .hidden"), "hidden")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent(". .. /Fantasy"), "Fantasy")
    XCTAssertNil(SingleFileDownloadService.safePathComponent("../.."))
    XCTAssertNil(SingleFileDownloadService.safePathComponent("   "))
    // A dot joined to a combining mark or variation selector is still a leading dot on disk (SR14-01)
    XCTAssertEqual(SingleFileDownloadService.safePathComponent(".\u{301}x"), "x")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent(".\u{FE0F}x"), "x")
    XCTAssertEqual(SingleFileDownloadService.safePathComponent(". .\u{301} Fantasy"), "Fantasy")
    XCTAssertNil(SingleFileDownloadService.safePathComponent(".\u{301}"))
    XCTAssertNil(SingleFileDownloadService.safePathComponent(".\u{301}.\u{FE0F}"))
    // Accented names that don't start with a dot keep their marks
    XCTAssertEqual(SingleFileDownloadService.safePathComponent("Cafe\u{301}"), "Cafe\u{301}")
  }

  func testAFolderNameThatClimbsOutOfDocumentsStaysInside() async throws {
    let name = "AQL20-\(UUID().uuidString)"
    let documents = DataManager.getDocumentsFolderURL()
    let outside = documents.appendingPathComponent("../../\(name)").standardizedFileURL
    createdFolders = [documents.appendingPathComponent(name), outside]

    service.handleDownload(urlA, folderName: "../../\(name)")
    try await waitUntil { client.isHolding(descriptionA) }
    try finish(descriptionA, fileNamed: "a.mp3")

    let fileManager = FileManager.default
    XCTAssertTrue(fileManager.fileExists(atPath: createdFolders[0].appendingPathComponent("a.mp3").path))
    XCTAssertFalse(fileManager.fileExists(atPath: outside.path), "nothing may be created outside Documents")
  }

  func testWhenItsFolderCantBeMadeTheFileStillReachesDocuments() async throws {
    let name = "AQL20-clash-\(UUID().uuidString)"
    let documents = DataManager.getDocumentsFolderURL()
    let clash = documents.appendingPathComponent(name)
    createdFolders = [clash, documents.appendingPathComponent("a.mp3")]
    // A file already holds the folder's name, so the folder can't be created
    try Data("not a folder".utf8).write(to: clash)
    var errors = 0
    let subscription = service.eventsPublisher.sink { event in
      if case .error = event { errors += 1 }
    }
    defer { subscription.cancel() }

    service.handleDownload(urlA, folderName: name)
    try await waitUntil { client.isHolding(descriptionA) }
    try finish(descriptionA, fileNamed: "a.mp3")

    let fileManager = FileManager.default
    XCTAssertTrue(fileManager.fileExists(atPath: documents.appendingPathComponent("a.mp3").path))
    XCTAssertEqual(try Data(contentsOf: clash), Data("not a folder".utf8), "the existing file is left alone")
    XCTAssertEqual(errors, 0)
  }

  // MARK: - Helpers

  /// Delivers the end of a download the way the session's delegate does, with a temporary file
  private func finish(_ taskDescription: String, fileNamed name: String) throws {
    let task = try XCTUnwrap(client.task(for: taskDescription))
    let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    try Data("audio".utf8).write(to: fileURL)
    service.progressDelegate.didFinishDownloadingTask?(task, fileURL, nil)
  }

  private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("timed out")
  }
}
