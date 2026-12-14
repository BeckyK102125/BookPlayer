//
//  DownloadService.swift
//  BookPlayer
//
//  Created by Lysann Tranvouez on 2024-10-29.
//  Copyright © 2024 BookPlayer LLC. All rights reserved.
//

import BookPlayerKit
import Combine
import Sentry
import Synchronization

final class SingleFileDownloadService: ObservableObject {
  public enum ErrorKind: Error {
    case general
    case network
  }
  public enum Events {
    case starting(url: URL)
    case progress(task: URLSessionTask, progress: Double)  // (0..1)
    case bytesWritten(task: URLSessionTask, bytesWritten: Int64)
    case finished(task: URLSessionTask)
    case error(ErrorKind, task: URLSessionTask, underlyingError: Error?)
  }

  public var eventsPublisher = PassthroughSubject<Events, Never>()

  private let networkClient: NetworkClientProtocol
  /// Internal so tests can deliver a finished download
  let progressDelegate = BPTaskDownloadDelegate()
  private var disposeBag = Set<AnyCancellable>()

  public var isDownloading: Bool { !downloadQueue.isEmpty || currentDownload != nil }
  public private(set) var downloadQueue: [(request: URLRequest, folderName: String?)] = []

  /// The task description of the download being started or running, on the main actor only. It's set
  /// before creating the task is awaited, so a second start while the first is still being
  /// created waits in the queue instead of starting alongside it (BP-20261112-14).
  private var currentDownload: String?
  /// Each download's folder by task description, written before its task is created and read
  /// on the session's delegate queue when it finishes: the file has to be moved before that
  /// callback returns, and it goes where ITS request asked, never where the current one did.
  private let folderNames = Mutex<[String: String]>([:])
  private lazy var downloadSession: URLSession = {
    URLSession(
      configuration: URLSessionConfiguration.background(withIdentifier: "SingleFileDownloadService"),
      delegate: progressDelegate,
      delegateQueue: nil
    )
  }()

  public init(networkClient: NetworkClientProtocol) {
    self.networkClient = networkClient

    bindObservers()
  }

  private func sendEvent(_ event: Events) {
    eventsPublisher.send(event)
  }

  public func handleDownload(_ url: URL) {
    handleDownload(URLRequest(url: url))
  }

  public func handleDownload(_ urls: [URL]) {
    handleDownload(urls.map { URLRequest(url: $0) })
  }

  public func handleDownload(_ url: URL, folderName: String) {
    handleDownload(URLRequest(url: url), folderName: folderName)
  }

  public func handleDownload(_ urls: [URL], folderName: String) {
    handleDownload(urls.map { URLRequest(url: $0) }, folderName: folderName)
  }

  public func handleDownload(_ request: URLRequest) {
    downloadQueue.append((request: request, folderName: nil))
    processNextDownload()
  }

  public func handleDownload(_ requests: [URLRequest]) {
    downloadQueue.append(contentsOf: requests.map { (request: $0, folderName: nil) })
    processNextDownload()
  }

  public func handleDownload(_ request: URLRequest, folderName: String) {
    downloadQueue.append((request: request, folderName: folderName))
    processNextDownload()
  }

  public func handleDownload(_ requests: [URLRequest], folderName: String) {
    downloadQueue.append(contentsOf: requests.map { (request: $0, folderName: folderName) })
    processNextDownload()
  }

  private func processNextDownload() {
    Task { @MainActor in
      guard currentDownload == nil, !downloadQueue.isEmpty else { return }

      let downloadItem = downloadQueue.removeFirst()
      /// Every `handleDownload` overload wraps a known URL, so `request.url` is non-nil.
      /// A nil here would break dedupe (task description collides) — crash early instead.
      let url = downloadItem.request.url!
      let taskDescription = Self.taskDescription(for: url)
      currentDownload = taskDescription
      folderNames.withLock { $0[taskDescription] = downloadItem.folderName }
      sendEvent(.starting(url: url))

      _ = await networkClient.download(
        request: downloadItem.request,
        taskDescription: taskDescription,
        session: downloadSession
      )
    }
  }

  static func taskDescription(for url: URL) -> String {
    "SingleFileDownload-\(url.absoluteString)"
  }

