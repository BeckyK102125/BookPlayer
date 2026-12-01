//
//  SyncService.swift
//  BookPlayer
//
//  Created by gianni.carlo on 18/4/22.
//  Copyright © 2022 BookPlayer LLC. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

/// Sync errors that must be handled (not shown as alerts)
public enum BPSyncError: Error {
  /// The library did not have a last book, and needs to reload the player
  /// - Parameter String: relative path of the remote last played book
  case reloadLastBook(String)
  /// The stored last book is different than the remote one, the caller should handle the override conditions
  /// - Parameter String: relative path of the remote last played book
  case differentLastBook(String)
}

/// sourcery: AutoMockable
public protocol SyncServiceProtocol {
  /// Flag to check if it can sync or not. Owned by `SyncService`; mutate it through
  /// `updateSyncEnabled(_:)` / `logout()` rather than assigning directly.
  var isActive: Bool { get }
  /// Enable or disable syncing in response to account/subscription state. Disabling
  /// also cancels any queued jobs.
  func updateSyncEnabled(_ enabled: Bool)
  /// Tear down sync state on logout/account deletion (stop syncing, clear the queue
  /// and the scheduled-contents flag).
  func logout() async
  /// Completion publisher for ongoing-download tasks
  var downloadCompletedPublisher: PassthroughSubject<(String, String, String?), Never> { get }
  /// Progress publisher for ongoing-download tasks
  var downloadProgressPublisher: PassthroughSubject<(String, String, String?, Double), Never> { get }
  /// Error publisher for ongoing-download tasks
  var downloadErrorPublisher: PassthroughSubject<(String, Error), Never> { get }

  /// Count of the currently queued sync jobs
  func queuedJobsCount() async -> Int
  /// Check if we can safely fetch the list contents
  func canSyncListContents(at relativePath: String?, ignoreLastTimestamp: Bool) async -> Bool

  /// Fetch the contents at the relativePath and override local contents with the remote repsonse
  func syncListContents(at relativePath: String?) async throws

  /// The first sync: registers what the server is missing (the missing-items pass), then
  /// reconciles the library root without deleting anything. Runs after signing in and on
  /// coming back from a lapse
  func syncLibraryContents() async throws

  func syncBookmarksList(relativePath: String) async throws -> [SimpleBookmark]?

  /// Whether the first sync has registered this device's items (after signing in, or on coming
  /// back from a lapse): until then no listing may delete local items
  var hasRunFirstSync: Bool { get }

  /// The missing-items pass outside the first sync: once the account becomes PRO (its books'
  /// files can now go up), and weekly. Runs only when due, sync is on, the first sync has
  /// run and nothing waits in the sync lane; one at a time
  func scheduleMissingItemsIfNeeded() async

  func getRemoteFileURLs(
    of relativePath: String,
    for uuid: String?,
    type: SimpleItemType
  ) async throws -> [RemoteFileURL]

  func downloadRemoteFiles(for item: SimpleLibraryItem) async throws

  func scheduleUpload(items: [SimpleLibraryItem]) async

  func scheduleDelete(_ items: [SimpleLibraryItem], mode: DeleteMode)

  func scheduleMove(items: [LibraryItemRef], to parentFolder: LibraryItemRef?)

  func scheduleRenameFolder(at relativePath: String, name: String, for uuid: String)

  func scheduleSetBookmark(
    relativePath: String,
    time: Double,
    note: String?,
    uuid: String
  )

  func scheduleDeleteBookmark(_ bookmark: SimpleBookmark)

  func scheduleUploadArtwork(relativePath: String, uuid: String)

  /// Upload a newly linked external resource
  func scheduleExternalResourceUpload(_ resource: SyncableExternalResource, relativePath: String, uuid: String)

  /// Delete an external resource on the server
  func scheduleExternalResourceDeletion(providerName: String, providerId: String, relativePath: String, uuid: String)

