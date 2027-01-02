# Product context and session handoff

The owner may maintain a separate project knowledge workspace. It owns product direction, approved priorities and proposed acceptance criteria. GitHub remains the authority for source, issues, PRs, technical decisions and reproducible engineering evidence. Do not assume a workspace URL grants access.

## Session start

1. Read AGENTS.md, docs/team/TASKS.md, DECISIONS.md, relevant issues/PRs, and inspect current branch, dirty files, claims and reserved builds.
2. Ask the owner for a current context snapshot only if needed. If provided, store it in a local ignored directory (e.g. .team/space/; verify with git check-ignore before writing). Optional filenames: PROJECT-CONTEXT.md, CURRENT-CYCLE.md, QUALITY-GATES.md. Include source date, revision and owner approval state. Do not treat stale snapshots as current or override explicit owner instructions.
3. Reconcile context against current source/PRs and existing assignments before implementation. Report discrepancies rather than duplicating tasks. Preserve all existing agent permission, worktree and verification rules.

## Session end

Prepare a sanitized Markdown handoff for the owner to paste into the project workspace. Store locally under the ignored directory if requested. No automatic external writes or transfers. If an authenticated integration is explicitly authorized, verify permissions and use only the intended destination.

```markdown
# Engineering handoff — YYYY-MM-DD
- Base / head SHA, branch, issue / PR links:
- Approved scope and outcome:
- Changes (implemented vs proposed):
- Tests: exact commands, results, environment, SHA:
- Audio evidence: synthetic / actual inference / human listening; metrics and limitations:
- Agent assignments: scope, outcome, independent verification:
- Outstanding local changes / unresolved blockers (sanitized):
- Product decisions or owner acceptance needed:
- Recommended next task and dependencies:
```

Record actual results, not planned ones. No raw private audio, scripts, personal paths, credentials, private workspace links or local checklists in the public repository or remote agent prompts. Never infer audio quality from successful builds. A handoff is not merge approval. Keep the primary checkout and other agents' worktrees intact.
