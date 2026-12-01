//
//  SyncService+Downloads.swift
//  BookPlayer
//
//  Copyright © 2022 BookPlayer LLC. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

// MARK: - Downloads

extension SyncService {
  public func getRemoteFileURLs(
    of relativePath: String,
    for uuid: String?,
    type: SimpleItemType
  ) async throws -> [RemoteFileURL] {
    let response: RemoteFileURLResponseContainer

    switch type {
    case .folder, .bound:
      response = try await provider.request(.remoteContentsURL(path: relativePath, uuid: uuid))
    case .book:
      response = try await self.provider.request(.remoteFileURL(path: relativePath, uuid: uuid))
    }

    guard !response.content.isEmpty else {
      throw BookPlayerError.emptyResponse
    }

    return response.content
  }

  public func downloadRemoteFiles(for item: SimpleLibraryItem) async throws {
    var remoteURLs: [RemoteFileURL] = []
    // streamingResource, not first(where:) over an unordered set: it is provider-filtered.
    // The API's markExternalSourceUploaded marks EVERY provider row 'downloaded' for an
    // item, so a dual-linked book's Hardcover row can pass a syncStatus check — and Hardcover
    // has no files. Picking it here threw integration_error_missing_connection on a book
    // whose Jellyfin connection was fine. A streamed volume's books have no link of their own:
    // they download through the volume's.
    if item.type == .book || item.type == .bound, let external = item.externalResources?.streamingResource {
      remoteURLs = try await mediaServerOrCloudFileURLs(for: item, resource: external)
    } else {
      remoteURLs = try await getRemoteFileURLs(of: item.relativePath, for: item.uuid, type: item.type)
    }
    
    let processedFolderURL = DataManager.getProcessedFolderURL()
    let folderURLs = remoteURLs.filter({ $0.type != .book })

    /// Handle throwable items first
    if !folderURLs.isEmpty {
      for remoteURL in folderURLs {
        let fileURL = processedFolderURL.appendingPathComponent(remoteURL.relativePath)
        try DataManager.createBackingFolderIfNeeded(fileURL)
      }
    }

    let bookURLs = remoteURLs.filter({ $0.type == .book })

    var tasks = [URLSessionTask]()

    for remoteURL in bookURLs {
      let localURL = processedFolderURL.appendingPathComponent(remoteURL.relativePath)
      let downloadUrl = remoteURL.url

      guard !FileManager.default.fileExists(atPath: localURL.path) else {
        mediaServerDownloadsLock.withLock { mediaServerDownloads[remoteURL.relativePath] = nil }
        continue
      }

      if let headers = remoteURL.headers, !headers.isEmpty {
        var request = URLRequest(url: downloadUrl)
        // Forward EVERY header — the dict deliberately includes the connection's custom
        // headers (reverse-proxy gates like Cloudflare Access), not just Authorization.
        for (field, value) in headers {
          request.setValue(value, forHTTPHeaderField: field)
        }
        
        let task = await provider.client.download(
          request: request,
          taskDescription: remoteURL.relativePath,
          session: downloadURLSession.backgroundSession
        )

        tasks.append(task)
      } else {
        let task = await provider.client.download(
          url: downloadUrl,
          taskDescription: remoteURL.relativePath,
          session: downloadURLSession.backgroundSession
        )

        tasks.append(task)
      }
    }

    downloadTasksDictionary[item.relativePath] = tasks
    ongoingTasksParentReference = tasks.reduce(
      into: ongoingTasksParentReference,
      {
        $0[$1.taskDescription!] = item.relativePath
      }
    )
    ongoingTasksParentReference.keys
      .forEach({ initiatingFolderReference[$0] = item.parentFolder })
  }

  /// Media server first, as playback does: it keeps the S3 egress down. The cloud copy when the
  /// server can't serve the files on this device: no saved connection to it (always the case on
  /// the watch), or it failed (unreachable, session expired, file gone, refused). As on Android.
  /// Without a cloud copy the server's own answer stands, so the user still hears what to fix.
  /// Never empty: no URL at all used to complete silently with nothing downloading.
  private func mediaServerOrCloudFileURLs(
    for item: SimpleLibraryItem,
    resource: SimpleExternalResource
  ) async throws -> [RemoteFileURL] {
    let serverError: Error
    do {
      let serverURLs = try await mediaServerFileURLs(for: item, resource: resource)
      if !serverURLs.isEmpty { return serverURLs }
      serverError = BookPlayerError.runtimeError("integration_error_missing_connection".localized)
    } catch {
      serverError = error
    }

    guard
      isActive,
      let cloudURLs = try? await getRemoteFileURLs(of: item.relativePath, for: item.uuid, type: item.type),
      cloudURLs.contains(where: { $0.type == .book })
    else { throw serverError }

    return cloudURLs
  }

