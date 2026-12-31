# Start the development team in VS Code

Open the top folder of this repository in a local VS Code window on your Mac. Use the Codex extension in local mode. If VS Code asks about workspace trust, inspect the files first. The desktop applications work without either coding assistant.

## First message to Codex

> Lead T01 in team mode. Read AGENTS.md and docs/team/TASKS.md. You may download the build dependencies and send the source intended for public release and sanitized build diagnostics to my local Claude Code CLI for Swift testing and focused fixes. Run the other checks yourself, review any patches, independently verify both builds and update docs/team/TASKS.md. Keep my private projects untouched. No microphone use, model download, GitHub push or publication.

This message authorizes project setup downloads and scoped Claude work for T01. The first run can install Python and npm packages and build the apps. Claude Code uses your configured provider and account. A CLI call can consume quota or incur charges. If you prefer to work solo, ask Codex to do T01 without Claude.

## If something is missing

Use **Terminal → Run Task → Narrator · Check this Mac**. You can also run `zsh tools/doctor.zsh`. The doctor checks authentication without displaying credentials or asking the model a question.

- Install the [Codex VS Code extension](https://developers.openai.com/codex/ide/) and sign in. Use the local checkout so the agent can run Mac tools.
- For delegation install the [Claude Code CLI](https://code.claude.com/docs/en/setup). With Homebrew use `brew install --cask claude-code`. Run `claude auth login` if needed. No Claude desktop window or Claude extension is needed. A CLI login and a desktop login can differ.
- Use native Node 24 with npm for the delegation helper, Electron and JS tests. Native building requires Apple command line tools. Install uv or use Python as described in the [README](../../README.md).
- If a CLI works in Terminal but not VS Code, reopen VS Code from the configured shell. Review any local permission prompt. If an account or environment blocks delegation, the native test command still works directly.
- A Git bundle clone initially points origin at the local bundle file. Remove that local remote only when you confirm it is a file. No GitHub remote is required for T01.

## Team commands

| Command | Effect |
| --- | --- |
| `zsh tools/doctor.zsh` | Check installed tools and login status |
| `zsh tools/check.zsh` | Run local model-free checks |
| `zsh tools/native-check.zsh` | Run Swift model tests, compile the app, check the signature and resources |
| `node tools/claude.mjs swift-test` | Delegate that native check and diagnosis |
| `node tools/claude.mjs review "Check cancellation in the Swift worker bridge"` | Request source analysis without Bash or file edits |
| `node tools/claude.mjs swift-fix "Describe an identified Swift issue here"` | Request an isolated edit without Bash |

The delegation commands use the [Claude Code CLI](https://code.claude.com/docs/en/cli-reference) in print mode. Each delegation starts at the current Git commit. Relevant uncommitted edits stop dispatch. Claude may receive project source and diagnostic output. Review your Claude account, user settings, permissions and hooks first. The helper requests restricted built-in tools, blocks MCP tools, omits project settings, and does not request permission bypass. These controls and a worktree do not provide OS-level isolation. Use a trusted checkout. Keep private files out of the repo.

## Reviewing the result

The helper prints a task directory under the ignored `.team/` folder. Inspect report.md, status.log and changes.patch. response.json and stderr.log are for local troubleshooting only. A successful CLI exit is not proof of a successful test. A clean worker checkout is removed. Modified checkouts are retained. The helper never applies a patch or publishes anything.

Codex should compare the recorded base with HEAD, inspect the full patch and status, run `git apply --check` before applying selected changes, then rebuild and retest. A retained worktree can be inspected with `git worktree list`. Preserve the work before cleaning it up. Do not delete the whole .team folder while Git still has linked checkouts there.

The first priority is a passing Mac build for both clients. Voice quality and public release are separate milestones.

## Parallel issue work

Check existing issue comments and worktrees before starting. Post a claim with the scope and branch, then use an isolated checkout for each assignment. Codex reviews the patch and runs independent checks. Record results on the issue and link the PR. Use a separate closing line for each resolved issue, such as `Closes #9`. See [the team rules](../../AGENTS.md) for merge approval and partial fixes.

Keep hands-on test builds in unique folders under `.team/eddie-builds/`. Check the local owner checklist before building or cleaning up. Preserve each linked app until the owner completes the checks or releases the build.

## Optional Antigravity review

With team authorization, run `node tools/agy.mjs review` from a clean, reviewed public-source checkpoint. For work in progress, prepare a separate sanitized snapshot first. Keep prior assessments out of independent review snapshots. The helper uses plan mode in a sandboxed detached worktree. It records the base, prompt, response, diagnostics, status and patch under `.team/`. Inspect those files and reproduce findings before acting. Unexpected edits leave the checkout for inspection. This helper supports review only and neither app requires agy.
