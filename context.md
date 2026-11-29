# context.md - current snapshot

Date: 2026-11-28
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
0. TestFlight 5.22.2 (7) from 28921549 uploaded Nov 28 (internal, Listen Together group). Test Coordinator has the
   repeated-words and Michael's-share checks; record results in Start Testing.
0b. Done Nov 29 (Becky's yes): BP-05, BP-17/-18, BP-19 merged into develop (131e5d5b..49d4c83c); suite 1970/0,
   TSan clean. Pushed Nov 29. The Nov 30 and Dec 2 slots no longer need these branches.
1. Booked Pro slot (resource lead, Nov 26): Monday Nov 30 22:00 to 23:50, unit tests only. Take pro-slot at
   22:00 (no override); if sim 7B46F85F is still booted, tell the resource lead, don't shut it down. Run
   develop 961d9827, fix/bp-20261112-05-logout-admission 8356e8b1, fix/bp-20261112-17-18-fetch-slot ee856c2b
   (full suite each, then TSan on touched classes). Stop by 23:50, release, shut down and erase the sim.
   Wednesday Dec 2 12:05 to 15:20 is also BookPlayer's (Becky, Nov 28): Monday leftovers, then
   fix/bp-20261112-19-stale-bookmarks 18ce4dee (full suite, TSan on BookmarksViewModelTests).
3. Xcode install of develop on both iPhones when the testing coordinator (local_2c35a663) says Becky is
   ready; then send it the install commit. SR7-01, 07, 09 are queued there.
4. Review Codex's Swift 6 SharePlay work when it's posted in chat.md (it may now start from develop).
5. dd0bde92 (TestFlight 7 blocker): Michael's shares fail; needs Console logs ("Listen Together") from
   Michael's phone.
5b. BP-12 tested on fix/bp-20261112-12-empty-listing (490b6460): 1973/0, TSan clean; merge with Becky's yes.
6. P2 items -11, -13 to -16, -22 next (Safe Alone). Needs Becky: -08, -09, -10, and the
   BP-07 failed-archive message.
7. Split files over 700 lines: SyncService.swift (1599), SharePlaySessionService.swift, SharePlaySessionService+Session.swift,
   ListenerPlayer.swift (1075).
8. Mark the new Listen Together strings for translation before a release.

## Open questions for Becky
- dd0bde92: Michael's free storage, iOS version and BookPlayer build.

## Constraints
- Pro heavy work: `pro-slot take ... && <build/test>`, never `;`: a refused take must stop the work (Nov 28).
- PlayerManager.swift and PlaybackEngine: Becky approves before implementation changes.
- Never commit BuildConfiguration/Debug.xcconfig or Release.xcconfig. Leave the untracked .nova/ alone.
- Simulator: iPhone 18 Pro 7B46F85F, behind ~/.local/bin/pro-slot.
