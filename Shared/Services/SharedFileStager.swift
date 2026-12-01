//
//  SharedFileStager.swift
//  BookPlayerKit
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import Foundation

/// Copies the files picked in the share sheet into the shared folder the app imports from
/// (BP-20261112-22). Every selected file gets its own name there: when its name is taken (by
/// another selected file or one still waiting to be imported) it's copied as "name 2.ext",
/// "name 3.ext"… A copy that fails is reported for that file, never skipped silently
public struct SharedFileStager: Sendable {
  /// What happened to one selected file
  public struct Outcome: Sendable {
    public let source: URL
    public let result: Result<URL, Error>
  }

  /// Tries again under the next name while a name is taken, up to this many names
  static let maxNameAttempts = 1000

  private let folder: URL
  private let copyItem: @Sendable (URL, URL) throws -> Void

  /// - Parameter copyItem: copies the first URL to the second, throwing
  ///   `CocoaError.fileWriteFileExists` when the second is taken (as `FileManager.copyItem` does)
  public init(
    folder: URL,
    copyItem: @escaping @Sendable (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
  ) {
    self.folder = folder
    self.copyItem = copyItem
  }

  /// Copies each file in order, one outcome per file in the same order
  public func stage(_ sources: [URL]) -> [Outcome] {
    sources.map { source in
      Outcome(source: source, result: Result { try stage(source) })
    }
  }

  /// The copy itself decides whether a name is free (it refuses to overwrite), so a name taken
  /// between a check and the copy can't be replaced
  private func stage(_ source: URL) throws -> URL {
    let name = source.lastPathComponent
    for attempt in 1...Self.maxNameAttempts {
      let destination = folder.appendingPathComponent(Self.name(name, attempt: attempt))
      do {
        try copyItem(source, destination)
        return destination
      } catch CocoaError.fileWriteFileExists {
        continue
      }
    }
    throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: folder.appendingPathComponent(name).path])
  }

  /// "chapter.mp3" for the first attempt, then "chapter 2.mp3", "chapter 3.mp3"; a name without
  /// an extension (a folder) gets the number at its end
  static func name(_ name: String, attempt: Int) -> String {
    guard attempt > 1 else { return name }
    let base = (name as NSString).deletingPathExtension
    let pathExtension = (name as NSString).pathExtension
    let numbered = "\(base) \(attempt)"
    return pathExtension.isEmpty ? numbered : "\(numbered).\(pathExtension)"
  }
}
