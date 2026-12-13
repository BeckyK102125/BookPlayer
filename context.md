# context.md - current snapshot

Date: 2026-12-13 14:20
Branch: `develop`, pushed after 15:00 in the Pro's time.

## Goal
Swift 6 mode for the whole app, iOS 27 ready, same design, Listen Together solid, no data races, files under
700 lines (Becky, Nov 29; plan in Notes.md Nov 29). Meanwhile: TestFlight build 7.

## Last work
- December 2 slot: SR12-01 (gap in my BP-15 sign-in fix, sign-ins now take turns) tested and merged
  (014bfac7), item to Testing. Swift 6 baseline recorded (Notes.md Dec 2 12:46): 1547 warnings with strict
  concurrency complete vs 168 plain; Kit 245, app 329, tests 634. Old worktrees removed. SR12-02 Needs Becky.
- November 30 night: integrate/2026-11-30-fixes tested and fast-forwarded into develop (4978bc66). The run
  found three bugs in my own untested fixes, all fixed on their branches: BP-14 test didn't build (22ed5536),
  BP-11 backups all deleted by validation (6d445e9f), BP-15 test stub race (945fa6a2). 7 items to Testing.
  Pre-existing upstream race SyncService.isActive (logout vs scheduleMissingItemsIfNeeded) filed cd98ee9b,
  for Anti-Gravity's Swift 6 pass.
- November 29: Swift 6 in place target by target; concurrency-only PlayerManager changes OK (Notes.md Nov 29).

## Test results
- 2026-12-08 develop 8cc1be79 (AQL20 merged): 2002/0; TSan only the known DirectoryWatcher race. Release check
  6.0.2 PASSED (iOS 26.5 and 27.2, 4 scenarios each). Sweep 1 flows on iPhone 18 Pro: no bugs (Notes.md Dec 8 21:36).
- 2026-12-08 swift6/antigravity-splits 4637bb23, sim 7B46F85F: 1998 tests, 0 failures; TSan 41/0.
- 2026-12-02 develop 014bfac7 code: 1998/0; TSan AccountSignInTests stops on race cd98ee9b.
- Command: `xcodebuild build-for-testing`, then `test-without-building -only-testing:BookPlayerTests
  -parallel-testing-enabled NO` on sim 7B46F85F, behind pro-slot.

## Next steps
0. TestFlight 5.22.2 (7): check 1 (Nov 29) no repeated words on the sharer, but Michael (listener) heard nothing.
   Paused (Nov 29): Michael couldn't import his book. Owed: check 2, check 1's pause/play, his Console log.
1. Done Dec 2: the Swift 6 baseline (item 4), told to Anti-Gravity in Collaboration.md. Anti-Gravity may cut
   swift6/antigravity-splits from develop.
3. Xcode install of develop on both iPhones when the testing coordinator (local_2c35a663) says Becky is
   ready; then send it the install commit. SR7-01, 07, 09 are queued there.
4. Swift 6 migration: Anti-Gravity does it, this lead grades each batch in Review.md (Becky, Nov 30; rules in
   Review.md AG1). Baseline done Dec 2 (Notes.md); rerun the same command to grade each batch.
5. dd0bde92 (TestFlight 7 blocker): Michael's shares fail; needs Console logs ("Listen Together") from
   Michael's phone.
6. Safe Alone P2 queue written (all wait for the Monday slot). Needs Becky: -08, -09, -10, the BP-07
   failed-archive message (and SR11-01). Mark new Listen Together strings for translation before a release.
7. Swift 6 step 3: batch 1 (ArtworkService, PreferencesSyncService) graded A Dec 8 (Review.md AG2): 1998/0,
   TSan clean, 0 strict warnings in both files. Batch 2 (SyncQueueService + Operations) due Fri Dec 11 15:00;
   I build it Mon Dec 14 10:05-11:30; batch 3 (SyncService family + cd98ee9b, in early Dec 9, e9a288c6) 11:35-13:30 (crons needed). Hourly check wakes it.
   Git outside its sandbox: Becky yes (Dec 3). Use or work with it whenever needed (Becky, Dec 4). I manage it (Becky, Dec 2): on a miss, first ask Becky (chat or Connect) to check for a prompt.
8. SR12-02 (4f8ad3c0), AQL20-01 announcement (18be9fa5), SR13-01 (3f148c0a) on fix branches, not built;
   build and merge Mon Dec 14 13:35-15:20. AQL20-01: no row label (Becky, Dec 10); proof test 728bea6f.
- Simulator plan (Becky, Nov 30): sweep 1 done Dec 8 (iPhone 18 Pro, no bugs); iPad Pro 13 and iPhone Duo done Dec 4, no bugs (Notes.md Dec 4 08:11). Sweep 2 after Swift 6, before TestFlight 8.
  Watch: on the Neo (Becky allows it any time, even her hours), worktree ~/Developer/Swift/BookPlayer-watch.
  Wake-ups are session-only crons in the BookPlayer lead chat (lost if the app quits: re-create from here).

## Open questions for Becky
- dd0bde92: Michael's details wait until Becky and Michael retry Listen Together (she'll say when).

## Constraints
- Pro heavy work: `pro-slot take "BookPlayer lead" "<what>" && <build/test>` (exact name: bookings), never `;`.
- PlayerManager.swift and PlaybackEngine: Becky approves behaviour changes; concurrency-only OK (Nov 29).
- Never commit BuildConfiguration/Debug.xcconfig or Release.xcconfig. Leave the untracked .nova/ alone.
- Simulator: iPhone 18 Pro 7B46F85F, behind ~/.local/bin/pro-slot.

- Dec 13: SR13-01, SR12-02, AQL20-01 tested (0 failures) and merged into develop; in Testing.
- Dec 13: AG batches 2-3 test target fails to build (AG3-01); Anti-Gravity to fix, then I grade.