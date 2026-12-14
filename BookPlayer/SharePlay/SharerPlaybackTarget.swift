import AVFoundation
import BookPlayerKit
import Combine
import Foundation

/// The person sharing has an audio interruption (Becky's option A, 2026-10-20): the group stays paused.
enum ListenTogetherSharerInterruption: Equatable {
  /// A call, Siri, an alarm or another app has the sharer's audio: the group continues when it ends.
  case interrupted
  /// It ended without permission to resume (or the book wasn't playing): the sharer presses Play.
  case needsPlay
}

/// Drives the sharer's normal player through its protocol. PlayerManager itself is not modified.
///
/// Start-position fix D (build 4): `PlayerManager.jumpTo` always saves the new time as the book's
/// progress. So until every listener who joined has said it is in step at the sharer's place
/// (`.inStep`, fix round 1 C1: never a coordinator command, which can be the sharer's own echo), a group
/// time that differs is never applied with a jump: the sharer plays or pauses where it is and asks the
/// group to come to it (`.reasserted`, at most once per `reassertInterval`). Every join re-arms this
/// (`rearm()`). The shared book is the only one ever moved or played by the group.
@MainActor
final class SharerPlaybackTarget: ListenTogetherPlaybackTarget, BPLogger {
  private let playerManager: PlayerManagerProtocol
  private let subject = PassthroughSubject<LocalPlaybackEvent, Never>()
  private var disposeBag = Set<AnyCancellable>()
  private nonisolated(unsafe) var seekTimer: Timer?

  /// State we just applied for a remote command; matching publisher output is our own echo.
  /// Expectations older than this are stale (the player never reacted) and must not swallow a real user action.
  private static let expectationLifetime: TimeInterval = 1.5
  private var expectedIsPlaying: (value: Bool, date: Date)?
  private var expectedRate: (value: Float, date: Date)?
  private var lastSample: (time: TimeInterval, date: Date, uuid: String?)?
  private let now: () -> Date
  /// The shared book's uuid; nil (tests) means whatever book the player holds.
  private let sharedItemUUID: String?
  /// The sharer's saved place in the shared book when the session started; the group starts here.
  let startPosition: TimeInterval?
  /// True once every listener who joined has reported `.inStep` at this device's place
  /// (`confirmGroup()`; the service decides). Until then, group times that differ are not applied
  /// (fix D). Always true without a start position.
  private(set) var isGroupEstablished: Bool
  /// The group has been confirmed at least once (the start position may be out of date since).
  private(set) var hasEverBeenEstablished: Bool
  /// The place protected since the last `rearm()`: restored by the backstop if the session ends
  /// unconfirmed with the shared book moved back.
  private var protectedPosition: TimeInterval?
  /// The person moved their own place since the last arming (reported as a seek): never undone.
  private var didReportLocalSeek = false
  private var lastReassertAt: Date?
  /// One re-assert waits for the end of the limit (round 2, N1): a refused one is delayed, never dropped.
  private var isReassertPending = false
  /// Bumped by `stop()` and `confirmGroup()`, so a pending re-assert from before never fires.
  private var reassertGeneration = 0
  /// Runs work after a delay (the session clock; test seam).
  private let schedule: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void
  /// A disagreement is answered with at most one re-assert per this many seconds (round 1, I1).
  static let reassertInterval: TimeInterval = 3

  var localEvents: AnyPublisher<LocalPlaybackEvent, Never> { subject.eraseToAnyPublisher() }
  /// Option A: the sharer's own audio interruption. While set, the group's play never reaches
  /// `PlayerManager.play()` (whose session activation failure is a fatalError outside TestFlight).
  @Published private(set) var interruption: ListenTogetherSharerInterruption?
  /// The shared book was playing when it was interrupted (so it resumes the group when allowed).
  private var resumesAfterInterruption = false
  private var lastStoppedPlayingAt: Date?
  /// The book that was loaded when playback last started. A pause belongs to that book even if the
  /// player has already switched to another one (SR7-01).
  private var playingItemUUID: String?
  /// The shared book's place the last time it was loaded here. A pause reported after the player has
  /// switched to another book uses it, not `bookTime` (which is then the start position, or 0).
  private var lastSharedBookTime: TimeInterval?
  /// The shared book's place: the player's while it holds that book, else where the share started
  /// (never 0, or another book's time, just because the player holds something else).
  /// Read from the engine when it can be (the saved time only moves on PlayerManager's 1 s tick, so a
  /// place asserted from it, or a group time compared with it, was up to a second behind: the sharer
  /// then jumped back to it and said a word again).
  var bookTime: TimeInterval {
    if holdsSharedBook, let current = playerManager.currentItem {
      return playerManager.preciseBookTime ?? current.currentTime
    }
    return startPosition ?? 0
  }

