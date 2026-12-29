# Current work

## T01 · Validate both clients on this Mac

Start here. The incoming bundle was tested with synthetic signals on Linux. No macOS build, live Claude exchange, microphone test or real MLX reading has been verified by the bundle author.

- [ ] Codex checks `git status -sb`, `git log -1 --oneline` and `zsh tools/doctor.zsh`. Confirm Apple silicon and macOS 14+, command line tools, a native Node 24+, npm, uv or Python 3.11–3.13, and Claude Code authentication. Distinguish prerequisites for each client.
- [ ] With team mode authorized, dispatch one `node tools/claude.mjs swift-test` from the clean checkout. Ask for the exact first failure and a minimal correction. If unavailable, handle the native work directly. No microphone or model download is needed.
- [ ] Codex prepares the runtime with `zsh engine/setup.zsh` and runs `zsh tools/check.zsh`. Run `EDKEST_NO_OPEN=1 zsh Install.command electron`. Verify the app signature and bundled worker files using the commands in .github/workflows/checks.yml. Check the generated npm lockfile for private URLs before considering a commit.
- [ ] Independently run `zsh tools/native-check.zsh` in the main checkout. Address reproducible blockers and retest. Use a focused swift-fix assignment if useful. Inspect patches before applying them. Do not suppress failing assertions or broaden tool permissions to get a pass.
- [ ] Record the git revision, relevant software versions, each command result and outstanding manual checks here. Keep raw transcripts and paths private. Summarize the two builds separately. No push or release.

## T02 · Evaluate actual speech with the owner

- [ ] With permission, use a short original sample, compare a new English and Russian sentence, then check retakes, a two-chapter export, cancellation and offline generation. Verify in a clean macOS account as well. Keep recordings out of Git and assistant contexts.
- [ ] Verify keyboard navigation, microphone denial and recovery, relaunch after moving the apps, and first-run troubleshooting. Check memory use on a long chapter.

## T03 · Prepare the release

- [ ] Work through [the release checklist](docs/release.md). Separate source readiness from a signed standalone download. Ask the owner before publishing.