  /// Get all queued jobs with full parameters for debugging
  func getAllQueuedJobsWithParams() async -> [SyncTask]
  /// Get last sync error information for debugging
  func getLastSyncError() -> SyncErrorInfo?
  /// Cancel all scheduled jobs
  func cancelAllJobs()
  /// Returns once every finished download's follow-up (chapters, verification, media-server
  /// upload scheduling) is done: a background wake awaits it before letting iOS suspend
  func settleDownloads() async
  /// Cancel all scheduled jobs and wait for completion
  func resetAllJobs() async

  /// Cancel ongoing downloads for an item
  func cancelDownload(of item: SimpleLibraryItem) throws

  func getDownloadState(for item: SimpleLibraryItem) -> DownloadState

  /// Check if there's an upload task queued for the item
  func hasUploadTask(for relativePath: String) async -> Bool
  /// Set the last played book (on the background context)
  func setLibraryLastBook(with relativePath: String?) async
}

@Observable
public final class SyncService: SyncServiceProtocol, BPLogger {
  var libraryService: LibrarySyncProtocol!
  var accountService: AccountServiceProtocol!
  var syncQueueService: SyncQueueServiceProtocol!
  var jobManager: JobSchedulerProtocol!
  var client: NetworkClientProtocol!
  /// Owned here: writes go through `updateSyncEnabled(_:)` / `logout()`, mutated on the
  /// main actor. External callers read only.
  public private(set) var isActive: Bool = false
  /// In-flight logout teardown, awaited before an initial library sync re-schedules,
  /// so a re-login can't begin scheduling until the queue reset has finished.
  /// Lock-guarded rather than @MainActor: the `.logout` sink must assign SYNCHRONOUSLY
  /// (a deferred main-actor hop reopens a window where the re-login gates read nil and
  /// a late resetAllJobs wipes freshly-scheduled jobs), while reads come from arbitrary
  /// async contexts.
  private let teardownTaskLock = NSLock()
  private var _teardownTask: Task<Void, Never>?
  var teardownTask: Task<Void, Never>? {
    get {
      teardownTaskLock.lock(); defer { teardownTaskLock.unlock() }
      return _teardownTask
    }
    set {
      teardownTaskLock.lock(); defer { teardownTaskLock.unlock() }
      _teardownTask = newValue
    }
  }

  /// Dictionary holding the initiating item relative path as key and the download tasks as value
  var downloadTasksDictionary = [String: [URLSessionTask]]()
  /// Reference to the initiating item path for the download tasks (relevant for bound books)
  var ongoingTasksParentReference = [String: String]()
  /// Reference to the parent folder of the initiating item to pass on observer
  var initiatingFolderReference = [String: String]()
  /// Completion publisher for ongoing-download tasks
  public var downloadCompletedPublisher = PassthroughSubject<(String, String, String?), Never>()
  /// Cancelled publisher for ongoing-download tasks
  public var downloadCancelledPublisher = PassthroughSubject<(String, String, String?), Never>()
  /// Progress publisher for ongoing-download tasks
  public var downloadProgressPublisher = PassthroughSubject<(String, String, String?, Double), Never>()
  /// Error publisher for ongoing-download tasks
  public var downloadErrorPublisher = PassthroughSubject<(String, Error), Never>()
  /// Background URL session to handle downloading synced items
  var downloadURLSession: BPDownloadURLSession!
  /// Finished downloads still being finalized, so a background wake can wait for them
  let finalizeLock = NSLock()
  var finalizeTasks = [UUID: Task<Void, Never>]()
  /// How each AudiobookShelf download in flight finds its file again, by the file's path: a file
  /// replaced since its lookup answers 404 (its id is its inode), and gets one more lookup. A
  /// download can wait a long time to start (Wi-Fi only). In memory: a download restored after a
  /// relaunch just fails, and downloading again looks it up afresh.
  struct MediaServerDownload {
    let lookup: PlayableChapter.StreamLookup
    let headers: [String: String]
  }
  let mediaServerDownloadsLock = NSLock()
  var mediaServerDownloads = [String: MediaServerDownload]()
  /// Tasks whose 404 was retried under a new task, kept so their late delegate callbacks stay
  /// ignored. Only a retry whose lookup finds no file removes its task, to fail the download
  /// through it.
  var retriedDownloadTasks = Set<Int>()

