//
//  MediaServerFetchSlot.swift
//  BookPlayer
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import Foundation

/// The one library fetch a media-server screen has in flight (BP-20261112-17, -18).
///
/// Starting a fetch cancels the one before it, and a fetch that was cancelled or replaced never
/// applies its results or shows its error. Checking for `CancellationError` alone isn't enough:
/// a cancelled `URLSession` request throws `URLError(.cancelled)`, and a request can finish just
/// as it's replaced. Only the fetch that is still current frees the slot when it ends, so an old
/// fetch finishing late can't mark the slot free while its replacement runs (which let paging
/// start a second fetch beside it).
@MainActor
final class MediaServerFetchSlot {
  private var task: Task<Void, Never>?
  private var generation = 0

  /// A fetch is running; paging waits for it instead of starting another
  var isBusy: Bool { task != nil }

  /// Runs `fetch`, cancelling any fetch already running. `fetch` does the network work and
  /// returns what to apply; that, or `onError`, runs only while this fetch is still current.
  func start(
    _ fetch: @escaping @MainActor () async throws -> (@MainActor () -> Void),
    onError: @escaping @MainActor (any Error) -> Void
  ) {
    task?.cancel()
    generation += 1
    let generation = generation

    task = Task { @MainActor in
      defer {
        if self.generation == generation { self.task = nil }
      }

      do {
        let apply = try await fetch()
        guard self.isCurrent(generation) else { return }
        apply()
      } catch {
        guard self.isCurrent(generation), !(error is CancellationError) else { return }
        onError(error)
      }
    }
  }

  /// Cancels the running fetch; nothing it returns afterwards is applied
  func cancel() {
    task?.cancel()
    task = nil
    generation += 1
  }

  private func isCurrent(_ generation: Int) -> Bool {
    self.generation == generation && !Task.isCancelled
  }
}
