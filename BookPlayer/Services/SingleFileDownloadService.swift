//
//  DownloadService.swift
//  BookPlayer
//
//  Created by Lysann Tranvouez on 2024-10-29.
//  Copyright © 2024 BookPlayer LLC. All rights reserved.
//

import BookPlayerKit
import Combine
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

  private func handleSingleDownloadTaskFinished(_ task: URLSessionTask, fileURL: URL) {
    let filename =
      task.response?.suggestedFilename
      ?? task.originalRequest?.url?.lastPathComponent
      ?? fileURL.lastPathComponent

    let folderName = task.taskDescription.flatMap { description in
      folderNames.withLock { $0.removeValue(forKey: description) }
    }

    var destinationURL: URL
    if let folderName {
      let folderURL = DataManager.getDocumentsFolderURL().appendingPathComponent(folderName)
      destinationURL = folderURL.appendingPathComponent(filename)

      do {
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true, attributes: nil)
      } catch {
        destinationURL = DataManager.getDocumentsFolderURL().appendingPathComponent(filename)
      }
    } else {
      destinationURL = DataManager.getDocumentsFolderURL().appendingPathComponent(filename)
    }

    do {
      try FileManager.default.moveItem(at: fileURL, to: destinationURL)
    } catch {
      sendEvent(.error(.general, task: task, underlyingError: error))
    }
  }
}