  var provider: NetworkProvider<LibraryAPI>!

  /// Only the phone runs the missing-items pass: the watch has downloaded files of its own
  /// and must never upload them
  var runsMissingItemsPass = false
  /// One pass at a time: an account update and a list refresh can ask together
  let missingItemsPassLock = NSLock()
  var isRunningMissingItemsPass = false
  /// Where the first-sync flag and the pass's schedule live (injected by tests)
  var defaults: UserDefaults = .standard
  /// Bumped (under `missingItemsPassLock`) whenever sync goes off: a pass that began earlier
  /// can't tell a new session from its own by `isActive` alone if sync came back meanwhile
  var syncSession = 0

  public var hasRunFirstSync: Bool {
    defaults.bool(forKey: Constants.UserDefaults.hasScheduledLibraryContents)
  }

  private var disposeBag = Set<AnyCancellable>()

  public init() {}

  /// Where an external item downloads from — the same resolution PlaybackService uses to
  /// stream it, so the two paths cannot disagree about server, URL or auth headers.
  var streamResolver: ExternalStreamResolving!
  var streamLookup: ExternalStreamLooking!

  public func setup(
    isActive: Bool,
    libraryService: LibrarySyncProtocol,
    accountService: AccountServiceProtocol,
    syncQueueService: SyncQueueServiceProtocol,
    client: NetworkClientProtocol = NetworkClient(),
    streamResolver: ExternalStreamResolving = ExternalStreamResolver(),
    streamLookup: ExternalStreamLooking = AudiobookShelfStreamLookup(),
    runsMissingItemsPass: Bool = false,
    userDefaults: UserDefaults = .standard
  ) {
    self.isActive = isActive
    self.runsMissingItemsPass = runsMissingItemsPass
    self.defaults = userDefaults
    self.streamResolver = streamResolver
    self.streamLookup = streamLookup
    self.libraryService = libraryService
    self.accountService = accountService
    // Signed in but not syncing is a lapse too, usually one that happened while the app was
    // closed (the cached entitlement expired), with no transition for updateSyncEnabled to
    // see. A paying subscriber whose cached read is stale lands here as well: harmless, the
    // first sync never clears queued work and only runs once the sync lane is empty
    if runsMissingItemsPass, !isActive, accountService.getAccountId() != nil {
      defaults.set(false, forKey: Constants.UserDefaults.hasScheduledLibraryContents)
    }
    self.syncQueueService = syncQueueService
    self.jobManager = SyncJobScheduler(tasksRepository: syncQueueService.taskContainer)
    // The queue holds the server lanes until told otherwise: a lapsed account's persisted
    // tasks stay put (a fresh install's first RevenueCat fetch may still flip it on) but
    // never hit the server, which would reject them forever
    syncQueueService.setServerLanesEnabled(isActive)
    self.client = client
    self.provider = NetworkProvider(client: client)

    bindObservers()
    setupBackgroundDownloadSession()
  }

