# context.md - current snapshot

Date: 2026-11-30
Branch: `develop`, pushed Nov 29 at Becky's request; the seven untested fix branches pushed too (Becky).

## Goal
Swift 6 mode for the whole app, iOS 27 ready, same design, Listen Together solid, no data races, files under
700 lines (Becky, Nov 29; plan in Notes.md Nov 29). Meanwhile: TestFlight build 7.

## Last work
- November 30: reviewed Anti-Gravity's swift6/antigravity-refactor (8 commits, local only, untested): faithful
  splits, pbxproj right, 1758 tests kept; clashes with BP-16 and BP-13 (Notes.md Nov 30). SR11-02 fix a57c7d28 on
  fix/sr11-02-refresh-race (stacked on the split); SR11-01 Needs Becky (BP-07 wording).
- November 29: Becky's decisions: Swift 6 migrated in place target by target (reverses Nov 23), concurrency-only
  PlayerManager changes approved, Claude takes Listen Together Swift 6 from Codex (told in chat.md). Start
  Testing project renamed "BookPlayer app - Becky Fork" (same id). No build (Becky's time).
- November 28: Listen Together repeated words on the sharer fixed (precise sharer time, own seek echoes ignored,
  Play uses the command's host time) and "Download This Book First" instead of Listen Together vanishing for a
  book not on the phone (dd0bde92, Michael). Commit 28921549, fast-forwarded into develop.
- November 24: fix/bp-20261112-high and fix/sr6-01-rejoin-other-audio tested; items moved to Testing.

## Test results
- 2026-11-28 develop 28921549 (includes everything merged Nov 25), sim 7B46F85F, no parallel: 1962 tests, 0
  failures; TSan on 6 SharePlay and player classes: 155 clean.
- Command: `xcodebuild build-for-testing`, then `test-without-building -only-testing:BookPlayerTests
  -parallel-testing-enabled NO` on sim 7B46F85F, behind pro-slot.

## Next steps
0. TestFlight 5.22.2 (7): check 1 (Nov 29) no repeated words on the sharer, but Michael (listener) heard nothing.
   Paused (Nov 29): Michael couldn't import his book. Owed: check 2, check 1's pause/play, his Console log.
1. BP-05, -12, -17/-18, -19 merged and pushed Nov 29 (suite 1973/0, TSan clean). Pro slots: Monday Nov 30
   22:00 to 23:50 (take at 22:00, no override; if sim 7B46F85F is booted, tell the resource lead). Run BP-14
   (0b27a597): build, full suite, TSan on SingleFileDownloadServiceTests; then BP-16 (3268debd on
   fix/bp-20261112-16-hardcover-status-order): TSan on Hardcover tests; then BP-11 (1e56ece0 on
   fix/bp-20261112-11-backup-snapshot): TSan on DatabaseBackupTests; then BP-13 (1a2aa8e1 on
   fix/bp-20261112-13-chapter-server-identity); then BP-15 (7f0a41e8 on fix/bp-20261112-15-login-rollback):
   TSan on AccountSignInTests; then BP-22 (6746a15b on fix/bp-20261112-22-share-staging); then the
   SyncService split, then SR11-02 (a57c7d28, on top of it): TSan on SyncListSessionTests and
   LibraryServiceBackupTests. Full suite each. Stop by 23:50, erase, release.
   Wednesday Dec 2 12:05 to 15:20 (Becky, Nov 28): leftovers, then the Swift 6 baseline (item 4).
3. Xcode install of develop on both iPhones when the testing coordinator (local_2c35a663) says Becky is
   ready; then send it the install commit. SR7-01, 07, 09 are queued there.
4. Swift 6 migration (Notes.md Nov 29 plan; this lead owns it): strict-concurrency baseline build (command-line
   override, no project change) on the develop tip in the Wednesday Dec 2 slot; branch swift6/migration once
   the fix branches merge (merging needs Becky's yes), then the splits, then target by target. New tests in
   Swift Testing (Becky, Nov 29; CLAUDE.md).
5. dd0bde92 (TestFlight 7 blocker): Michael's shares fail; needs Console logs ("Listen Together") from
   Michael's phone.
6. Safe Alone P2 queue written (all wait for the Monday slot). Needs Becky: -08, -09, -10, and the
   BP-07 failed-archive message.
7. Split files over 700 lines: SyncService.swift split on refactor/split-sync-service (4f8a80d3, untested;
   build both Kits). Anti-Gravity has split everything else on swift6/antigravity-refactor (untested); redo its
   HardcoverService and LibraryService splits after BP-16 and BP-13 merge.
8. Mark the new Listen Together strings for translation before a release.

## Open questions for Becky
- dd0bde92: Michael's free storage, iOS version and BookPlayer build.
- Merge order: fix branches into develop first, then rebase Anti-Gravity's splits (redo the two that clash)?

## Constraints
- Pro heavy work: `pro-slot take "BookPlayer lead" "<what>" && <build/test>` (exact name: bookings), never `;`.
- PlayerManager.swift and PlaybackEngine: Becky approves behaviour changes; concurrency-only OK (Nov 29).
- Never commit BuildConfiguration/Debug.xcconfig or Release.xcconfig. Leave the untracked .nova/ alone.
- Simulator: iPhone 18 Pro 7B46F85F, behind ~/.local/bin/pro-slot.