  private func bindObservers() {
    progressDelegate.downloadProgressUpdated = { [weak self] task, progress in
      self?.sendEvent(.progress(task: task, progress: progress))
    }

    progressDelegate.downloadBytesWrittenUpdated = { [weak self] task, bytesWritten in
      self?.sendEvent(.bytesWritten(task: task, bytesWritten: bytesWritten))
    }

    progressDelegate.didFinishDownloadingTask = { [weak self] task, fileURL, error in
      guard let self, fileURL != nil || error != nil else { return }

      self.sendEvent(.finished(task: task))
      if let error {
        if let description = task.taskDescription {
          _ = self.folderNames.withLock { $0.removeValue(forKey: description) }
        }
        self.sendEvent(.error(.network, task: task, underlyingError: error))
      } else if let fileURL {
        self.handleSingleDownloadTaskFinished(task, fileURL: fileURL)
      }

      // Only the current download's end starts the next one (a task left from an earlier
      // launch can finish too). Matched by description: it can end before its task returns.
      let finishedDescription = task.taskDescription
      Task { @MainActor in
        guard let finishedDescription, self.currentDownload == finishedDescription else { return }
        self.currentDownload = nil
        self.processNextDownload()
      }
    }
  }

  /// A name a media server sent (a library or folder title, a suggested file name), made into
  /// one name inside Documents, or nil when nothing usable is left. A "/" would nest folders and
  /// "..", or a name made only of dots, would reach outside Documents; a leading dot would hide
  /// the item from the import (AQL20-03).
  static func safePathComponent(_ name: String) -> String? {
    /// Each part loses leading dots and spaces together: dropping dots alone turned ". .." into
    /// "..", and ". .x" into the hidden ".x" (SR13-01). The drop reads Unicode scalars, as the
    /// name is written on disk, not Characters: a dot with a combining mark or variation selector
    /// after it is one Character that isn't ".", yet its first byte still hides the item (SR14-01).
    /// Marks left at the front once their dot is gone are dropped with it.
    let parts = name
      .components(separatedBy: CharacterSet(charactersIn: "/\0"))
      .map { part in
        let kept = part.unicodeScalars.drop { scalar in
          scalar == "." || scalar.properties.isWhitespace || scalar.properties.isGraphemeExtend
        }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      .filter { !$0.isEmpty }
    let component = parts.joined(separator: " - ")
    return component.isEmpty ? nil : component
  }

  private func handleSingleDownloadTaskFinished(_ task: URLSessionTask, fileURL: URL) {
    let serverFilename =
      task.response?.suggestedFilename
      ?? task.originalRequest?.url?.lastPathComponent
    let filename = serverFilename.flatMap(Self.safePathComponent) ?? fileURL.lastPathComponent

    let folderName = task.taskDescription.flatMap { description in
      folderNames.withLock { $0.removeValue(forKey: description) }
    }

    let documentsURL = DataManager.getDocumentsFolderURL()
    var destinationURL = documentsURL.appendingPathComponent(filename)
    if let folderName = folderName.flatMap(Self.safePathComponent) {
      let folderURL = documentsURL.appendingPathComponent(folderName, isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true, attributes: nil)
        destinationURL = folderURL.appendingPathComponent(filename)
      } catch {
        // The folder only groups the download when it's imported: without it the file still
        // goes to Documents and is imported there, so the download isn't lost (AQL20-02). With
        // the name made safe above, what's left is a file already holding that name, or a full
        // or unwritable disk, where the move fails too and reports it. Sent without the error
        // itself: its path names the book.
        let nsError = error as NSError
        SentrySDK.capture(message: "Single file download: couldn't create its folder") { scope in
          scope.setLevel(.warning)
          scope.setFingerprint(["single-download-folder"])
          scope.setContext(value: [
            "domain": nsError.domain,
            "code": nsError.code,
            "fileExistsAtFolderPath": FileManager.default.fileExists(atPath: folderURL.path),
          ], key: "download")
        }
      }
    }

    do {
      try FileManager.default.moveItem(at: fileURL, to: destinationURL)
    } catch {
      sendEvent(.error(.general, task: task, underlyingError: error))
    }
  }
}