  func setupBackgroundDownloadSession() {
    self.downloadURLSession = BPDownloadURLSession { task, progress in
      self.handleDownloadProgressUpdated(
        task: task,
        individualProgress: progress
      )
    } didFinishDownloadingTask: { task, location, error in
      self.handleFinishedDownload(
        task: task,
        location: location,
        error: error
      )
    }

    self.downloadURLSession.backgroundSession.getTasksWithCompletionHandler { _, _, downloadTasks in
      for task in downloadTasks {
        guard let relativePath = task.taskDescription else { continue }

        let paths: [String] = relativePath.allRanges(of: "/")
          .map { String(relativePath.prefix(upTo: $0.lowerBound)) }
          .reversed()
        let parentFolder = paths.last

        let initiatingPath = parentFolder ?? relativePath

        var tasksArray = self.downloadTasksDictionary[initiatingPath] ?? []
        tasksArray.append(task)
        self.downloadTasksDictionary[initiatingPath] = tasksArray
        self.ongoingTasksParentReference[relativePath] = initiatingPath
        self.initiatingFolderReference[relativePath] = paths.count > 1 ? parentFolder : nil
      }
    }
  }

  func bindObservers() {
    NotificationCenter.default.publisher(for: .logout, object: nil)
      .sink(receiveValue: { [weak self] _ in
        /// Covers every logout path (iOS sign-out, account deletion, Watch), since
        /// they all post `.logout`. Tears down the queue, the flag, and `isActive`.
        /// Held in `teardownTask` — assigned SYNCHRONOUSLY (lock-guarded) so a
        /// re-login's initial sync can never observe a pre-assignment nil.
        self?.teardownTask = Task { await self?.logout() }
      })
      .store(in: &disposeBag)

    /// Sync ownership lives here, not in the views: any account/subscription change
    /// re-derives whether syncing should be active, and the queue's per-job policy. All
    /// logout paths post `.logout` (handled above), so account-present-but-sync-disabled is
    /// the case we map here.
    NotificationCenter.default.publisher(for: .accountUpdate, object: nil)
      .sink(receiveValue: { [weak self] _ in
        guard let self else { return }
        // The policy first, and right here: `.accountUpdate` is posted on main and the lanes
        // only turn on in a later main-actor step, so no worker can take a held upload under
        // the previous tier's policy (which would drop it as not allowed)
        self.syncQueueService.refreshAccessPolicy()
        guard self.accountService.hasAccount() else { return }
        self.updateSyncEnabled(self.accountService.hasSyncEnabled())
        self.noteProAccess()
      })
      .store(in: &disposeBag)

    libraryService.metadataUpdatePublisher.sink { [weak self] params in
      self?.scheduleMetadataUpdate(params: params)
    }
    .store(in: &disposeBag)

    libraryService.progressUpdatePublisher.sink { [weak self] params in
      self?.scheduleMetadataUpdate(params: params)
    }
    .store(in: &disposeBag)
  }

  /// Count of the currently queued sync jobs
  public func queuedJobsCount() async -> Int {
    return await jobManager.queuedJobsCount()
  }

  public func canSyncListContents(at relativePath: String?, ignoreLastTimestamp: Bool) async -> Bool {
    guard isActive else {
      Self.logger.trace("Sync is not enabled")
      return false
    }

    guard await jobManager.queuedJobsCount() == 0 else {
      Self.logger.trace("Can't fetch items while there are sync operations in progress")
      return false
    }

    let userDefaultsKey = "\(Constants.UserDefaults.lastSyncTimestamp)_\(relativePath ?? "library")"
    let now = Date().timeIntervalSince1970
    let lastSync = UserDefaults.standard.double(forKey: userDefaultsKey)

    /// Do not sync if one minute hasn't passed since last sync
    guard ignoreLastTimestamp || now - lastSync > 60 else {
      Self.logger.trace("Throttled sync operation")
      return false
    }

    return true
  }