  /// The files a streamed book or volume downloads from its media server, remembering how to
  /// find each AudiobookShelf file again (`mediaServerDownloads`). Empty when no saved server
  /// matches the link (the caller says so).
  private func mediaServerFileURLs(
    for item: SimpleLibraryItem,
    resource: SimpleExternalResource
  ) async throws -> [RemoteFileURL] {
    // A volume made on another device has no books here until its level is pulled
    if item.type == .bound, isActive, (libraryService.getAllNestedItems(inside: item.relativePath) ?? []).isEmpty {
      try await syncListContents(at: item.relativePath)
    }

    let planner = MediaServerDownloadPlanner(
      streamResolver: streamResolver,
      streamLookup: streamLookup,
      volumeBooks: { [libraryService] path in libraryService?.getAllNestedItems(inside: path) ?? [] }
    )
    let downloads = try await planner.downloads(for: item, resource: resource)
    mediaServerDownloadsLock.withLock {
      for download in downloads {
        if let lookup = download.lookup {
          mediaServerDownloads[download.remoteURL.relativePath] = MediaServerDownload(
            lookup: lookup,
            headers: download.remoteURL.headers ?? [:]
          )
        }
      }
    }

    return downloads.map(\.remoteURL)
  }
}

extension SyncService {
  func handleFinishedDownload(
    task: URLSessionTask,
    location: URL?,
    error: Error?
  ) {
    guard let relativePath = task.taskDescription else { return }

    // A media-server file replaced since its lookup: asked for once more under a new task
    enum Retry {
      /// The task's second callback, its 404 already being retried
      case ignore
      case start(MediaServerDownload)
      case none
    }
    let retry: Retry = mediaServerDownloadsLock.withLock {
      if retriedDownloadTasks.contains(task.taskIdentifier) {
        return .ignore
      }
      // `parseErrorFromTask` turns the HTTP status into the code
      guard
        (error as? URLError)?.code.rawValue == 404,
        let download = mediaServerDownloads.removeValue(forKey: relativePath)
      else {
        if error != nil || location != nil {
          mediaServerDownloads[relativePath] = nil
        }
        return .none
      }
      retriedDownloadTasks.insert(task.taskIdentifier)
      return .start(download)
    }
    switch retry {
    case .ignore:
      return
    case .start(let download):
      // Held like a finalize, so a background wake waits for it (`settleDownloads`)
      let id = UUID()
      finalizeLock.withLock {
        finalizeTasks[id] = Task {
          await self.retryMediaServerDownload(download, relativePath: relativePath, failedTask: task)
          _ = self.finalizeLock.withLock { self.finalizeTasks.removeValue(forKey: id) }
        }
      }
      return
    case .none:
      break
    }

    var finalError = error
    var movedFileURL: URL?

    if error == nil,
      let location
    {
      let fileURL = DataManager.getProcessedFolderURL().appendingPathComponent(relativePath)

      do {
        /// If there's already something there, replace with new finished download
        if FileManager.default.fileExists(atPath: fileURL.path) {
          try FileManager.default.removeItem(at: fileURL)
        }
        try DataManager.createContainingFolderIfNeeded(for: fileURL)
        try FileManager.default.moveItem(at: location, to: fileURL)
        movedFileURL = fileURL
      } catch {
        finalError = error
        Self.logger.warning("Error moving downloaded file to the destination: \(error.localizedDescription)")
      }
    }

    /// Capture and clear the per-task bookkeeping synchronously (we're on the
    /// delegate queue). The completion event is emitted later, only after the
    /// file is verified — see `finalizeDownloadedFile`.
    let startingItemPath = ongoingTasksParentReference[relativePath]
    let parentFolderPath = initiatingFolderReference[relativePath]
    // A media-server file being looked up again after its 404 is still to come, though its
    // first task completed
    let retrying = mediaServerDownloadsLock.withLock { retriedDownloadTasks }
    if let startingItemPath,
      downloadTasksDictionary[startingItemPath]?
        .filter({ $0 != task })
        .allSatisfy({ $0.state == .completed && !retrying.contains($0.taskIdentifier) }) == true
    {
      downloadTasksDictionary[startingItemPath] = nil
    }
    ongoingTasksParentReference[relativePath] = nil
    initiatingFolderReference[relativePath] = nil

    /// The download itself failed (network/move error): surface it and stop. We
    /// never emit a completion event for a failed download.
    if let finalError {
      DispatchQueue.main.async {
        self.downloadErrorPublisher.send((relativePath, finalError))
      }
      return
    }

    /// Second delegate callback (`didCompleteWithError` with no location) for a
    /// download that already finished: nothing to move, nothing to announce.
    guard let movedFileURL else { return }

    let id = UUID()
    // Stored under the lock it removes itself with, so an instant finish can't beat the insert
    finalizeLock.withLock {
      finalizeTasks[id] = Task {
        await self.finalizeDownloadedFile(
          relativePath: relativePath,
          fileURL: movedFileURL,
          startingItemPath: startingItemPath,
          parentFolderPath: parentFolderPath
        )
        _ = self.finalizeLock.withLock { self.finalizeTasks.removeValue(forKey: id) }
      }
    }
  }

