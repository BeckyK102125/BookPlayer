# context.md - current snapshot

Date: 2026-12-07 00:10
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
- November 30: graded Anti-Gravity's refactor (Review.md AG1-01..06); Collaboration.md set up; it agreed,
  fixed AG1-02/-04/-05 on swift6/antigravity-refactor (pass-through setters still to improve).
- November 29: Swift 6 in place target by target; concurrency-only PlayerManager changes OK (Notes.md Nov 29).

## Test results
- 2026-12-02 fix/sr12-01 17dd75df (tree = develop 014bfac7 code), sim 7B46F85F (iOS 27.2), no parallel:
  1998 tests, 0 failures. TSan AccountSignInTests: 6 of 8 run, 0 warnings; the 2 that sign out stop on
  upstream race cd98ee9b.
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
6. Build fix/aql20-download-folder 0a343f1f (Neo, Dec 7: AQL20-02/-03, unbuilt). Needs Becky: -08, -09, -10,
   AQL20-01, the BP-07 failed-archive message (and SR11-01). Mark new Listen Together strings for translation before a release.
7. Splits: fa756138 tested Dec 2 (1998/0); 08d83d7f Dec 7 (waitUntil fix + AQL18-01): builds, 1998/0. Splits done. Step 3 batch 1 (ArtworkService, PreferencesSyncService strict warnings) due Tue 12:00, its Tue 12:05 slot builds it. Was: b16f456e (its split
   02ed3b9d, PlayerManager.swift:477 Float); fix due Mon Dec 7 15:00, I build it next free agent time. Hourly check now wakes it (Notes.md Dec 2 22:10).
   Git outside its sandbox: Becky yes (Dec 3). Use or work with it whenever needed (Becky, Dec 4). I manage it (Becky, Dec 2): on a miss, first ask Becky (chat or Connect) to check for a prompt.
- Simulator plan (Becky, Nov 30): sweep 1 on develop: Tue Dec 8 22:00-23:50 iPhone 18 Pro (moved from Dec 3) (release check, UI
  tests, flows); iPad Pro 13 and iPhone Duo done Dec 4, no bugs (Notes.md Dec 4 08:11). Sweep 2 after Swift 6, before TestFlight 8.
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