  public func syncListContents(
    at relativePath: String?
  ) async throws {
    Self.logger.trace("Fetching list of contents")

    /// Same gate as `syncLibraryContents()`: don't reconcile while a logout teardown
    /// is still clearing the queue, in case a fast re-login routed here before the
    /// `hasScheduledLibraryContents` flag was reset.
    await teardownTask?.value

    // Taken before asking: a logout or a lapse while the answer is on its way ends the session,
    // and the old account's listing must then leave the library alone (BP-20261112-04)
    let session = currentSyncSession()
    // Also before asking: an item imported or moved here while the listing is on its way isn't in
    // it, and must not be removed as one the server dropped (SR11-02)
    let localItemsBeforeRequest = await libraryService.getItemIdentifiers(at: relativePath)
    let response = try await fetchContents(at: relativePath)

    let removalsDeferred = try await processContentsResponse(
      response,
      parentFolder: relativePath,
      canDelete: true,
      session: session,
      localItemsBeforeRequest: localItemsBeforeRequest
    )

    // Deferred removals leave the timestamp unset, so the next refresh isn't throttled
    guard !removalsDeferred, isSameSyncSession(session) else { return }
    UserDefaults.standard.set(
      Date().timeIntervalSince1970,
      forKey: "\(Constants.UserDefaults.lastSyncTimestamp)_\(relativePath ?? "library")"
    )
  }

  public func syncLibraryContents() async throws {
    guard isActive else {
      throw BookPlayerError.networkError("Sync is not enabled")
    }
    // Its pass queues this device's files for upload: never from the watch
    guard runsMissingItemsPass else {
      throw BookPlayerError.runtimeError("The first sync runs on the phone only")
    }

    /// Wait for any in-flight logout teardown to finish before scheduling, so a fast
    /// logout→login can't have a late `resetAllJobs()` wipe freshly-scheduled jobs.
    await teardownTask?.value

    // Work queued before sync went off is held, never cleared (a paying subscriber can read
    // lapsed at launch): it runs first, so the server has it before it's asked what it's
    // missing. The flag stays off meanwhile, and the next root refresh runs this again
    guard await queuedJobsCount() == 0 else {
      Self.logger.trace("First sync waits for the queued sync tasks")
      return
    }
    guard beginMissingItemsPass() else { return }
    defer { endMissingItemsPass() }
    let session = currentSyncSession()

    Self.logger.trace("Registering what the server is missing")

    // By uuid, never by comparing paths: a path that went stale on this device (after a
    // lapse, the stalest case) would make the server move its item back
    let couldQueueFiles = try await runMissingItemsPass(startsContinuedUploads: true, session: session)
    // Sync went off meanwhile (and maybe came back): its teardown wiped what this queued
    guard isStillSyncSession(session) else { return }
    // Only once its books' files could be queued: an account update may not have given the
    // queue its PRO policy yet, and the next root refresh then runs the pass again
    if couldQueueFiles {
      defaults.set(false, forKey: Constants.UserDefaults.missingItemsPassPending)
    }

    let response = try await fetchContents(at: nil)

    // Checked and written in one step with the session's end, which clears the flag
    guard markFirstSyncDone(in: session) else { return }

    try await processContentsResponse(response, parentFolder: nil, canDelete: false, session: session)
  }

