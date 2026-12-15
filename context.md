# BookPlayer: where things stand

Updated Tuesday December 15, 2026, 9:00 AM, by the BookPlayer lead on the Pro.

## What we're working toward
The whole app in Swift 6 mode with no data races, ready for iOS 27, looking the same as now, with Listen
Together working well and every file under 700 lines. Anti-Gravity does the Swift 6 work in batches; I test
and grade each batch. Alongside that, TestFlight builds let Becky and Michael try Listen Together.

## Done recently
- Today: "Last place together" (a shared book opens where the group last stopped) and the fix for server
  names in downloads were tested (all 2,015 unit tests passed), merged into develop and pushed to GitHub.
  Both are in Testing in Start Testing.
- December 13: TestFlight 5.22.2 build 8 went to the Listen Together group.
- December 13: Anti-Gravity's Swift 6 batches 2 and 3 were tested; batch 1 got an A on December 8.

## Coming up
- Tuesday 12:55 PM: TestFlight build 9, with "Last place together" added to What to Test.
- Tuesday 3:30 PM (Becky said yes): test Anti-Gravity's Swift 6 batch 4, grade it and tell Anti-Gravity.
  If it passes, Project Lead frees Thursday's 9:10 AM fallback.
- Becky and Michael test Listen Together together when they have time. Build 8's four checks are on hold
  until then, with the Test Coordinator; the last-place check joins them in build 9.
- Michael's shares failing is the main Listen Together bug. It needs his phone's Console log.
- After Swift 6: a second simulator sweep (iPhone, iPad, iPhone Duo) before the next TestFlight.
- Before a release: mark the new Listen Together strings for translation.
- SR15-01: VoiceOver now says where a share starts when it jumps to the last place together. Written
  on a branch today, tested after build 9; Becky approved the wording, so it merges if the tests pass.

## Waiting on Becky
- Testing Listen Together with Michael, and the items marked Needs Becky in Start Testing.
- Behaviour changes to the player need her yes; concurrency-only changes don't.

## Rules for this project
- Anti-Gravity's sandbox stays on (Becky, Dec 13), so I run its builds and tests for it.
- Never commit Debug.xcconfig or Release.xcconfig. Leave the .nova folder alone.
- The Watch work happens on the Neo, which Becky allows at any time.

## For agents
- Repo ~/Developer/Swift/BookPlayer, branch develop (pushed f309d174..74492304 Dec 14 15:25; later
  commits local). Anti-Gravity: branch swift6/antigravity-splits, worktree ~/Developer/Swift/BookPlayer-antigravity,
  talk through Collaboration.md, grades in Review.md (rules AG1). Batch 4 head 0ca55ad3 on fe5eab70.
- Swift 6 baseline Dec 2: 1547 strict warnings (Kit 245, app 329, tests 634); 86 Shared/ warnings before batch 4.
- Pro work: `~/.local/bin/pro-slot run "BookPlayer lead" "<what>" -- <command>`; in Becky's time only with
  her words in PRO_SLOT_BECKY_SAID. Simulator iPhone 18 Pro 7B46F85F; shut down and erase after use.
- Tests: `xcodebuild build-for-testing -project BookPlayer.xcodeproj -scheme BookPlayer -testPlan "Unit Tests"`,
  then `test-without-building -only-testing:BookPlayerTests -parallel-testing-enabled NO`; TSan adds
  `-enableThreadSanitizer YES` (known DirectoryWatcher race only). Last: d2608245 2015/0 (Dec 14).
- Start Testing items: last place af0d15e8, SR14-01 d977f69b, Michael's shares dd0bde92, SyncService race
  cd98ee9b (for Anti-Gravity). TestFlight: asc app 6821522462, group db4ec671; recipe in Notes.md Dec 13.
- Reminders are session-only crons in this chat (build 9 + SR15-01 tests Tue 12:56, batch 4 Tue 15:31); SR15-01 is 8145331d, branch fix/sr15-01-start-place-announcement 583b8f0f; re-create if lost.
- Test Coordinator local_2c35a663; Project Lead local_311e737a (replaces the resource lead).
