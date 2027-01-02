# Product context and session handoff

The owner's ChatGPT Space is authoritative for product direction, research hypotheses, roadmap priorities and owner-approved acceptance criteria. GitHub is authoritative for implementation, technical decisions, issues, PRs and engineering evidence. Label proposed thresholds as provisional until the owner approves them.

## Session start

1. Read AGENTS.md, docs/team/TASKS.md, DECISIONS.md, relevant issues/PRs, and inspect current branch, dirty files, claims and reserved builds.
2. Read relevant Pages through a supported authenticated integration at the start of substantial sessions. Verify the Space and Page identities. Maintain dated local snapshots under `.team/space/` after checking each path with `git check-ignore`. Record source date, revision and approval state. If access fails, use the latest snapshot, disclose its age and ask the owner about material gaps. Follow explicit owner instructions.
3. Reconcile context against current source/PRs and existing assignments before implementation. Report discrepancies rather than duplicating tasks. Preserve all existing agent permission, worktree and verification rules.

## Session end

Prepare a sanitized Markdown handoff for the owner. For authorized Page maintenance, verify the destination and current revision, use guarded edits, preserve human contributions and verify the result. Respect the owner's scope, append-only rules and scheduled updates. Propose changes outside that scope for approval. Space access grants no delegation rights.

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