  /// Applies a listing to the library. Each step first checks that `session` (taken before the
  /// listing was asked for) is still the current one: after a logout or a lapse it stops, so an
  /// old account's listing can't change the library or queue work for the next account.
  /// With `canDelete`, only items in `localItemsBeforeRequest` (when given) may be removed. Returns
  /// true when removals were left for a later refresh because sync work was queued meanwhile.
  @discardableResult
  func processContentsResponse(
    _ response: ContentsResponse,
    parentFolder: String?,
    canDelete: Bool,
    session: Int,
    localItemsBeforeRequest: Set<String>? = nil
  ) async throws -> Bool {
    guard isSameSyncSession(session) else { return false }
    // An empty listing is still the server's answer for this folder: with deletion allowed it
    // removes every local item there, as a listing missing them would (BP-20261112-12). A failed
    // request or an undecodable answer throws before here, so it never empties a folder.
    guard !response.content.isEmpty || canDelete else { return false }

    var completeItemsDict = Dictionary(response.content.map { ($0.relativePath, $0) }) { first, _ in first }
    var missingUuidsDict: [String: String] = [:]
    
    response.content.forEach {
      if $0.uuid.isEmpty {
        let newUuid = UUID().uuidString
        completeItemsDict.updateValue($0.copy(uuid: newUuid), forKey: $0.relativePath)
        missingUuidsDict[$0.relativePath] = newUuid
      }
    }

    var filteredItemsDict = completeItemsDict
    /// Avoid updating the last played info preemptively
    if let lastItemPlayed = response.lastItemPlayed {
      filteredItemsDict.removeValue(forKey: lastItemPlayed.relativePath)
    }

    await libraryService.updateInfo(for: filteredItemsDict, parentFolder: parentFolder)

    guard isSameSyncSession(session) else { return false }
    await libraryService.storeNewItems(from: completeItemsDict, parentFolder: parentFolder)

    var removalsDeferred = false
    if canDelete {
      guard isSameSyncSession(session) else { return false }
      // A refresh starts only with the sync lane empty. Work queued since (an import's upload, a
      // move) can name items the listing predates: the next refresh, which waits for it, removes
      if await jobManager.queuedJobsCount() > 0 {
        removalsDeferred = true
      } else {
        await libraryService.removeItems(
          notIn: Array(completeItemsDict.keys),
          parentFolder: parentFolder,
          onlyAmong: localItemsBeforeRequest
        )
      }
    }

    /// Only handle if the last item played is stored in the local library
    /// Note: we cannot just store the item, because we lack the info of the possible parent folders
    guard isSameSyncSession(session) else { return removalsDeferred }
    if let lastItemPlayed = response.lastItemPlayed,
      await libraryService.itemExists(for: lastItemPlayed.relativePath)
    {
      try await handleSyncedLastPlayed(item: lastItemPlayed)
    }

    guard isSameSyncSession(session) else { return removalsDeferred }
    await jobManager.scheduleMatchUuidsJob(uuidsDict: missingUuidsDict)
    return removalsDeferred
  }

  func handleSyncedLastPlayed(item: SyncableItem) async throws {
    guard
      let localLastItem = await libraryService.fetchLibraryLastItem(),
      let localLastPlayDateTimestamp = localLastItem.lastPlayDate?.timeIntervalSince1970
    else {
      await libraryService.updateInfo(for: item)
      await libraryService.updateLibraryLastBook(with: item.relativePath)
      throw BPSyncError.reloadLastBook(item.relativePath)
    }

    guard item.relativePath == localLastItem.relativePath else {
      await libraryService.updateInfo(for: item)
      throw BPSyncError.differentLastBook(item.relativePath)
    }

    /// Only update the time if the remote last played timestamp is greater than the local timestamp
    if let remoteLastPlayDateTimestamp = item.lastPlayDateTimestamp {
      let hasNewLastPlayDate = remoteLastPlayDateTimestamp > localLastPlayDateTimestamp
      await libraryService.updateInfo(for: item, ignoreCurrentTime: !hasNewLastPlayDate)
      if hasNewLastPlayDate {
        throw BPSyncError.reloadLastBook(item.relativePath)
      }
    }
  }

  public func setLibraryLastBook(with relativePath: String?) async {
    await libraryService.updateLibraryLastBook(with: relativePath)
  }

  public func syncBookmarksList(relativePath: String) async throws -> [SimpleBookmark]? {
    guard isActive else {
      throw BookPlayerError.networkError("Sync is not enabled")
    }

    guard await queuedJobsCount() == 0 else {
      throw BookPlayerError.networkError("Can't sync bookmarks while there are sync operations in progress")
    }

    let bookmarks = try await fetchBookmarks(for: relativePath)

    for bookmark in bookmarks {
      await libraryService.addBookmark(from: bookmark)
    }

    return libraryService.getBookmarks(of: .user, relativePath: relativePath)
  }

  func fetchContents(at relativePath: String?) async throws -> ContentsResponse {
    let path: String
    if let relativePath = relativePath {
      path = "\(relativePath)/"
    } else {
      path = ""
    }

    let response: ContentsResponse = try await self.provider.request(.contents(path: path))

    return response
  }

