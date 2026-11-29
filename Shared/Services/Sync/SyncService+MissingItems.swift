//
//  SyncService+MissingItems.swift
//  BookPlayer
//
//  Copyright © 2022 BookPlayer LLC. All rights reserved.
//

import Foundation

// MARK: - Missing-items pass

extension SyncService {
  /// How often the pass runs without a tier change
  static let missingItemsPassInterval: TimeInterval = 7 * 24 * 60 * 60

  /// The missing-items pass (bookplayer-api docs/multipart-uploads.md): asks the server about
  /// every uuid in the local library, registers the items it has never seen like an import
  /// and, with S3 access, queues the files of books it holds without one. By uuid, never by
  /// path, so a path that went stale on this device can't move anything back.
  /// - Parameters:
  ///   - startsContinuedUploads: whether queued book files may start the continued task (the
  ///     first sync and a tier change; the weekly run never does)
  ///   - session: the sync session the caller began in (its own, when nil)
  /// - Returns: whether the tier could queue book files (a pending tier change is done)
  @discardableResult
  func runMissingItemsPass(startsContinuedUploads: Bool, session: Int? = nil) async throws -> Bool {
    let session = session ?? currentSyncSession()
    guard let localUuids = await libraryService.fetchAllUuids() else {
      throw BookPlayerError.runtimeError("Couldn't read the library for the missing-items pass")
    }
    let status: ItemsStatusResponse = try await provider.request(.itemsStatus(uuids: localUuids))
    // Sync went off while the server answered (and maybe came back): its teardown already ran
    guard isStillSyncSession(session) else { return false }

    // A book with an upload queued (parked included) isn't lost: leave it to that task
    let queuedUploads = Set(await syncQueueService.taskContainer.getUploadCandidates().map(\.task.uuid))

    let unknownUuids = status.unknown.filter { !queuedUploads.contains($0) }
    var unknownItems = [SyncableItem]()
    if !unknownUuids.isEmpty {
      guard let items = await libraryService.getSyncableItems(forUuids: unknownUuids) else {
        throw BookPlayerError.runtimeError("Couldn't read the items the server is missing")
      }
      unknownItems = try await matchUuids(of: items)
      guard isStillSyncSession(session) else { return false }
      await handleItemsToUpload(unknownItems, announcesUploads: false)
    }

    // A logout during the registrations: don't queue into the next account's session
    guard isStillSyncSession(session) else { return false }
    // Read once: the same answer decides whether files are queued and whether a pending tier
    // change is done
    let canQueueFiles = syncQueueService.accessPolicy[.uploadFile] == true
    var queuedFiles = 0
    if canQueueFiles, !status.unsynced.isEmpty {
      guard let books = await libraryService.getSyncableItems(forUuids: status.unsynced) else {
        throw BookPlayerError.runtimeError("Couldn't read the books the server has no file for")
      }
      queuedFiles = await syncQueueService.scheduleMissingFileUploads(books.compactMap(Self.missingFileUpload(for:)))
    }

    if startsContinuedUploads,
      queuedFiles > 0 || unknownItems.contains(where: { $0.type == .book && $0.mediaServerProviderName == nil })
    {
      await MainActor.run {
        NotificationCenter.default.post(name: .bookUploadsQueued, object: nil)
      }
    }

    // After a logout, the next account starts with no run on record
    guard isStillSyncSession(session) else { return false }
    defaults.set(Date().timeIntervalSince1970, forKey: Constants.UserDefaults.missingItemsPassLastRun)
    return canQueueFiles
  }

  /// Matches the items' uuids by path BEFORE anything registers them: the server may already
  /// hold a row at an item's path under no uuid (a legacy row: the server takes ours) or
  /// another one (the same file imported on another device: this device adopts it, in the
  /// library and every queued task). `PUT /` at such a path would answer with that row without
  /// storing our uuid. Done inline, not as a queued job, so every task registered afterwards
  /// already carries the uuid the server knows. Returns the items as they now are.
  private func matchUuids(of items: [SyncableItem]) async throws -> [SyncableItem] {
    var conflicts = [ItemConflict]()
    let limit = SyncJobScheduler.matchUuidsBatchLimit
    for start in stride(from: 0, to: items.count, by: limit) {
      let batch = items[start..<min(start + limit, items.count)]
      let response: MatchUuidsResponse = try await provider.request(
        .matchUuids(uuidsDictionary: Dictionary(batch.map { ($0.relativePath, $0.uuid) }) { first, _ in first })
      )
      conflicts += response.conflicts
    }
    guard !conflicts.isEmpty else { return items }

    try await syncQueueService.applyUuidConflicts(conflicts)
    let adopted = Dictionary(conflicts.map { ($0.key, $0.uuid) }) { first, _ in first }
    guard let current = await libraryService.getSyncableItems(forUuids: items.map { adopted[$0.uuid] ?? $0.uuid }) else {
      throw BookPlayerError.runtimeError("Couldn't read the items after matching their uuids")
    }
    return current
  }

