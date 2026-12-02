# context.md - current snapshot

Date: 2026-12-02 (morning)
Branch: `develop` at 4978bc66, pushed (Becky's yes, Nov 30): the Nov 30 integration fast-forwarded in.

## Goal
Swift 6 mode for the whole app, iOS 27 ready, same design, Listen Together solid, no data races, files under
700 lines (Becky, Nov 29; plan in Notes.md Nov 29). Meanwhile: TestFlight build 7.

## Last work
- December 2 morning: SR12-01 (gap in my BP-15 sign-in fix) fixed on fix/sr12-01-sign-in-turns
  (17dd75df, not built yet): sign-ins take turns. Test in today's 12:45 slot. SR12-02 labelled Needs Becky.
- November 30 night: integrate/2026-11-30-fixes tested and fast-forwarded into develop (4978bc66). The run
  found three bugs in my own untested fixes, all fixed on their branches: BP-14 test didn't build (22ed5536),
  BP-11 backups all deleted by validation (6d445e9f), BP-15 test stub race (945fa6a2). 7 items to Testing.
  Pre-existing upstream race SyncService.isActive (logout vs scheduleMissingItemsIfNeeded) filed cd98ee9b,
  for Anti-Gravity's Swift 6 pass.
- November 30: graded Anti-Gravity's refactor (Review.md AG1-01..06); Collaboration.md set up; it agreed,
  fixed AG1-02/-04/-05 on swift6/antigravity-refactor (pass-through setters still to improve).
- November 29: Swift 6 in place target by target; concurrency-only PlayerManager changes OK (Notes.md Nov 29).

## Test results
- 2026-11-30 develop 4978bc66, sim 7B46F85F (iOS 27.2), no parallel: 1996 tests, 0 failures. TSan on the fix
  tests (download, 10 Hardcover classes, backups, SyncListSession, SharedFileStager): 95 tests, 0 warnings;
  AccountSignInTests under TSan stop on upstream race cd98ee9b (4 of 6 run).
- Command: `xcodebuild build-for-testing`, then `test-without-building -only-testing:BookPlayerTests
  -parallel-testing-enabled NO` on sim 7B46F85F, behind pro-slot.

## Next steps
0. TestFlight 5.22.2 (7): check 1 (Nov 29) no repeated words on the sharer, but Michael (listener) heard nothing.
   Paused (Nov 29): Michael couldn't import his book. Owed: check 2, check 1's pause/play, his Console log.
1. Done Nov 30 night (develop 4978bc66). Wednesday Dec 2 12:45 to 15:20 (moved from 12:05 by the resource lead, Dec 1): the Swift 6
   baseline (item 4). Anti-Gravity may now cut swift6/antigravity-splits from develop (told in Collaboration.md).
3. Xcode install of develop on both iPhones when the testing coordinator (local_2c35a663) says Becky is
   ready; then send it the install commit. SR7-01, 07, 09 are queued there.
4. Swift 6 migration: Anti-Gravity does it, this lead grades each batch in Review.md (Becky, Nov 30; rules in
   Review.md AG1). This lead runs the strict-concurrency baseline (command-line override, no project change) on
   develop in the Wednesday Dec 2 slot and records warnings per target for it.
5. dd0bde92 (TestFlight 7 blocker): Michael's shares fail; needs Console logs ("Listen Together") from
   Michael's phone.
6. Safe Alone P2 queue written (all wait for the Monday slot). Needs Becky: -08, -09, -10, the BP-07
   failed-archive message (and SR11-01). Mark new Listen Together strings for translation before a release.
7. Splits: SyncService split is on develop. Anti-Gravity redoes its work on swift6/antigravity-splits from
   develop (Review.md AG1 steps, its Tue Dec 1 22:00 slot); grade it when Becky says it's ready.

- Simulator plan (Becky, Nov 30): sweep 1 on develop: Thu Dec 3 22:00-23:50 iPhone 18 Pro (release check, UI
  tests, flows); Fri Dec 4 08:00-12:00 iPad Pro 13 then iPhone Duo. Sweep 2 after Swift 6, before TestFlight 8.
  Watch: on the Neo (Becky allows it any time, even her hours), worktree ~/Developer/Swift/BookPlayer-watch.
  Wake-ups are session-only crons in the BookPlayer lead chat (lost if the app quits: re-create from here).

## Open questions for Becky
- SR12-02 (32af3dd7): may the share extension say "Copying files to BookPlayer" after Done? (new speech)
- dd0bde92: Michael's free storage, iOS version and BookPlayer build.

## Constraints
- Pro heavy work: `pro-slot take "BookPlayer lead" "<what>" && <build/test>` (exact name: bookings), never `;`.
- PlayerManager.swift and PlaybackEngine: Becky approves behaviour changes; concurrency-only OK (Nov 29).
- Never commit BuildConfiguration/Debug.xcconfig or Release.xcconfig. Leave the untracked .nova/ alone.
- Simulator: iPhone 18 Pro 7B46F85F, behind ~/.local/bin/pro-slot.
