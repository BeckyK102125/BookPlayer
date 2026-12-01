//
//  DatabaseBackupTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import CoreData
import XCTest

@testable import BookPlayerKit

/// The daily backup is one consistent snapshot of the live database, the changes still in its WAL
/// included, and a backup that fails costs none of the earlier ones (BP-20261112-11)
final class DatabaseBackupTests: XCTestCase {
  private var folder: URL!
  private var backupFolder: URL!
  private var databaseURL: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("DatabaseBackupTests-\(UUID().uuidString)")
    backupFolder = folder.appendingPathComponent("Backups")
    try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
    databaseURL = folder.appendingPathComponent("BookPlayer.sqlite")
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  @MainActor
  func testABackupHoldsTheChangesStillInTheWAL() async throws {
    let stack = CoreDataStack(testPath: databaseURL.path)
    try insertAccount("sentinel", into: stack.managedContext)

    // The store stays open, so nothing has checkpointed the record out of its -wal
    let wal = folder.appendingPathComponent("BookPlayer.sqlite-wal")
    XCTAssertGreaterThan(try Data(contentsOf: wal).count, 0)

    await makeService().performBackup()

    let backups = backupFiles()
    XCTAssertEqual(backups.count, 1, "\(backups)")
    XCTAssertEqual(try accountIDs(at: XCTUnwrap(backups.first)), ["sentinel"])

    withExtendedLifetime(stack) {}
  }

  /// Saves made while the backup runs land in it whole or not at all, and every record saved
  /// before it started is there
  @MainActor
  func testABackupTakenWhileTheLibraryIsBeingWrittenIsConsistent() async throws {
    let stack = CoreDataStack(testPath: databaseURL.path)
    try insertAccount("sentinel", into: stack.managedContext)

    let context = stack.backgroundContext
    let writer = Task.detached {
      for index in 0..<300 {
        try context.performAndWait {
          try Self.insertAccount("w\(index)", into: context)
        }
      }
    }

    await makeService().performBackup()
    try await writer.value

    let ids = try accountIDs(at: XCTUnwrap(backupFiles().first))
    XCTAssertTrue(ids.contains("sentinel"))
    let written = Set(ids.filter { $0.hasPrefix("w") })
    // The writer saves one record at a time, so a consistent snapshot holds w0 up to some wN
    XCTAssertEqual(written, Set((0..<written.count).map { "w\($0)" }))

    withExtendedLifetime(stack) {}
  }

  func testAFailedBackupKeepsTheEarlierBackupsAndLeavesNothingBehind() async throws {
    try Data("not a database".utf8).write(to: databaseURL)
    let earlier = try ["BookPlayer-1.sqlite", "BookPlayer-2.sqlite", "BookPlayer-3.sqlite"].map { name in
      let url = backupFolder.appendingPathComponent(name)
      try Data(name.utf8).write(to: url)
      return url
    }

    await makeService().performBackup()

    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: backupFolder.path).sorted(),
      earlier.map(\.lastPathComponent)
    )
  }

  // MARK: - Helpers

  private func makeService() -> DatabaseBackupService {
    DatabaseBackupService(databaseURL: databaseURL, backupFolderURL: backupFolder)
  }

  private func backupFiles() -> [URL] {
    makeService().getAvailableBackups()
  }

  private func insertAccount(_ id: String, into context: NSManagedObjectContext) throws {
    try Self.insertAccount(id, into: context)
  }

  private static func insertAccount(_ id: String, into context: NSManagedObjectContext) throws {
    let account = NSEntityDescription.insertNewObject(forEntityName: "Account", into: context)
    account.setValue(id, forKey: "id")
    account.setValue("", forKey: "email")
    account.setValue(false, forKey: "donationMade")
    account.setValue(false, forKey: "hasSubscription")
    try context.save()
  }

  private func accountIDs(at url: URL) throws -> [String] {
    let stack = CoreDataStack(testPath: url.path)
    return try stack.managedContext
      .fetch(NSFetchRequest<NSManagedObject>(entityName: "Account"))
      .compactMap { $0.value(forKey: "id") as? String }
  }
}