  func fetchBookmarks(for relativePath: String) async throws -> [SimpleBookmark] {
    let response: BookmarksResponse = try await provider.request(.bookmarks(path: relativePath, uuid: nil))

    return response.bookmarks.map({ SimpleBookmark(from: $0) })
  }

  public func scheduleUploadArtwork(relativePath: String, uuid: String) {
    // Artwork goes to S3 like a book's file: PRO only (its route answers LITE with
    // tier_required, as the Android app knows)
    guard isActive, syncQueueService.accessPolicy[.uploadFile] == true else { return }

    Task {
      await jobManager.scheduleArtworkUpload(with: relativePath, for: uuid)
    }
  }

  public func scheduleExternalResourceUpload(
    _ resource: SyncableExternalResource,
    relativePath: String,
    uuid: String
  ) {
    guard isActive else { return }

    Task {
      await jobManager.scheduleExternalResourceUpload(
        for: resource,
        itemOrigin: LibraryItemRef(relativePath: relativePath, uuid: uuid)
      )
    }
  }

  public func scheduleExternalResourceDeletion(
    providerName: String,
    providerId: String,
    relativePath: String,
    uuid: String
  ) {
    guard isActive else { return }

    Task {
      await jobManager.scheduleDeleteExternalResource(
        providerName: providerName,
        providerId: providerId,
        itemOrigin: LibraryItemRef(relativePath: relativePath, uuid: uuid)
      )
    }
  }

  public func getAllQueuedJobsWithParams() async -> [SyncTask] {
    return await jobManager.getAllQueuedJobsWithParams()
  }

  public func getLastSyncError() -> SyncErrorInfo? {
    return syncQueueService.lastSyncError
  }

  public func cancelAllJobs() {
    jobManager.cancelAllJobs()
  }

  public func resetAllJobs() async {
    await jobManager.resetAllJobs()
  }

  /// Enables or disables syncing in response to account/subscription state. Disabling
  /// also cancels any queued jobs. Idempotent — a no-op when the state is unchanged.
  /// `isActive` is mutated on the main actor since it's an `@Observable` value read by
  /// SwiftUI; the actual sync-content refresh is triggered by observers of `isActive`.
  public func updateSyncEnabled(_ enabled: Bool) {
    Task { @MainActor in
      guard self.isActive != enabled else { return }
      self.isActive = enabled
      self.syncQueueService.setServerLanesEnabled(enabled)
      if !enabled {
        // A lapse makes the return a first sync: what's imported meanwhile never reaches the
        // server, and a plain listing would delete it (it isn't on the server)
        self.endSyncSession(resettingFirstSync: self.runsMissingItemsPass)
        self.cancelAllJobs()
        // Clearing the persisted rows isn't enough (develop parity): an operation
        // already executing keeps uploading after the lapse without this. Scoped so
        // in-flight externalUpdate pushes survive — they run on every tier.
        self.syncQueueService.cancelServerQueueOperations()
      }
    }
  }

  /// Tears down sync state when the account logs out (or is deleted): stops syncing,
  /// clears the persisted task queue, and resets the "scheduled library contents" flag
  /// so the next login runs a fresh initial sync from an empty queue. Idempotent.
  public func logout() async {
    // Same main-actor hop as the flag: a fast re-login's updateSyncEnabled(true) runs on
    // main, so a gate write outside this block could land after it and hold the lanes
    await MainActor.run {
      self.isActive = false
      self.syncQueueService.setServerLanesEnabled(false)
    }
    endSyncSession(resettingFirstSync: true)
    for key in [
      Constants.UserDefaults.missingItemsPassLastRun,
      Constants.UserDefaults.missingItemsPassPending,
      Constants.UserDefaults.lastKnownProAccess,
    ] {
      defaults.removeObject(forKey: key)
    }
    await resetAllJobs()
  }
}
