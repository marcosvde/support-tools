# EssilorLuxottica Support Tools engineering guidance

This repository contains independent Windows administrative-support modules. Read the nearest `AGENTS.md` before changing a module; the closest applicable instruction file wins when it adds stricter requirements.

## Durable rules

- Inspect the actual implementation and its local conventions before making a change. Preserve existing behaviour unless the requested change expressly includes it.
- Keep changes bounded to the requested module. Do not perform unrelated cleanup or broad refactors merely for theoretical consistency.
- Use the least privilege needed. Clearly distinguish read-only operations from privileged operations and never bypass security controls, permissions, policy, ACLs, execution controls, or audit boundaries.
- Never put passwords, tokens, connection strings, private keys, or other secrets in source, test fixtures, logs, or documentation. Do not persist privileged credentials unless a project contract explicitly authorizes it.
- Windows PowerShell code must remain compatible with 64-bit Windows PowerShell 5.1 unless the module explicitly declares another supported runtime. Avoid PS7-only syntax and APIs.
- Keep code-facing strings and comments in English. Prefer small reusable functions to copy/paste, but do not refactor legacy tools outside the active scope.
- Test the changed behavior and relevant failure paths before declaring work complete. Record assumptions, environment limitations, and unresolved security boundaries.
- Do not perform remote Git operations, stage, commit, merge, push, open PRs, install dependencies, modify security policy, or create an external operational side effect without explicit user authorization.

## Harness boundary

`.codex/agents/` contains narrow review-role briefs. `.agents/skills/` contains repeatable workflows. A reviewer role is not duplicated as a skill unless a stable, repeatable process needs to be invoked independently.

## Compute decisions

Use `.agents/skills/model-effort-routing/SKILL.md` for meaningful milestones and delegated work. Record compact decisions in the active project's master plan; optimize for quality first and minimum sufficient compute second.
