# Contributing to EdKest Narrator

Check [open issues](https://github.com/ed-ke-st/edkest-narrator/issues) before starting. If someone is working on the same files, coordinate in the issue. For a bug, include the app, source revision, macOS version, steps, expected result and actual result. Use invented text and describe audio problems in words. Follow the [security policy](SECURITY.md) for vulnerabilities.

## Development

Use the [Mac setup instructions](README.md#quick-start-on-a-mac). Prioritize SwiftUI Narrator. Studio feature work and hands-on testing are paused. Keep both clients compatible with the shared engine.

Work on a separate branch. Keep changes focused and add a regression check when an existing test misses the problem. Keep recordings, scripts, project data, credentials, personal paths and raw logs out of commits, issues and pull requests.

Run `python3 tools/check-docs.py` and `zsh tools/check.zsh`. For native changes, run `zsh tools/native-check.zsh` on an Apple silicon Mac. For shared engine changes, also rebuild Studio with `EDKEST_NO_OPEN=1 zsh Install.command electron`. See [the project instructions](AGENTS.md) for the pre-push hook and build reservations.

## Pull requests

Describe the change, checks and remaining gaps. Compare the README with the new behavior and update affected instructions. Add a short user-facing entry under Unreleased in the [changelog](CHANGELOG.md). Explain when a documentation update is unnecessary.

For each issue the PR fully resolves, put `Closes #123` on its own line in the description, using the actual issue number. GitHub closes linked issues when the PR merges into the default branch. Use `Refs #123` for partial work. Verify the links before merging and the issue states afterward.

Follow the [code of conduct](CODE_OF_CONDUCT.md). The maintainer reviews the exact revision before merging.