  /// This device's own coordinated seeks (asserts, re-asserts, its person's skips): the coordinator
  /// sends each back to everyone, this phone included, a moment later. By then the sharer has played
  /// on, so jumping to the echo would replay what it just said.
  private var ownSeeks: [(time: TimeInterval, date: Date)] = []
  /// How long an own seek's echo is expected (a FaceTime round trip, with margin).
  static let ownSeekEchoLifetime: TimeInterval = 10

  func willCoordinateSeek(to bookTime: TimeInterval) {
    let date = now()
    ownSeeks.removeAll { date.timeIntervalSince($0.date) > Self.ownSeekEchoLifetime }
    ownSeeks.append((bookTime, date))
  }

  /// `time` is the echo of a recent own seek (taken once: a later seek to the same time is someone's).
  private func takeOwnSeekEcho(_ time: TimeInterval) -> Bool {
    let date = now()
    ownSeeks.removeAll { date.timeIntervalSince($0.date) > Self.ownSeekEchoLifetime }
    guard let index = ownSeeks.firstIndex(where: { abs($0.time - time) < 0.01 }) else { return false }
    ownSeeks.remove(at: index)
    return true
  }
  var isPlaying: Bool { playerManager.isPlaying }
  /// The shared book is playing here (not another book).
  var isPlayingForGroup: Bool { isPlaying && holdsSharedBook }
  /// The sharer's place may be asserted to the group: never while another book is loaded, and with
  /// no book loaded only before any confirmation (the start position is current until then).
  var canAssertPlace: Bool { !holdsOtherBook && (holdsSharedBook || !hasEverBeenEstablished) }
  /// How far a group time may be from this device's place and still count as "here" (round 1, I1):
  /// `bookTime` comes from PlayerManager's 1 s tick, so it lags by up to a second at the current speed.
  var placeTolerance: TimeInterval {
    let rate = Double(self.rate)
    return max(2, 1.5 * rate) + (isPlaying ? rate : 0)
  }
  func isAtOwnPlace(_ time: TimeInterval) -> Bool { abs(time - bookTime) <= placeTolerance }
  /// A listener's `.inStep` time was taken when its command arrived and then travelled as a message:
  /// while the shared book plays, up to 2 s more at the current speed is allowed for that delay. A
  /// listener says it once, so a report that misses would leave the protection on all session.
  func isInStepReportAtOwnPlace(_ time: TimeInterval) -> Bool {
    abs(time - bookTime) <= placeTolerance + (isPlayingForGroup ? 2 * Double(rate) : 0)
  }
  /// The player holds the shared book.
  var holdsSharedBook: Bool {
    guard let current = playerManager.currentItem else { return false }
    return sharedItemUUID == nil || current.uuid == sharedItemUUID
  }
  /// `uuid` is the shared book (any book counts when no shared book is named).
  private func isSharedBook(_ uuid: String?) -> Bool {
    guard let uuid else { return false }
    return sharedItemUUID == nil || uuid == sharedItemUUID
  }
  /// The player holds a book that is not the shared one: the group never plays or moves it.
  private var holdsOtherBook: Bool { playerManager.currentItem != nil && !holdsSharedBook }
  var rate: Float { playerManager.currentSpeed }

