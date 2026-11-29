# context.md - current snapshot

Date: 2026-11-29
Branch: `develop`, pushed to GitHub Nov 29 at Becky's request (f206d6f7..5863dc63, fast-forward).

## Goal
Listen Together: share downloaded audiobooks, keep playback and own-copy progress in sync, and support
VoiceOver and Zoom. Get develop ready for TestFlight build 7.

## Last work
- November 28: Listen Together repeated words on the sharer fixed (precise sharer time, own seek echoes ignored,
  Play uses the command's host time) and "Download This Book First" instead of Listen Together vanishing for a
  book not on the phone (dd0bde92, Michael). Commit 28921549, fast-forwarded into develop.
- November 25: both tested fix branches merged into develop. Code merged without conflicts (the branches
  touch different files; merged code equals the union of the two tested trees). Notes.md combined in date
  order; context.md rewritten.
- November 24: fix/bp-20261112-high tested (BP-20261112-03 backup name clash, -04 stale sync session,
  -07 archive removal); fix/sr6-01-rejoin-other-audio tested (rejoin waits for Play instead of cutting off
  other audio). Both pushed to GitHub as branches; Start Testing items moved to Testing.
- November 23: Becky chose Swift 5 mode kept (as upstream); Codex makes the SharePlay code Swift 6 clean
  (brief ~/.codex/handoffs/claude-to-codex-bookplayer-shareplay-swift6-2026-11-23.md), Claude reviews.
  iPhones get develop by an Xcode install, not TestFlight 7. AQL10-02 closed (false positive, SE-0316).

## Test results
- 2026-11-28 develop 28921549 (includes everything merged Nov 25), sim 7B46F85F, no parallel: 1962 tests, 0
  failures; TSan on 6 SharePlay and player classes: 155 clean.
- Command: `xcodebuild build-for-testing`, then `test-without-building -only-testing:BookPlayerTests
  -parallel-testing-enabled NO` on sim 7B46F85F, behind pro-slot.

## Next steps
0. TestFlight 5.22.2 (7): check 1 (Nov 29) no repeated words on the sharer, but Michael (listener) heard nothing.
   Asked the Test Coordinator for his Console logs or 5 answers; check 2 (Michael shares) under way.
1. BP-05, -12, -17/-18, -19 merged and pushed Nov 29 (suite 1973/0, TSan clean). Pro slots: Monday Nov 30
   22:00 to 23:50 (take at 22:00, no override; if sim 7B46F85F is booted, tell the resource lead). Run BP-14
   (0b27a597): build, full suite, TSan on SingleFileDownloadServiceTests; then BP-16 (3268debd on
   fix/bp-20261112-16-hardcover-status-order): TSan on Hardcover tests; then BP-11 (1e56ece0 on
   fix/bp-20261112-11-backup-snapshot): TSan on DatabaseBackupTests; then BP-13 (1a2aa8e1 on
   fix/bp-20261112-13-chapter-server-identity); then BP-15 (7f0a41e8 on fix/bp-20261112-15-login-rollback):
   TSan on AccountSignInTests; then BP-22 (6746a15b on fix/bp-20261112-22-share-staging). Full suite each. Stop by 23:50, erase, release.
   Wednesday Dec 2 12:05 to 15:20 (Becky, Nov 28): leftovers.
3. Xcode install of develop on both iPhones when the testing coordinator (local_2c35a663) says Becky is
   ready; then send it the install commit. SR7-01, 07, 09 are queued there.
4. Review Codex's Swift 6 SharePlay work when it's posted in chat.md (it may now start from develop).
5. dd0bde92 (TestFlight 7 blocker): Michael's shares fail; needs Console logs ("Listen Together") from
   Michael's phone.
5b. BP-12 merged into develop Nov 29 (c3a5d9ba): 1973/0, TSan clean. Pushed Nov 29.
6. Safe Alone P2 queue written (all wait for the Monday slot). Needs Becky: -08, -09, -10, and the
   BP-07 failed-archive message.
7. Split files over 700 lines: SyncService.swift (1599), HardcoverService.swift (1026), SharePlaySessionService.swift, SharePlaySessionService+Session.swift,
   ListenerPlayer.swift (1075).
8. Mark the new Listen Together strings for translation before a release.

## Open questions for Becky
- dd0bde92: Michael's free storage, iOS version and BookPlayer build.

## Constraints
- Pro heavy work: `pro-slot take ... && <build/test>`, never `;`: a refused take must stop the work (Nov 28).
- PlayerManager.swift and PlaybackEngine: Becky approves before implementation changes.
- Never commit BuildConfiguration/Debug.xcconfig or Release.xcconfig. Leave the untracked .nova/ alone.
- Simulator: iPhone 18 Pro 7B46F85F, behind ~/.local/bin/pro-slot.
