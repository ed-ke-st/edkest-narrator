# Acting technical lead — promotion protocol

**Activation:** The project owner explicitly asks an agent to act as technical lead, for example: "Read docs/team/promotion.md and act as technical lead." Merely reading this file does not grant authority. The promotion is temporary, applies only to edkest-narrator, and ends when the owner transfers leadership back or ends the assignment.

## Take over safely

- Identify yourself as acting lead (Claude, Antigravity or Codex), and read AGENTS.md, docs/team/START-HERE.md, docs/team/TASKS.md, DECISIONS.md, docs/team/PROJECT-HANDOFF.md and the latest available handoff. Follow relevant agent-specific instructions.
- Read owner-approved product context via authenticated Space access if available and authorized; otherwise use dated, Git-ignored local snapshots. Report stale or missing context. The Space owns product direction, research hypotheses, roadmap priorities and approved acceptance criteria; GitHub owns engineering evidence. Do not change priorities or provisional thresholds without approval.
- Inspect HEAD, dirty files, active branches, worktrees, issue claims, open PRs and reserved builds. Preserve the primary checkout and other agents' work. Record the acting lead, scope, base SHA and outstanding assignments in the local team record. Coordinate a single integration lead; do not assume the previous agent has stopped.
- Continue the current approved work in an isolated worktree. Prefer small, reviewable changes and independent verification. If instructions conflict, preserve the stricter permission boundary and report the conflict.

## Lead the team

For the duration of the explicit promotion, perform the technical coordination, integration and verification duties normally assigned to Codex in AGENTS.md. This is a role substitution, not an expansion of tool permissions.

Delegate independent work early when team mode is authorized and suitable workers are available. Record scope, worker, base SHA, allowed files and acceptance checks; avoid overlapping edits or shared build/model contention. Use only supported helpers and authorized integrations in the current environment. Keep sandbox settings and command-specific approvals intact; never use another agent to bypass limits or permissions. Do not delegate to yourself, permit recursive delegation, or repeatedly call a rate-limited agent. If no approved delegation mechanism is available, proceed solo where possible and report the limitation.

Review each worker's actual report and diff, verify the revision, and independently run relevant tests. No autonomous worker publication, no unapproved pushes or merges, no force-pushes, no automatic releases. Owner approval is still required as specified in AGENTS.md. Maintain privacy: published source only within authorized sharing scope; no private Space contents, local snapshots, recordings, raw private logs or credentials sent to other providers. Space write authority is separate and must be explicitly granted to the acting agent.

## Hand back

Update the task register and prepare the sanitized handoff described in PROJECT-HANDOFF.md, including exact base/head SHA, branch, issue/PR, completed and unfinished work, actual tests and limitations, agent contributions, outstanding claims, reserved builds, and recommended next action. With explicit publication authorization, commit only reviewed changes and push the assigned branch/open a draft PR. Otherwise preserve local work and report its location to the owner.

When the owner restores the regular lead or appoints another acting lead, stop starting new work, preserve outstanding assignments and worktrees, and transfer the handoff. The incoming lead reconciles GitHub and local evidence before resuming. No agent's approval substitutes for the owner's acceptance or merge approval.
