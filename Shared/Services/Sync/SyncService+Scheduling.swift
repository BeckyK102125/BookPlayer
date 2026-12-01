//
//  SyncService+Scheduling.swift
//  BookPlayer
//
//  Copyright © 2022 BookPlayer LLC. All rights reserved.
//

import Foundation

// MARK: - Scheduling

extension SyncService {
  public func scheduleMove(items: [LibraryItemRef], to parentFolder: LibraryItemRef?) {
    guard isActive else { return }
    
    Task {
      for relativePath in items {
        await jobManager.scheduleMoveItemJob(with: relativePath, to: parentFolder)
      }
    }
  }
}

extension SyncService {
  func scheduleMetadataUpdate(params: [String: Any]) {
    guard
      isActive,
      let relativePath = params["relativePath"] as? String
    else { return }

    // No orderRank suppression here: automatic sorts are applied at query time
    // and never write ranks, so every rank update that reaches this point is a
    // genuine custom-arrangement change and must sync.
    Task {
      var params = params

      /// Override param `lastPlayDate` if it exists with the proper name
      if let lastPlayDate = params.removeValue(forKey: #keyPath(LibraryItem.lastPlayDate)) {
        params["lastPlayDateTimestamp"] = lastPlayDate
      }

      await jobManager.scheduleMetadataUpdateJob(with: relativePath, parameters: params)
    }
  }
}

extension SyncService {
  /// - Parameter announcesUploads: whether queued book files may start the continued task
  func handleItemsToUpload(_ items: [SyncableItem], announcesUploads: Bool = true) async {
    for item in items {
      await jobManager.scheduleLibraryItemUploadJob(for: item)
      
      if let externalResources = item.externalResources {
        for externalResource in externalResources {
          await jobManager.scheduleExternalResourceUpload(for: externalResource, itemOrigin: LibraryItemRef(relativePath: item.relativePath, uuid: item.uuid))
        }
      }
    }

    /// Bookmarks after every item, read in batches on a background context: a first sync
    /// registers the whole library, and this runs off main
    let bookmarksByPath = await libraryService.getUserBookmarks(forItemsAt: items.map(\.relativePath))
    for item in items {
      for bookmark in bookmarksByPath[item.relativePath] ?? [] {
        await jobManager.scheduleSetBookmarkJob(
          with: bookmark.relativePath,
          time: floor(bookmark.time),
          note: bookmark.note,
          for: item.uuid
        )
      }
    }

    // Media-server books have no file to upload from here (theirs goes up once downloaded)
    if announcesUploads, items.contains(where: { $0.type == .book && $0.mediaServerProviderName == nil }) {
      await MainActor.run {
        NotificationCenter.default.post(name: .bookUploadsQueued, object: nil)
      }
    }
  }

  /// Schedule upload tasks for recently imported books and folders
  public func scheduleUpload(items: [SimpleLibraryItem]) async {
    guard isActive else { return }

    let syncItems = items.map({ SyncableItem(from: $0) })

    let folders = items.filter({ $0.type != .book })

    var itemsToUpload = syncItems

    for folder in folders {
      if let contents = self.libraryService.getAllNestedItems(inside: folder.relativePath),
        !contents.isEmpty
      {
        itemsToUpload.append(contentsOf: contents)
      }
    }

    await handleItemsToUpload(itemsToUpload)
  }

  /// Check if there's an upload task queued for the item
  public func hasUploadTask(for relativePath: String) async -> Bool {
    return await jobManager.hasUploadTask(for: relativePath)
  }
}

// MARK: - Delete functionality
extension SyncService {
  public func scheduleDelete(_ items: [SimpleLibraryItem], mode: DeleteMode) {
    guard isActive else { return }

    Task {
      for item in items {
        await jobManager.scheduleDeleteJob(with: item.relativePath, mode: mode, for: item.uuid)
      }
    }
  }
}

extension SyncService {
  public func scheduleSetBookmark(
    relativePath: String,
    time: Double,
    note: String?,
    uuid: String
  ) {
    guard isActive else { return }

    Task {
      await jobManager.scheduleSetBookmarkJob(
        with: relativePath,
        time: time,
        note: note,
        for: uuid
      )
    }
  }

  public func scheduleDeleteBookmark(_ bookmark: SimpleBookmark) {
    guard isActive else { return }

    Task {
      await jobManager.scheduleDeleteBookmarkJob(
        with: bookmark.relativePath,
        time: bookmark.time,
        for: bookmark.uuid
      )
    }
  }

  public func scheduleRenameFolder(at relativePath: String, name: String, for uuid: String) {
    guard isActive else { return }

    Task {
      await jobManager.scheduleRenameFolderJob(with: relativePath, name: name, for: uuid)
    }
  }
}
