//
//  SyncQueueAdmissionTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import Foundation
import SwiftData
import XCTest

@testable import BookPlayerKit

/// BP-20261112-05: a logout between a worker's task lookup and adding its operation must not
/// let the old account's task reach the server. Each test holds the worker at one admission
/// stage, logs out (and clears the rows, as SyncService's reset does), then lets it go on.
final class SyncQueueAdmissionTests: XCTestCase {
  private var tasksDataManager: TasksDataManager!
  private var repository: SyncQueueRepository!

  override func setUpWithError() throws {
    let schema = Schema([
      UploadTaskModel.self,
      UpdateTaskModel.self,
      MoveTaskModel.self,
      DeleteTaskModel.self,
      DeleteBookmarkTaskModel.self,
      SetBookmarkTaskModel.self,
      RenameFolderTaskModel.self,
      ArtworkUploadTaskModel.self,
      MatchUuidsTaskModel.self,
      UploadExternalResourceTaskModel.self,
      ExternalResourceToDownloadTaskModel.self,
      DeleteExternalResourceTaskModel.self,
      SyncQueueContainer.self,
      QueuedTaskReferenceModel.self,
      ExternalUpdateTaskModel.self,
      UploadFileTaskModel.self,
    ])
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try ModelContainer(for: schema, configurations: config)
    tasksDataManager = TasksDataManager(container: container)
    repository = SyncQueueRepository(tasksDataManager: tasksDataManager)
  }

  override func tearDown() {
    repository = nil
    tasksDataManager = nil
    super.tearDown()
  }

  private func makeEngine(client: CountingNetworkClient) -> SyncQueueService {
    let service = SyncQueueService(maxConcurrentTasks: 1)
    service.taskContainer = repository
    service.tasksDataManager = tasksDataManager
    service.accessPolicy = [.uploadFile: true, .externalUpdate: true]
    service.networkClient = client
    return service
  }

  private func storeDelete(id: String) async throws {
    try await repository.storeTask(parameters: [
      "id": id,
      "uuid": UUID().uuidString,
      "jobType": SyncJobType.delete.rawValue,
      "queueKey": TaskQueueKey.sync,
      "relativePath": "\(id).mp3",
    ])
  }

  private func waitForEmptyQueue(timeout: TimeInterval = 3) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await repository.getAllTasks().isEmpty { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTFail("timed out waiting for the queue to drain")
  }

  /// Logout and a fast sign-in to another account while the worker is held: sync stays on,
  /// so only the session check can stop the old task.
  private func assertLogoutAtStage(_ stage: SyncQueueService.AdmissionStage) async throws {
    let client = CountingNetworkClient()
    let service = makeEngine(client: client)
    let barrier = AdmissionBarrier(holding: stage)
    service.admissionCheckpoint = { await barrier.pass($0) }
    try await storeDelete(id: "old-account")

    service.setServerLanesEnabled(true)
    try await barrier.waitUntilHeld()

    service.invalidateAdmissions()
    try await repository.clearAll()
    barrier.release()

    try await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(client.requestCount, 0, "the old account's task must not reach the server")

    // The lane isn't stuck: the next account's task runs
    try await storeDelete(id: "new-account")
    service.wakeUpWorkers()
    try await waitForEmptyQueue()
    XCTAssertEqual(client.requestCount, 1)
  }

  func testLogoutDuringTaskLookup_oldTaskNeverRuns() async throws {
    try await assertLogoutAtStage(.afterLookup)
  }

  func testLogoutBeforeOperationIsAdded_oldTaskNeverRuns() async throws {
    try await assertLogoutAtStage(.beforeAdding)
  }

  /// A lapse in the same gap: the task is held (not run, not dropped) and runs once sync is back.
  func testLapseBeforeOperationIsAdded_holdsTheTask() async throws {
    let client = CountingNetworkClient()
    let service = makeEngine(client: client)
    let barrier = AdmissionBarrier(holding: .beforeAdding)
    service.admissionCheckpoint = { await barrier.pass($0) }
    try await storeDelete(id: "held")

    service.setServerLanesEnabled(true)
    try await barrier.waitUntilHeld()
    service.setServerLanesEnabled(false)
    barrier.release()

    try await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(client.requestCount, 0)
    let held = await repository.getAllTasks()
    XCTAssertEqual(held.map(\.id), ["held"])

    service.setServerLanesEnabled(true)
    try await waitForEmptyQueue()
    XCTAssertEqual(client.requestCount, 1)
  }
}

/// Holds the first worker that reaches `stage` until `release()`; later passes go straight on.
private final class AdmissionBarrier: @unchecked Sendable {
  // @unchecked: every stored property is read and written only under `lock`
  private let lock = NSLock()
  private let stage: SyncQueueService.AdmissionStage
  private var held = false
  private var released = false
  private var gate: CheckedContinuation<Void, Never>?

  init(holding stage: SyncQueueService.AdmissionStage) {
    self.stage = stage
  }

  func pass(_ reached: SyncQueueService.AdmissionStage) async {
    let shouldHold = lock.withLock {
      guard reached == stage, !held, !released else { return false }
      held = true
      return true
    }
    guard shouldHold else { return }
    await withCheckedContinuation { continuation in
      let resumeNow = lock.withLock {
        if released { return true }
        gate = continuation
        return false
      }
      if resumeNow { continuation.resume() }
    }
  }

  func waitUntilHeld(timeout: TimeInterval = 3) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if lock.withLock({ held }) { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("no worker reached the admission stage")
  }

  func release() {
    let continuation = lock.withLock {
      released = true
      defer { gate = nil }
      return gate
    }
    continuation?.resume()
  }
}

/// Counts server requests; every request succeeds with an empty answer.
private final class CountingNetworkClient: NetworkClientMock, @unchecked Sendable {
  // @unchecked: the only mutable state is `_requestCount`, guarded by `lock`
  private let lock = NSLock()
  private var _requestCount = 0

  var requestCount: Int { lock.withLock { _requestCount } }

  init() { super.init(mockedResponse: Empty()) }

  override func request<T: Decodable>(
    path: String,
    method: HTTPMethod,
    parameters: [String: Any]?
  ) async throws -> T {
    lock.withLock { _requestCount += 1 }
    // swiftlint:disable:next force_cast
    return Empty() as! T
  }
}