  /// `deliversOnMainQueue`: PlayerManager's playing publisher is fed from AVPlayer KVO, which is not
  /// promised to arrive on main (A-I1), so its values hop to the main queue (FIFO, so their order is
  /// kept) before this MainActor object touches them. Tests whose fake publishers already run on main
  /// may pass false to get the values synchronously.
  init(
    playerManager: PlayerManagerProtocol,
    sharedItemUUID: String? = nil,
    startPosition: TimeInterval? = nil,
    seekCheckInterval: TimeInterval = 0.5,
    now: @escaping () -> Date = Date.init,
    schedule: @escaping @MainActor (Duration, @escaping @MainActor () -> Void) -> Void = { delay, work in
      Task { @MainActor in
        try? await Task.sleep(for: delay)
        work()
      }
    },
    deliversOnMainQueue: Bool = true
  ) {
    self.playerManager = playerManager
    self.schedule = schedule
    self.sharedItemUUID = sharedItemUUID
    self.startPosition = startPosition
    self.isGroupEstablished = startPosition == nil
    self.hasEverBeenEstablished = startPosition == nil
    self.protectedPosition = startPosition
    self.now = now

    Self.onMain(playerManager.isPlayingPublisher().removeDuplicates().dropFirst(), hop: deliversOnMainQueue)
      .sink { [weak self] playing in
        MainActor.assumeIsolated { self?.handleIsPlaying(playing) }
      }
      .store(in: &disposeBag)

    Self.onMain(playerManager.currentSpeedPublisher().removeDuplicates().dropFirst(), hop: deliversOnMainQueue)
      .sink { [weak self] speed in
        MainActor.assumeIsolated { self?.handleSpeed(speed) }
      }
      .store(in: &disposeBag)

    seekTimer = Timer.scheduledTimer(withTimeInterval: seekCheckInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { if let self { self.checkForSeek(now: self.now()) } }
    }

    NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] note in
        let info = note.userInfo
        let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt)
          .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        let options = AVAudioSession.InterruptionOptions(
          rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        let wasSuspended = (info?[AVAudioSessionInterruptionReasonKey] as? UInt)
          == AVAudioSession.InterruptionReason.appWasSuspended.rawValue
        MainActor.assumeIsolated {
          guard let self, let type else { return }
          self.handleInterruption(type, shouldResume: options.contains(.shouldResume), wasSuspended: wasSuspended)
        }
      }
      .store(in: &disposeBag)

    // Upstream PlayerManager keeps playing when headphones disconnect. During a session that would
    // leave everyone else listening while this phone plays out loud, so pause (reported as local).
    NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] note in
        let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
          .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        MainActor.assumeIsolated {
          if reason == .oldDeviceUnavailable, self?.isPlaying == true { self?.playerManager.pause() }
        }
      }
      .store(in: &disposeBag)
  }

  /// Values from `publisher`, delivered on the main queue when `hop` is true.
  private static func onMain<P: Publisher>(_ publisher: P, hop: Bool) -> AnyPublisher<P.Output, Never>
  where P.Failure == Never {
    hop ? publisher.receive(on: DispatchQueue.main).eraseToAnyPublisher() : publisher.eraseToAnyPublisher()
  }

  /// Stops the seek timer and every subscription. Called by the session's teardown, so nothing fires
  /// after the session even if something still holds this target (M4). The deinit stays as a backstop.
  func stop() {
    restoreStartPositionIfMoved()
    cancelPendingReassert()
    seekTimer?.invalidate()
    seekTimer = nil
    disposeBag.removeAll()
  }

  deinit { seekTimer?.invalidate() }

  func isReady(at bookTime: TimeInterval) -> Bool { true }   // the sharer has the whole book

  private func sample(_ time: TimeInterval, at date: Date) {
    lastSample = (time, date, playerManager.currentItem?.uuid)
    if holdsSharedBook { lastSharedBookTime = time }
  }

  /// Whether a group time may move this device. Before the group is established, only a time at this
  /// device's own place is accepted; it never establishes the group (only listeners' `.inStep` does).
  private func acceptsGroupTime(_ time: TimeInterval) -> Bool {
    guard !isGroupEstablished else { return true }
    guard isAtOwnPlace(time) else {
      Self.logger.info(
        "Listen Together: group time \(time, privacy: .public) ignored; the sharer is at \(self.bookTime, privacy: .public)")
      return false
    }
    return true
  }

  /// A joiner arrived: protect this place again until it reports `.inStep`.
  func rearm() {
    guard startPosition != nil else { return }
    isGroupEstablished = false
    if holdsSharedBook { protectedPosition = bookTime }
    didReportLocalSeek = false
    Self.logger.info("Listen Together: protecting the sharer's place \(self.bookTime, privacy: .public) for a joiner")
  }

  /// Every joiner is in step at this device's place.
  func confirmGroup() {
    guard !isGroupEstablished else { return }
    isGroupEstablished = true
    hasEverBeenEstablished = true
    cancelPendingReassert()
    Self.logger.info("Listen Together: every listener is at the sharer's place")
  }

  /// Asks the group to come to this device's place (`.reasserted`; the bridge sends the seek) while a
  /// joiner is not in step. At most one goes out per `reassertInterval`: one inside the limit is not
  /// dropped but sent when the limit ends (round 2, N1), at most one pending, and only if still needed
  /// then. Used for rejected group times, off-place `.inStep` reports and state requests.
  func requestReassert() {
    guard !isGroupEstablished, canAssertPlace else { return }
    let date = now()
    guard let last = lastReassertAt, date.timeIntervalSince(last) < Self.reassertInterval else {
      sendReassert(at: date)
      return
    }
    guard !isReassertPending else { return }
    isReassertPending = true
    let wait = Self.reassertInterval - date.timeIntervalSince(last)
    Self.logger.info("Listen Together: re-assert delayed \(wait, privacy: .public)s (one went out recently)")
    let generation = reassertGeneration
    schedule(.milliseconds(Int((wait * 1000).rounded(.up)))) { [weak self] in
      guard let self, self.reassertGeneration == generation, self.isReassertPending else { return }
      self.isReassertPending = false
      guard !self.isGroupEstablished, self.canAssertPlace else { return }
      self.sendReassert(at: self.now())
    }
  }

  private func sendReassert(at date: Date) {
    lastReassertAt = date
    subject.send(.reasserted(at: bookTime))
  }

  private func cancelPendingReassert() {
    reassertGeneration += 1
    isReassertPending = false
  }

  func applyPlay(at bookTime: TimeInterval, rate: Float) {
    if interruption != nil {
      // Option A: never start the sharer's audio during its interruption; the group stays paused.
      Self.logger.info("Listen Together: group Play during the sharer's interruption; keeping the group paused")
      subject.send(.heldPaused(at: self.bookTime))
      return
    }
    if !holdsOtherBook, abs(rate - playerManager.currentSpeed) > 0.001 {
      expectedRate = (rate, now())
      playerManager.setSpeed(rate)
    }
    let accepted = acceptsGroupTime(bookTime)
    if accepted, holdsSharedBook, abs(bookTime - self.bookTime) > 0.5 {
      playerManager.jumpTo(bookTime, recordBookmark: false)
    }
    sample(accepted ? bookTime : self.bookTime, at: now())
    if !holdsOtherBook {
      // Only expect an echo if the state will actually change.
      expectedIsPlaying = playerManager.isPlaying ? nil : (true, now())
      // SR7-09: no Smart Rewind (the group would follow its seek) and no automatic sleep timer.
      playerManager.playForGroup()
    }
    if !accepted { requestReassert() }
  }

  func applyPause(at bookTime: TimeInterval) {
    // SR7-01: the group's Pause never stops another book the sharer is playing.
    guard !holdsOtherBook else {
      sample(self.bookTime, at: now())
      return
    }
    expectedIsPlaying = playerManager.isPlaying ? (false, now()) : nil
    playerManager.pause()
    // A pause never establishes the group (its time is this device's own) and never jumps before then.
    if isGroupEstablished, holdsSharedBook, abs(bookTime - self.bookTime) > 0.5 {
      playerManager.jumpTo(bookTime, recordBookmark: false)
      sample(bookTime, at: now())
    } else {
      sample(self.bookTime, at: now())
    }
  }

  func applySeek(to bookTime: TimeInterval) {
    if takeOwnSeekEcho(bookTime) {
      // Already applied here when it was made; the group comes to this place, nothing moves.
      Self.logger.info("Listen Together: echo of the sharer's own seek \(bookTime, privacy: .public); no jump")
      sample(self.bookTime, at: now())
      return
    }
    guard acceptsGroupTime(bookTime) else {
      sample(self.bookTime, at: now())
      requestReassert()
      return
    }
    // Already there (for example the echo of this device's own coordinated seek): no jump, which
    // would only save the same time again and make the player stutter.
    guard holdsSharedBook, abs(bookTime - self.bookTime) > 0.5 else { return }
    playerManager.jumpTo(bookTime, recordBookmark: false)
    sample(bookTime, at: now())
  }

  /// The backstop for fix D: the session ends while a joiner was not yet in step, yet the shared book
  /// is now earlier than the protected place (something outside the guard moved it). Its saved place is
  /// put back. Listening on from there, or the person's own seek, is never undone. Only while the
  /// shared book is loaded (Notes.md: a book switched away from is not checked).
  private func restoreStartPositionIfMoved() {
    guard !isGroupEstablished, !didReportLocalSeek, sharedItemUUID != nil, let protectedPosition, holdsSharedBook,
      let current = playerManager.currentItem,
      current.currentTime < protectedPosition - 2
    else { return }
    Self.logger.info(
      "Listen Together: restoring the sharer's place \(protectedPosition, privacy: .public) (was \(current.currentTime, privacy: .public))")
    playerManager.jumpTo(protectedPosition, recordBookmark: false)
  }

  func applyRate(_ rate: Float) {
    // SR7-01: the group's speed never changes another book the sharer is playing.
    guard !holdsOtherBook, abs(rate - playerManager.currentSpeed) > 0.001 else { return }
    expectedRate = (rate, now())
    playerManager.setSpeed(rate)
  }

  /// The sharer's audio interruption (option A). Internal for tests. A stale `.began` from a suspended
  /// app is ignored. `.ended` with permission resumes the group if it was playing; otherwise the
  /// sharer is asked to press Play.
  func handleInterruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool, wasSuspended: Bool = false) {
    switch type {
    case .began:
      guard !wasSuspended else {
        Self.logger.info("Listen Together: ignoring a stale sharer interruption (the app was suspended)")
        return
      }
      guard interruption != .interrupted else { return }
      let stoppedJustNow = lastStoppedPlayingAt.map { now().timeIntervalSince($0) < 2 } ?? false
      resumesAfterInterruption = holdsSharedBook && (playerManager.isPlaying || stoppedJustNow)
      Self.logger.info("Listen Together: the sharer is interrupted (was playing=\(self.resumesAfterInterruption, privacy: .public))")
      interruption = .interrupted
    case .ended:
      guard interruption == .interrupted else { return }
      if shouldResume, resumesAfterInterruption {
        Self.logger.info("Listen Together: the sharer's interruption ended; resuming the group")
        interruption = nil
        resumesAfterInterruption = false
        // PlayerManager may already have resumed by itself; its play is reported to the group as usual.
        if !playerManager.isPlaying { playerManager.playForGroup() }
      } else {
        Self.logger.info("Listen Together: the sharer's interruption ended; waiting for the sharer's Play")
        resumesAfterInterruption = false
        interruption = .needsPlay
      }
    @unknown default:
      break
    }
  }

  private func handleIsPlaying(_ playing: Bool) {
    if !playing { lastStoppedPlayingAt = now() }
    if playing, interruption != nil {
      // The sharer's own audio plays again (their Play, or the system resumed it): it is over.
      interruption = nil
      resumesAfterInterruption = false
    }
    let expected = expectedIsPlaying
    expectedIsPlaying = nil
    // SR7-01: only the shared book's play and pause reach the group. A pause is judged by the book
    // that was playing, so stopping the shared book to switch to another one still pauses the group.
    if playing { playingItemUUID = playerManager.currentItem?.uuid }
    let itemUUID = playing ? playerManager.currentItem?.uuid : (playingItemUUID ?? playerManager.currentItem?.uuid)
    if !playing { playingItemUUID = nil }
    guard isSharedBook(itemUUID) else { return }
    if playing { lastSharedBookTime = bookTime }
    if let expected, expected.value == playing,
      now().timeIntervalSince(expected.date) <= Self.expectationLifetime
    {
      return
    }
    // The shared book's place, even when the player already holds the next book.
    let time = holdsSharedBook ? bookTime : (lastSharedBookTime ?? bookTime)
    sample(time, at: now())
    subject.send(playing ? .played(at: time, rate: rate) : .paused(at: time))
  }

  private func handleSpeed(_ speed: Float) {
    let expected = expectedRate
    expectedRate = nil
    // SR7-01: another book's speed (set by the sharer, or loaded with that book) stays on this phone.
    guard holdsSharedBook else { return }
    if let expected, abs(expected.value - speed) < 0.001,
      now().timeIntervalSince(expected.date) <= Self.expectationLifetime
    {
      return
    }
    subject.send(.rateChanged(speed))
  }

  /// PlayerManager has no seek publisher, so compare where we are with where we should be.
  func checkForSeek(now: Date) {
    let current = bookTime
    let uuid = playerManager.currentItem?.uuid
    if holdsSharedBook { lastSharedBookTime = current }
    defer { lastSample = (current, now, uuid) }
    // A different (or no) book is a new baseline, never a seek.
    guard let last = lastSample, let uuid, last.uuid == uuid else { return }
    let elapsed = now.timeIntervalSince(last.date)
    let rate = Double(self.rate)
    let advance = isPlaying ? elapsed * rate : 0
    let threshold = max(2, 1.5 * rate)
    // A lagging clock (stall, slow start) is not a seek; only backward jumps or forward overshoots are.
    if current < last.time - 1 || current > last.time + advance + threshold {
      didReportLocalSeek = true
      subject.send(.seeked(to: current, from: last.time))
    }
  }
}
