# context.md - current snapshot

Date: 2026-11-28
Branch: `develop` at 28921549 plus notes, local, not pushed (origin/develop c6057686).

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
- November 20: upstream player merge (b566c354, PlayerManager behind PlaybackEngine) tested and on develop.
- November 17 to 18: SR7 audit fixes (SR7-01 to -11) on develop.

## Test results
- 2026-11-28 develop 28921549 (includes everything merged Nov 25), sim 7B46F85F, no parallel: 1962 tests, 0
  failures; TSan on 6 SharePlay and player classes: 155 clean.
- 2026-11-24 fix/bp-20261112-high 24d5f366, iPhone 18 Pro sim, no parallel testing: 1949 tests, 0
  failures; TSan on the 4 touched classes: 18 tests clean.
- 2026-11-24 fix/sr6-01-rejoin-other-audio, same setup: 1939 tests, 0 failures; TSan on ListenerPlayerTests
  and ListenerPlayerResetTests: 55 tests clean.
- Merged develop (Nov 25) not yet built or tested: today is Becky's day off (her time). Command for the next
  Pro window: `xcodebuild build-for-testing` then `test-without-building -only-testing:BookPlayerTests
  -parallel-testing-enabled NO` on sim 7B46F85F, behind pro-slot.

## Next steps
0. TestFlight 5.22.2 (7) from 28921549: archive failed, Xcode has no Apple account on the Pro. After Becky signs
   in (Xcode, Settings, Accounts), take pro-slot, archive with CURRENT_PROJECT_VERSION=7 MARKETING_VERSION=5.22.2
   (recipe in Notes.md, build 6), upload internal only, then send the Test Coordinator the two scenarios.
1. Booked Pro slot (resource lead, Nov 26): Monday Nov 30 22:00 to 23:50, unit tests only. Take pro-slot at
   22:00 (no override); if sim 7B46F85F is still booted, tell the resource lead, don't shut it down. Run
   develop 961d9827, fix/bp-20261112-05-logout-admission 8356e8b1, fix/bp-20261112-17-18-fetch-slot ee856c2b
   (full suite each, then TSan on touched classes). Stop by 23:50, release, shut down and erase the sim.
   Wednesday Dec 2 12:05 to 15:20 is also BookPlayer's (Becky, Nov 28): Monday leftovers, then
   fix/bp-20261112-19-stale-bookmarks 18ce4dee (full suite, TSan on BookmarksViewModelTests).
2. Push develop (fast-forward) once its Nov 30 suite passes: Becky said yes on Nov 28. If anything fails,
   don't push; report it.
3. Xcode install of develop on both iPhones when the testing coordinator (local_2c35a663) says Becky is
   ready; then send it the install commit. SR7-01, 07, 09 are queued there.
4. Review Codex's Swift 6 SharePlay work when it's posted in chat.md (it may now start from develop).
5. dd0bde92 (TestFlight 7 blocker): Michael's shares fail; needs Console logs ("Listen Together") from
   Michael's phone.
6. BP-20261112-05, -06 (needs Sourcery), then P2 items -11 to -22. Needs Becky: -08, -09, -10, and the
   BP-07 failed-archive message.
7. Split files over 700 lines: SharePlaySessionService.swift, SharePlaySessionService+Session.swift,
   ListenerPlayer.swift (1075).
8. Mark the new Listen Together strings for translation before a release.

## Open questions for Becky
- Sign in to Xcode on the Pro so TestFlight 7 can be uploaded.
- dd0bde92: Michael's free storage, iOS version and BookPlayer build.

## Constraints
- PlayerManager.swift and PlaybackEngine: Becky approves before implementation changes.
- Never commit BuildConfiguration/Debug.xcconfig or Release.xcconfig. Leave the untracked .nova/ alone.
- Simulator: iPhone 18 Pro 7B46F85F, behind ~/.local/bin/pro-slot.
