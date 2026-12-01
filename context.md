# context.md - current snapshot

Date: 2026-11-30
Branch: `develop`, pushed Nov 29 at Becky's request; the seven untested fix branches pushed too (Becky).

## Goal
Swift 6 mode for the whole app, iOS 27 ready, same design, Listen Together solid, no data races, files under
700 lines (Becky, Nov 29; plan in Notes.md Nov 29). Meanwhile: TestFlight build 7.

## Last work
- November 30 (afternoon): Becky approved fixes first, then Anti-Gravity redoes its clashing splits; Anti-Gravity
  does the Swift 6 migration and Claude grades it. Graded review AG1-01..06 at the top of Review.md. Integration
  branch integrate/2026-11-30-fixes (39768c4b, worktree ../BookPlayer-integration): the 8 fixes merged in order,
  only conflict pbxproj (both kept), `swiftc -parse` OK, not built.
- November 30: reviewed Anti-Gravity's swift6/antigravity-refactor (8 commits, local only, untested): faithful
  splits, pbxproj right, 1758 tests kept; clashes with BP-16 and BP-13 (Notes.md Nov 30). SR11-02 fix a57c7d28 on
  fix/sr11-02-refresh-race (stacked on the split); SR11-01 Needs Becky (BP-07 wording).
- November 29: Becky's decisions: Swift 6 migrated in place target by target (reverses Nov 23), concurrency-only
  PlayerManager changes approved, Claude takes Listen Together Swift 6 from Codex (told in chat.md). Start
  Testing project renamed "BookPlayer app - Becky Fork" (same id). No build (Becky's time).
- November 28: Listen Together repeated words fixed and "Download This Book First" added (28921549, develop).

## Test results
- 2026-11-28 develop 28921549 (includes everything merged Nov 25), sim 7B46F85F, no parallel: 1962 tests, 0
  failures; TSan on 6 SharePlay and player classes: 155 clean.
- Command: `xcodebuild build-for-testing`, then `test-without-building -only-testing:BookPlayerTests
  -parallel-testing-enabled NO` on sim 7B46F85F, behind pro-slot.

## Next steps
0. TestFlight 5.22.2 (7): check 1 (Nov 29) no repeated words on the sharer, but Michael (listener) heard nothing.
   Paused (Nov 29): Michael couldn't import his book. Owed: check 2, check 1's pause/play, his Console log.
1. BP-05, -12, -17/-18, -19 merged and pushed Nov 29 (suite 1973/0, TSan clean). Monday Nov 30 22:00 to 23:50
   (take at 22:00, no override; if sim 7B46F85F is booted, tell the resource lead): on
   integrate/2026-11-30-fixes build once, full suite, then TSan on SingleFileDownloadServiceTests, Hardcover
   tests, DatabaseBackupTests, AccountSignInTests, SyncListSessionTests, LibraryServiceBackupTests. Green:
   fast-forward develop to it and push (Becky's yes, Nov 30), move the 8 items to Testing, tell Anti-Gravity
   (via Becky; Review.md AG1). A failure: bisect by merge commit, leave develop alone. Erase, release.
   Wednesday Dec 2 12:05 to 15:20 (Becky, Nov 28): leftovers, then the Swift 6 baseline (item 4).
3. Xcode install of develop on both iPhones when the testing coordinator (local_2c35a663) says Becky is
   ready; then send it the install commit. SR7-01, 07, 09 are queued there.
4. Swift 6 migration: Anti-Gravity does it, this lead grades each batch in Review.md (Becky, Nov 30; rules in
   Review.md AG1). This lead runs the strict-concurrency baseline (command-line override, no project change) on
   develop in the Wednesday Dec 2 slot and records warnings per target for it.
5. dd0bde92 (TestFlight 7 blocker): Michael's shares fail; needs Console logs ("Listen Together") from
   Michael's phone.
6. Safe Alone P2 queue written (all wait for the Monday slot). Needs Becky: -08, -09, -10, the BP-07
   failed-archive message (and SR11-01). Mark new Listen Together strings for translation before a release.
7. Splits: SyncService split rides in tonight's integration. Anti-Gravity then redoes its work on a new branch
   from develop (Review.md AG1 steps); grade it when Becky says it's ready.

- Simulator plan (Becky, Nov 30): sweep 1 on develop: Thu Dec 3 22:00-23:50 iPhone 18 Pro (release check, UI
  tests, flows); Fri Dec 4 08:00-12:00 iPad Pro 13 then iPhone Duo. Sweep 2 after Swift 6, before TestFlight 8.
  Watch: on the Neo (Becky allows it any time, even her hours), worktree ~/Developer/Swift/BookPlayer-watch.
  Wake-ups are session-only crons in the BookPlayer lead chat (lost if the app quits: re-create from here).

## Open questions for Becky
- dd0bde92: Michael's free storage, iOS version and BookPlayer build.

## Constraints
- Pro heavy work: `pro-slot take "BookPlayer lead" "<what>" && <build/test>` (exact name: bookings), never `;`.
- PlayerManager.swift and PlaybackEngine: Becky approves behaviour changes; concurrency-only OK (Nov 29).
- Never commit BuildConfiguration/Debug.xcconfig or Release.xcconfig. Leave the untracked .nova/ alone.
- Simulator: iPhone 18 Pro 7B46F85F, behind ~/.local/bin/pro-slot.
