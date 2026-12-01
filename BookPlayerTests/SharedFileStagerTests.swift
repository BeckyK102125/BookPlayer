//
//  SharedFileStagerTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

@testable import BookPlayerKit
import XCTest

/// Every file picked in the share sheet reaches the shared folder under its own name, or is
/// reported as failed: none is dropped or replaced silently (BP-20261112-22)
final class SharedFileStagerTests: XCTestCase {
  private var root: URL!
  private var sources: URL!
  private var folder: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SharedFileStagerTests-\(UUID().uuidString)")
    sources = root.appendingPathComponent("sources")
    folder = root.appendingPathComponent("SharedBP")
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  /// Makes a file with this name and contents in its own subfolder, so two can share a name
  private func makeSource(_ name: String, contents: String) throws -> URL {
    let directory = sources.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data(contents.utf8).write(to: url)
    return url
  }

  private func contents(of name: String) throws -> String {
    String(decoding: try Data(contentsOf: folder.appendingPathComponent(name)), as: UTF8.self)
  }

  func testTwoSelectedFilesWithTheSameNameAreBothKept() throws {
    let first = try makeSource("chapter.mp3", contents: "first")
    let second = try makeSource("chapter.mp3", contents: "second")

    let outcomes = SharedFileStager(folder: folder).stage([first, second])

    XCTAssertEqual(outcomes.map(\.source), [first, second])
    XCTAssertEqual(try outcomes[0].result.get().lastPathComponent, "chapter.mp3")
    XCTAssertEqual(try outcomes[1].result.get().lastPathComponent, "chapter 2.mp3")
    XCTAssertEqual(try contents(of: "chapter.mp3"), "first")
    XCTAssertEqual(try contents(of: "chapter 2.mp3"), "second")
  }

  func testAFileStillWaitingToBeImportedIsNotReplaced() throws {
    try Data("waiting".utf8).write(to: folder.appendingPathComponent("chapter.mp3"))
    try Data("waiting too".utf8).write(to: folder.appendingPathComponent("chapter 2.mp3"))
    let source = try makeSource("chapter.mp3", contents: "new")

    let outcomes = SharedFileStager(folder: folder).stage([source])

    XCTAssertEqual(try outcomes[0].result.get().lastPathComponent, "chapter 3.mp3")
    XCTAssertEqual(try contents(of: "chapter.mp3"), "waiting")
    XCTAssertEqual(try contents(of: "chapter 2.mp3"), "waiting too")
    XCTAssertEqual(try contents(of: "chapter 3.mp3"), "new")
  }

  func testAFolderWithATakenNameGetsANumber() throws {
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent("My Book"),
      withIntermediateDirectories: true
    )
    let source = sources.appendingPathComponent("My Book")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try Data("part".utf8).write(to: source.appendingPathComponent("01.mp3"))

    let outcomes = SharedFileStager(folder: folder).stage([source])

    XCTAssertEqual(try outcomes[0].result.get().lastPathComponent, "My Book 2")
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("My Book 2/01.mp3").path))
  }

  /// A copy that fails (no space, no permission) is reported for that file; the others still copy
  func testAFailedCopyIsReportedAndTheRestStillCopy() throws {
    let good = try makeSource("good.mp3", contents: "good")
    let bad = try makeSource("bad.mp3", contents: "bad")
    let stager = SharedFileStager(folder: folder) { source, destination in
      if source == bad { throw CocoaError(.fileWriteOutOfSpace) }
      try FileManager.default.copyItem(at: source, to: destination)
    }

    let outcomes = stager.stage([bad, good])

    XCTAssertEqual(outcomes.map(\.source), [bad, good])
    guard case .failure(let error) = outcomes[0].result else {
      return XCTFail("The failed copy is reported")
    }
    XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
    XCTAssertEqual(try outcomes[1].result.get().lastPathComponent, "good.mp3")
    XCTAssertEqual(try contents(of: "good.mp3"), "good")
  }

  func testNumberedNames() {
    XCTAssertEqual(SharedFileStager.name("chapter.mp3", attempt: 1), "chapter.mp3")
    XCTAssertEqual(SharedFileStager.name("chapter.mp3", attempt: 2), "chapter 2.mp3")
    XCTAssertEqual(SharedFileStager.name("book.tar.gz", attempt: 3), "book.tar 3.gz")
    XCTAssertEqual(SharedFileStager.name("My Book", attempt: 2), "My Book 2")
  }
}