  /// A book the server holds without its file, worth uploading from here: not streamed from a
  /// media server (its file goes up once downloaded, through the pipe job), its file on this
  /// device, and within the 10 GiB ceiling (a too-large book the user dismissed stays gone)
  static func missingFileUpload(for item: SyncableItem) -> MissingFileUpload? {
    guard item.type == .book, item.mediaServerProviderName == nil else { return nil }
    let fileURL = DataManager.getProcessedFolderURL().appendingPathComponent(item.relativePath)
    guard
      let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true,
      let size = values.fileSize,
      Int64(size) <= FileUploadOperation.maxFileSize
    else { return nil }
    return MissingFileUpload(uuid: item.uuid, relativePath: item.relativePath, fileURL: fileURL)
  }

  public func scheduleMissingItemsIfNeeded() async {
    guard runsMissingItemsPass, isActive else { return }
    // Until then, the first sync is the pass
    guard defaults.bool(forKey: Constants.UserDefaults.hasScheduledLibraryContents) else { return }
    guard isMissingItemsPassDue() else { return }

    guard beginMissingItemsPass() else { return }
    defer { endMissingItemsPass() }

    await teardownTask?.value
    let session = currentSyncSession()
    // A tier change that arrived during a weekly run runs right after it, not a week later
    while isMissingItemsPassDue() {
      // Off (a logout or lapse) the pass stops without recording a run: stop with it. Queued
      // changes haven't reached the server yet: a queued import would come back unknown and be
      // registered twice
      guard isStillSyncSession(session), hasRunFirstSync, await jobManager.queuedJobsCount() == 0 else { return }
      let isPending = defaults.bool(forKey: Constants.UserDefaults.missingItemsPassPending)
      do {
        let couldQueueFiles = try await runMissingItemsPass(startsContinuedUploads: isPending, session: session)
        guard isPending else { continue }
        guard couldQueueFiles else { return }
        defaults.set(false, forKey: Constants.UserDefaults.missingItemsPassPending)
      } catch {
        Self.logger.error("Missing-items pass failed: \(error.localizedDescription)")
        return
      }
    }
  }

  private func isMissingItemsPassDue() -> Bool {
    let lastRun = defaults.double(forKey: Constants.UserDefaults.missingItemsPassLastRun)
    return defaults.bool(forKey: Constants.UserDefaults.missingItemsPassPending)
      || Date().timeIntervalSince1970 - lastRun >= Self.missingItemsPassInterval
  }

  /// LITE → PRO: the books registered without their file can now upload, so the next pass is
  /// due at once (and starts the continued task). Leaving PRO drops a pass still pending. The
  /// first reading (an app update, a fresh install, a sign-in) is no tier change: the first
  /// sync and the weekly run cover what's missing
  func noteProAccess() {
    guard runsMissingItemsPass else { return }
    let isPro = accountService.getAccessLevel() == .pro
    if let wasPro = defaults.object(forKey: Constants.UserDefaults.lastKnownProAccess) as? Bool, wasPro != isPro {
      defaults.set(isPro, forKey: Constants.UserDefaults.missingItemsPassPending)
    }
    defaults.set(isPro, forKey: Constants.UserDefaults.lastKnownProAccess)
    Task { await self.scheduleMissingItemsIfNeeded() }
  }

  func beginMissingItemsPass() -> Bool {
    missingItemsPassLock.withLock {
      guard !isRunningMissingItemsPass else { return false }
      isRunningMissingItemsPass = true
      return true
    }
  }

  func endMissingItemsPass() {
    missingItemsPassLock.withLock { isRunningMissingItemsPass = false }
  }

  func currentSyncSession() -> Int {
    missingItemsPassLock.withLock { syncSession }
  }

  func isStillSyncSession(_ session: Int) -> Bool {
    isActive && missingItemsPassLock.withLock { syncSession == session }
  }

  /// No logout or lapse since `session` was taken. Unlike `isStillSyncSession`, it doesn't read
  /// `isActive`: a list refresh's callers decide whether sync may run, this only says whether
  /// the account it began under is still the one signed in
  func isSameSyncSession(_ session: Int) -> Bool {
    missingItemsPassLock.withLock { syncSession == session }
  }

  /// Sync went off (a logout, a lapse): the session ends and, where asked, the first-sync
  /// flag clears in the same step, so a pass from the old session can't mark itself done after
  func endSyncSession(resettingFirstSync: Bool) {
    missingItemsPassLock.withLock {
      syncSession += 1
      if resettingFirstSync {
        defaults.set(false, forKey: Constants.UserDefaults.hasScheduledLibraryContents)
      }
    }
  }

  func markFirstSyncDone(in session: Int) -> Bool {
    missingItemsPassLock.withLock {
      guard isActive, syncSession == session else { return false }
      defaults.set(true, forKey: Constants.UserDefaults.hasScheduledLibraryContents)
      return true
    }
  }
}