  /// Looks a media-server file up again after its download's 404 and downloads it once more,
  /// in the failed task's place. Fails the download as usual when the lookup finds no file.
  private func retryMediaServerDownload(
    _ download: MediaServerDownload,
    relativePath: String,
    failedTask: URLSessionTask
  ) async {
    let answer = await streamLookup.files(
      ofItem: download.lookup.itemId,
      on: download.lookup.serverURL,
      headers: download.headers,
      timeout: ExternalStreamLookupTimeout.download
    )
    guard case .answered(let files) = answer, let file = download.lookup.file(in: files) else {
      await failRetriedDownload(
        relativePath: relativePath,
        failedTask: failedTask,
        error: MediaServerDownloadError(lookup: answer) ?? .noFile
      )
      return
    }

    // Cancelled while it was looked up (`cancelDownload`): don't start it again
    guard await onDownloadDelegateQueue({ self.isStillDownloading(failedTask, relativePath: relativePath) }) else { return }

    var request = URLRequest(url: file.url(on: download.lookup.serverURL))
    for (field, value) in download.headers {
      request.setValue(value, forHTTPHeaderField: field)
    }
    let task = await provider.client.download(
      request: request,
      taskDescription: relativePath,
      session: downloadURLSession.backgroundSession
    )
    // No third try: this one's outcome is final. On the delegate queue, where the bookkeeping
    // lives; a download that already finished (or was cancelled) has cleared its entry
    await onDownloadDelegateQueue {
      guard
        self.isStillDownloading(failedTask, relativePath: relativePath),
        let startingItemPath = self.ongoingTasksParentReference[relativePath]
      else {
        task.cancel()
        return
      }
      self.downloadTasksDictionary[startingItemPath] = (self.downloadTasksDictionary[startingItemPath] ?? [])
        .filter { $0 != failedTask } + [task]
    }
  }

  /// Whether the download `failedTask` belonged to is still going: not cancelled, and not
  /// replaced by a new download of the same item (whose entries share its path). On the delegate
  /// queue.
  private func isStillDownloading(_ failedTask: URLSessionTask, relativePath: String) -> Bool {
    guard let startingItemPath = ongoingTasksParentReference[relativePath] else { return false }

    return downloadTasksDictionary[startingItemPath]?.contains(failedTask) == true
  }

  /// The retried download's failure, reported the way any failed download is, unless it was
  /// cancelled meanwhile. On the delegate queue, behind the failed task's own callbacks: it
  /// stops being ignored only once they're done.
  private func failRetriedDownload(relativePath: String, failedTask: URLSessionTask, error: Error) async {
    await onDownloadDelegateQueue {
      self.mediaServerDownloadsLock.withLock { _ = self.retriedDownloadTasks.remove(failedTask.taskIdentifier) }
      guard self.isStillDownloading(failedTask, relativePath: relativePath) else { return }

      self.handleFinishedDownload(task: failedTask, location: nil, error: error)
    }
  }

