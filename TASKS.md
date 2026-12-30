# Current work

## T01 · Validate both clients on this Mac

### Local verification · 2026-12-29

Started on clean main at f5e54ef16614412b287a5f16c6f29da1cd492286. Both apps rebuilt with the setup fix below. Used temporary homes for the runtimes and offline model access during testing.

- [x] Git status, log and doctor confirmed Apple silicon, macOS 27.0.1, Xcode tools, Swift 6.4.4, SDK 27.3, Git 2.54.0, arm64 Node 24.23.0 and npm 11.21.3. SwiftUI uses Xcode tools. Studio also needs Node and npm. Both use arm64 Python 3.12.7 here. Default Python is 3.14.6 and uv is absent.
- [x] Attempted one Claude Code 2.1.355 swift-test. Authentication reported logged out. The helper stopped before creating a worktree or sending source. Ran native checks locally.
- [x] Engine setup initially hit DNS restrictions. With network access, pip 24.2 failed on the dependency marker `music`. Upgraded pip to 26.3.1 and added the upgrade to the pip setup branch. Installed MLX Audio 0.6.13, MLX 0.33.0, NumPy 2.6.0 and imageio-ffmpeg 0.8.2. The bundled setup passed in a fresh runtime.
- [x] `zsh tools/check.zsh` passed twice with synthetic signals and a stand-in model. Covered JS, CLI, both workers, caching, exports and mocked team tooling.
- [x] SwiftUI Narrator passed `zsh tools/native-check.zsh` before and after the fix with normal Xcode execution. The restricted sandbox blocked icon packaging and Swift macros. Native smoke tests, plist, microphone description, executable, strict signature and resource comparisons passed. The separate workflow signature check and `tests/test_native.py` passed.
- [x] Electron Studio 45.8.2 passed `EDKEST_NO_OPEN=1 zsh Install.command electron`, deep signature verification, byte comparisons of both bundled Python files and `tests/test_render.py`. All 53 resolved lockfile URLs use the public npm registry. The lockfile is uncommitted.
- [x] After login, Claude ran the native checks on a separate clean copy of the same revision because the working tree contained the pip fix. Reviewed the report, verified the base and confirmed empty status and patch. The helper removed its worktree. Claude reported a pass and proposed no changes.
- The owner reports both apps work well, with occasional gasp-like sounds. The source of those sounds is undetermined.
- [ ] Run interactive launch and first-use checks for both apps. Keep microphone, real speech, model downloads and clean-account checks for T02.

## T02 · Evaluate actual speech with the owner

- [x] Tested both workers offline with the cached pinned Qwen model and original scripts. Used macOS Samantha and Milena synthetic references in isolated storage. Both languages produced two-chapter WAV and MP3 exports with nonzero audio and peaks below full scale. Studio also produced individual chapter WAVs.
- [x] Native cancellation preserved the first passage on resume. Retakes changed only the selected passage in both languages. Studio rejected a concurrent job. SIGTERM left an unfinished folder, so the worker now unwinds its temporary directory on stop. Verified cleanup and cache reuse on retry with the packaged worker.
- [x] Rebuilt both apps and reran portable and native checks. An initial direct Studio test wrote bytecode into the signed bundle. Removed that test output and repeated with bytecode disabled as in the app. Both signatures and bundled worker checks passed.
- [ ] Listen for gasps and compare the same script across takes and reference samples. Verify with a clean macOS account. Keep recordings out of Git and assistant contexts.
- [ ] Verify keyboard navigation, microphone denial and recovery, relaunch after moving the apps, and first-run troubleshooting. Check memory use on a long chapter.

## T04 · Singing aligned to uploaded music

- [ ] Prototype singing from supplied lyrics against an uploaded backing track. Establish how the user supplies or corrects the vocal melody, timing and phrasing. Test pitch and beat alignment, lyric intelligibility and the exported mix with original or authorized material.
- [ ] Evaluate a singing engine alongside the existing narration workflow. Test preview, retakes and export in both clients.

## T05 · Assign voices to passages

- [x] Added default and per-passage voices for narration in both apps. Repeated lines can use different speakers. Native overrides have their own takes. Assignments follow matching text and occurrence within each chapter.
- [x] Both apps rebuilt and passed signature and resource verification. Portable checks and Swift model tests covered old projects, assignment persistence, repeated lines, preview, export, retakes and cache reuse. Both workers exported a mixed-voice line pair with the offline model. Studio's renderer saved, reopened and generated the assigned chapter in an isolated profile.
- [x] The owner tested the native passage voice picker and confirmed it works as expected.
- [x] Rewriting an assigned passage preserves the speaker in both clients. Tested repeated lines, insertion before a passage, generation and export with the rewritten text, and reuse of the unchanged passage. Rebuilt and verified both apps.
- [ ] Evaluate speaker transitions by ear and check ambiguous splits and merges.
- [x] Both apps support a default singer and per-phrase overrides in Singing.

## T03 · Prepare the release

- [ ] Work through [the release checklist](docs/release.md). Separate source readiness from a signed standalone download. Ask the owner before publishing.

## Team integration · 2026-12-30

Integrated the native clip, lyric targeting and guided recording fixes, Studio parity and bulk clip management, tracked beats, automatic melody and native humming on the #9 base. Both clients pass the tracked timeline to composition and preview. Automatic variations preserve hand-edited pitches outside the suggested range. Portable tests passed, including synthetic drift, harmony, clip handling and mocked team checks.

Pending hands-on checks include actual microphone timing and cancellation, phone recording import, VoiceOver selection, listening to guide and harmony results, and reopening an older song after tempo correction. Remaining work includes downbeat recognition, line-local lyric alignment, tracker comparison (#12) and vocal separation (#14).

## Integration review follow-up

Fixed phone import cleanup on cancellation and failed saves, visible-range selection in Studio and Space handling for focused clip selectors in Narrator. Humming now accounts for the beat offset and backing gain. Melody detection retains unrelated song edits and reports timing changes during analysis.

The portable suite, native smoke tests, both packages and local signatures passed. Simulated phone cancellation, failed metadata saves and collapsed-group selection passed. Two Swift audio scheduling warnings remain. Check device changes, microphone timing, keyboard focus and real phone import on the test builds.
