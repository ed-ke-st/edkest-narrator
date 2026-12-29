# Decisions

## Keep both interfaces

EdKest Narrator is the native SwiftUI default. EdKest Studio remains an Electron alternative with complete take history. Both use a shared Qwen3-TTS model wrapper and Python runtime. Their storage and worker protocols differ. See [engine notes](docs/engine.md).

## Passage voices

Both apps use a project default and optional overrides keyed by normalized passage text and occurrence within a chapter. After edits, the workers compare the previous and current passage lists. One-to-one replacements retain the speaker and start a fresh take. Unchanged passages retain their assignments and readings. Ambiguous splits or merges can require a new choice.

## Separate private projects from public development

Never install a development checkout on top of a personal project. Reference recordings, scripts, models, audio, generated projects and assistant reports stay out of version control. The original source is MIT licensed. Third-party components have their own terms.

## Keep assistant integration optional

Codex leads when requested and reviews changes. Claude Code handles scoped native tasks in a detached worktree. A separate checkout keeps simultaneous edits apart. The assistant workflow is a contributor convenience. Neither product depends on agent accounts or credentials.