  /// Runs `work` on the download session's serial delegate queue, where `handleFinishedDownload`
  /// and the download bookkeeping it reads run.
  private func onDownloadDelegateQueue<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { continuation in
      downloadURLSession.backgroundSession.delegateQueue.addOperation {
        continuation.resume(returning: work())
      }
    }
  }

  public func settleDownloads() async {
    let tasks = finalizeLock.withLock { Array(finalizeTasks.values) }
    for task in tasks {
      await task.value
    }
  }

  /// Loads chapters, validates the downloaded file, and only then announces
  /// completion. Splitting this out (and gating the completion event on the
  /// validation result) ensures a truncated file is never broadcast as
  /// `.downloaded` before being discarded.
  private func finalizeDownloadedFile(
    relativePath: String,
    fileURL: URL,
    startingItemPath: String?,
    parentFolderPath: String?
  ) async {
    await libraryService.loadChaptersIfNeeded(relativePath: relativePath)

    /// Read on a background context (off the main/view context) — this runs on
    /// the download delegate's queue / a detached task.
    let expectedDuration = await libraryService.getItemDuration(at: relativePath)

    if let verificationError = await verifyDownloadedFile(
      relativePath: relativePath,
      fileURL: fileURL,
      expectedDuration: expectedDuration
    ) {
      DispatchQueue.main.async {
        self.downloadErrorPublisher.send((relativePath, verificationError))
      }
      return
    }

    /// Only announce completion once the file is verified, and only for a tracked
    /// (user-initiated) download — restored/untracked tasks just get validated.
    guard let startingItemPath else { return }
    DispatchQueue.main.async {
      self.downloadCompletedPublisher.send((relativePath, startingItemPath, parentFolderPath))
    }

    guard let snapshot = libraryService.getItemResourcesSnapshot(for: relativePath) else { return }

    // Not gated on `isActive`, unlike the other `schedule*` paths: the missing-items pass skips a
    // book with its own media-server link, so for one this job is the only way its file reaches
    // the cloud. A download made while sync is off (a lapsed subscriber can still stream) waits in
    // the paused sync lane and uploads once sync is back on.
    // A streamed volume's book has no link of its own, so its file goes up through the weekly
    // missing-items pass instead (decided): the volume's link stays `stream`, so queuing it here
    // would repeat on every later download from the server.
    guard let externalResource = Self.streamedMediaServerLink(in: snapshot.resources) else { return }

    let externalSyncItem = SyncableExternalResource(
      providerName: externalResource.providerName,
      providerId: externalResource.providerId,
      syncStatus: externalResource.syncStatus,
      lastSyncedAt: nil,
      processedFile: true,
      hostId: externalResource.hostId
    )
    await libraryService.updateExternalResource(for: externalSyncItem, itemUuid: snapshot.uuid)
    // Phone only: the watch keeps no media-server connections, so whatever it downloads came
    // from the cloud, which has the file (a link still reading `stream` there is stale, e.g.
    // after Android's offload). Drop this if the watch ever downloads from a media server.
    if runsMissingItemsPass {
      await jobManager.scheduleResourceToDownload(with: relativePath, for: snapshot.uuid)
    }
  }

  /// The streamed media-server link a finished download marks processed and uploads the file
  /// for. Not just any `stream` row: Android's offload flips every downloaded link back to
  /// `stream`, Hardcover's included, and the links are an unordered set.
  static func streamedMediaServerLink(in resources: [SyncableExternalResource]) -> SyncableExternalResource? {
    resources
      .filter { ExternalResource.ProviderName(rawValue: $0.providerName)?.isMediaServer == true }
      .sorted { ($0.providerName, $0.providerId) < ($1.providerName, $1.providerId) }
      .first { $0.syncStatus == ExternalResource.SyncStatus.stream.rawValue }
  }

  /// Backstop against truncated/botched downloads that finish without surfacing a
  /// network error (e.g. the connection closed early, or watchOS suspended the
  /// background transfer). `URLSession` won't flag these, so a short file would be
  /// promoted as a fully-downloaded book and silently cut playback off partway
  /// through. Returns a non-nil error (and deletes the file) when the download is
  /// rejected; `nil` when the file is acceptable or can't be validated.
  private func verifyDownloadedFile(
    relativePath: String,
    fileURL: URL,
    expectedDuration: Double?
  ) async -> Error? {
    /// No trustworthy reference duration (item not yet stored, or a duration of 0)
    /// means we can't validate — leave the download in place.
    guard let expectedDuration, expectedDuration > 0 else { return nil }

    let actualDuration: Double
    do {
      let asset = AVURLAsset(url: fileURL)
      actualDuration = CMTimeGetSeconds(try await asset.load(.duration))
    } catch {
      /// We have a trustworthy synced duration, so this is a format we can play —
      /// a complete file would be readable. A load failure on a fresh download is
      /// a strong truncation/corruption signal (e.g. a cut-off AAC/m4b missing its
      /// `moov` atom), which is exactly the case a byte/duration check would
      /// otherwise miss. Reject it.
      try? FileManager.default.removeItem(at: fileURL)
      Self.logger.warning(
        "Discarding download for \(relativePath); duration unreadable (likely truncated): \(error.localizedDescription)"
      )
      return DownloadError.durationUnreadable
    }

    guard actualDuration.isFinite else { return nil }

    /// Allow a small tolerance for container/encoder rounding differences.
    let tolerance = max(2, expectedDuration * 0.02)
    guard expectedDuration - actualDuration > tolerance else { return nil }

    try? FileManager.default.removeItem(at: fileURL)
    Self.logger.warning(
      "Discarding truncated download for \(relativePath): expected \(expectedDuration)s, got \(actualDuration)s"
    )
    return DownloadError.durationMismatch(expected: expectedDuration, actual: actualDuration)
  }

  public func cancelDownload(of item: SimpleLibraryItem) throws {
    guard let tasks = downloadTasksDictionary[item.relativePath] else { return }

    var hasCompletedTasks = false

    var events = [(String, String, String?)]()
    for task in tasks {
      guard task.state != .completed else {
        hasCompletedTasks = true
        // A media-server file whose 404 is being retried: clearing its entry stops the retry
        if mediaServerDownloadsLock.withLock({ retriedDownloadTasks.contains(task.taskIdentifier) }),
          let relativePath = task.taskDescription
        {
          let startingItemPath = ongoingTasksParentReference[relativePath]
          ongoingTasksParentReference[relativePath] = nil
          let parentFolderPath = initiatingFolderReference[relativePath]
          initiatingFolderReference[relativePath] = nil

          if let startingItemPath {
            events.append((relativePath, startingItemPath, parentFolderPath))
          }
        }
        continue
      }

      if let relativePath = task.taskDescription {
        let startingItemPath = ongoingTasksParentReference[relativePath]
        ongoingTasksParentReference[relativePath] = nil
        let parentFolderPath = initiatingFolderReference[relativePath]
        initiatingFolderReference[relativePath] = nil

        if let startingItemPath {
          events.append((relativePath, startingItemPath, parentFolderPath))
        }
      }

      task.cancel()
    }

    /// Clean up bound downloads if at least one was finished
    if item.type == .bound,
      hasCompletedTasks
    {
      let fileURL = item.fileURL
      try FileManager.default.removeItem(at: fileURL)
      try FileManager.default.createDirectory(
        at: fileURL,
        withIntermediateDirectories: true,
        attributes: nil
      )
    }

    downloadTasksDictionary[item.relativePath] = nil

    DispatchQueue.main.async {
      for event in events {
        self.downloadCancelledPublisher.send(event)
      }
    }
  }

  /// Handler called when the download has finished for a task
  func handleDownloadProgressUpdated(task: URLSessionTask, individualProgress: Double) {
    guard
      let relativePath = task.taskDescription,
      let initiatingItemRelativePath = ongoingTasksParentReference[relativePath]
    else { return }

    let progress: Double
    /// For individual items, the `fractionCompleted` of the current task can be 0
    let calculatedProgress = calculateDownloadProgress(with: initiatingItemRelativePath)
    if calculatedProgress != 0 && calculatedProgress.isFinite {
      progress = calculatedProgress
    } else {
      progress = individualProgress
    }

    let parentFolderPath = initiatingFolderReference[relativePath]

    DispatchQueue.main.async {
      self.downloadProgressPublisher.send(
        (relativePath, initiatingItemRelativePath, parentFolderPath, progress)
      )
    }
  }

  /// Calculate the overall download progress for an item (useful for bound books)
  func calculateDownloadProgress(with relativePath: String) -> Double {
    guard let tasks = downloadTasksDictionary[relativePath] else { return 1.0 }

    let completedTasksCount = tasks.filter({ $0.state == .completed }).count
    let runningTasksProgress = tasks.filter({ $0.state == .running })
      .reduce(0.0, { $0 + $1.progress.fractionCompleted })

    return (runningTasksProgress + Double(completedTasksCount)) / Double(tasks.count)
  }

  /// Get download state of an item
  public func getDownloadState(for item: SimpleLibraryItem) -> DownloadState {
    /// The link `downloadRemoteFiles` downloads from; a Hardcover link has no file to download
    let streamsFromMediaServer = item.externalResources?.streamingResource != nil
    /// Only process if subscription is active or it streams from a media server
    guard isActive || streamsFromMediaServer else { return .downloaded }
    
    if downloadTasksDictionary[item.relativePath]?.isEmpty == false {
      return .downloading(progress: calculateDownloadProgress(with: item.relativePath))
    }

    let fileURL = item.fileURL

    switch item.type {
    case .book:
      return FileManager.default.fileExists(atPath: fileURL.path) ? .downloaded : .notDownloaded
    case .folder, .bound:
      guard
        let enumerator = FileManager.default.enumerator(
          at: fileURL,
          includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )
      else { return .notDownloaded }

      return libraryService.getMaxItemsCount(at: item.relativePath) == enumerator.allObjects.count
        ? .downloaded : .notDownloaded
    }
  }
}
