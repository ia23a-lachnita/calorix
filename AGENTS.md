# Calorix — Agent Contract

This file is the single operating contract for every coding agent in this repository (Codex, Claude Code, Gemini, or others). `CLAUDE.md` and `GEMINI.md` point here and only add host-specific notes; do not duplicate rules across files. If another instruction conflicts with this contract, this contract wins unless the user overrides it in conversation.

## 1. Project

Calorix is a Flutter/Dart/Firebase app for camera-first AI calorie and macro tracking.

Core flow: open app → Scan screen is ready → capture food in under 5 seconds → cloud processing → push notification → Today/detail shows estimated calories, macros, detected foods, and confidence.

Source-of-truth order (read the relevant one before changing behavior, UI, data, cloud logic, or tooling):

1. `requirements.md`
2. `docs/design-handoff/placeholder-app/README.md`
3. `.claude/design.md`
4. `.claude/tools.md`

**First, read `docs/UI_REVIEW_AND_HANDOVER_2026-11-14.md`.** Active work lives in git worktrees under
`~/.local/share/calorix-*` (listed there), not in this checkout, and the AGENTS.md §3 worker routes were
verified broken on 2026-11-14. Shared habits and UI rubric: `/home/agent-runner/projects/_ui-review/`.

At the start of every session, read `docs/implementation-status.md` before
acting, then verify the recorded branch/HEAD with `git status` and
`git log -1 --oneline`. Read `.claude/tools.md` before any build, device,
runtime, or UI-diff operation. The top fresh-session handoff in the status file
supersedes contradictory historical entries below it.

## 2. Non-Negotiables

- Use FVM for all Flutter/Dart commands (`fvm flutter …`, `fvm dart …`). Plain `flutter`/`dart` only to diagnose global SDK setup.
- Deploying Ravlo functions and testing on the Samsung have the owner's standing approval (2026-12-12): nobody else uses the backend. Verify project, tests and security review first, and check that no other session is using the phone. Deleting cloud resources or changing production data still needs explicit confirmation.
- Do not commit secrets, service-account files, or generated dependency folders.
- Commit messages: plain imperative English. A pre-commit hook **rejects** commits containing `AI`, `Bot`, `Claude`, `Gemini`, `Generated`, `Automated`, `Sonnet`, `Anthropic`, `noreply@anthropic.com`, or any `Co-Authored-By:` trailer. Never bypass the hook with `--no-verify`; strip the offending token and recommit.
- Work fully autonomously within this contract: pick and use tools without asking permission for reversible, in-scope actions. Ask only before destructive/irreversible actions (deploys, data mutation, cloud deletes) or genuine scope changes.

## 3. Agent Toolset Scope

### Delegation Policy

The host model orchestrates: it reads requirements, plans, reviews every diff, verifies, commits, pushes and reports.
Code writing goes to a worker, in this order (owner's instructions, 2026-12-22):

1. **SubQ Savant**, newest version the key lists (`subq-savant-1.5` on 2026-12-22). It runs through the Codex tool with the
   `subq` profile (`~/.codex/subq.config.toml`) and is billed to `SUBQ_API_KEY`, not to ChatGPT usage. The key is set only in
   interactive shells and is not exported. Never print it. Inputs may be kept for 60 days: send no user data or secrets.
2. **Codex** `gpt-6-luna`, or `gpt-6.1-terra` for work that needs looking at screens. Sparingly: it shares the owner's ChatGPT
   usage. Always leave at least 30% of both the 5-hour and the weekly window (`rate_limits` in the newest
   `~/.codex/sessions` file). Never use the top Codex model for this.
3. **OpenCode** only if the owner says so, or the tmux session `work-o` is idle and was not used that day
   (`tmux ls -F '#{session_name} #{t:session_activity}'`).

```
F=$(readlink -f <flutter root from `fvm flutter --version --machine`>)
bash -ic 'export SUBQ_API_KEY; codex exec -p subq -s workspace-write -c sandbox_workspace_write.network_access=true \
  --add-dir "'$F'" --add-dir ~/.pub-cache --add-dir ~/.dart-tool --add-dir ~/.config/flutter \
  -C <worktree> -o <report file> - < <brief file>'
```

For Codex itself, replace `-p subq` with `-m gpt-6-luna -c model_reasoning_effort=high`. Without network access Flutter tests
cannot open their local socket. Give each worker a clean worktree, a brief with the files in scope and the exact checks to
run, and say that nobody can answer questions. Read the diff and the tests, and run them yourself: workers have reported
untested code. The Pi has 4 cores and 8 GB, so run at most two jobs that compile Flutter at once.

If no worker is available or one fails within a reasonable bound, the host may edit directly. Note the failure in
`docs/implementation-status.md`. The older grok and qwen routes were unusable on 2026-12-15. Workers never commit, push,
deploy or use the phone.

| Capability | Editing workers | Main host / read-only agents |
|---|---|---|
| File edits | Codex worker route above | Plans, docs, small fixes, and the fallback above |
| Search | Read-only agents may search | `Grep`, `Glob`, `shell_command` (rg), MCP search |
| Shell | Checks named in the brief | `Bash` / `PowerShell` / `shell_command` |
| Subagents | N/A | `Agent` tool + agent dirs |
| External review | `mcp__antigravity-mcp__ask-ai` | `mcp__antigravity-mcp__ask-ai` |
| UI parity | `ui-diff` MCP server tools | `ui-diff` MCP server tools |

- Google MCP connectors (`firebase`, `gcloud`) are **disabled by default** in this repo's Claude, Codex, and Gemini configs. Do not silently re-enable them. If a task genuinely needs Firebase/GCP tooling, state that and let the user enable the connector for the session; CLI fallbacks (`firebase`, `gcloud` commands) still require the safety gates in section 6.
- Detailed tool/MCP policy, physical-device setup, and the ui-diff workflow live in `.claude/tools.md`.
- The only default local Android target is the USB-connected Samsung `SM-G780G`, Android `13`, serial `R58R61161NA`. Use `/home/agent-runner/.local/bin/phone-adb` for every device operation; it pins that serial. Never use plain `adb` or implicit device selection. Cuttlefish, `android-vm`, ReDroid, desktop AVDs, and local emulators are retired and must not be started or troubleshot unless the user explicitly changes this policy. GitHub x86_64 emulator CI remains an independent gate, not the default local target.

## 4. External Review Contract (Antigravity MCP)

- Do not use the deprecated Gemini CLI or the `agy` CLI for reviews. Use the Antigravity MCP `ask-ai` tool with `approvalMode: "yolo"`, and a persistent `conversationId` per work stream. Model: `gemini-4-neon` with `effort: "medium"`; if it is rejected, call `list-models` and take the strongest listed Gemini. Attach the files with `@path` and tell it not to explore: open-ended reviews hit the tool's five-minute limit (2026-12-22). If one route fails before review, try the next in order and record the exact error.
- Every review prompt must explicitly say: **Do not edit files, do not run write commands, and do not mutate the repository; only inspect, reason, debug, review, and propose changes for the main agent to apply.**
- A review is green only when the response explicitly reports `AGREEMENT_STATUS: agree` and `MUST_FIX: none`. Apply must-fix feedback and continue the same conversation until green.
- Required review gates:
  - Before implementation: multi-file features, architecture changes, Firebase/security/rules changes, data-model changes.
  - After implementation: any non-trivial diff (multi-file, behavior-changing, security-touching, or UI-parity-affecting).
  - Trivial single-file edits may skip the pre-review but record why.
- If the MCP tool or model is unavailable, record the exact error; do not substitute a CLI review or count an empty/noisy response as green. Check `git status` after review calls; reviewer responses have previously contained wrapper noise and unexpected mutations.
- Consultation is also mandatory, independent of the diff-based gates above, before the main agent presents any consequential recommendation or second opinion covering architecture, UX behavior, security/Firebase, production readiness, provider/model choice, research synthesis, or a nontrivial debugging conclusion with tradeoffs.
- Consultation is mandatory whenever the user explicitly asks for a second opinion, external/research validation, or which nontrivial approach to take.
- Exempt from this consultation gate: routine factual answers, command-output summaries, progress/status reports, and trivial typo/style choices.
- This consultation gate is additive; it does not replace the pre-implementation and post-implementation review gates above.
- Scope each persistent `conversationId` to one feature, bug, research question, or review workstream; start a new `conversationId` once the subject changes materially or the conversation becomes stale/unbounded.
- On MCP timeout/failure, follow the model routing order above and record the exact errors. If every route fails, label the recommendation as not externally reviewed and do not make production-readiness or security approval claims from it; never count a failed, empty, or noisy response as agreement.

## 5. Product Rules

- Default landing screen is Scan.
- Bottom nav order is Today · History · Scan · Goals · AI.
- Scan is centered, larger, FAB-style, with blue→cyan→green gradient ring.
- No pure `#FFFFFF` or `#000000` UI tokens.
- Protein is blue `#3A5BFF`; carbs cyan `#19D3D9`; fat green `#1FCC74`.
- Food logging must be possible in under 5 seconds on the happy path.
- Processing happens in the cloud; the user can close the app; a push notification returns them to results.
- Low-confidence scans are amber and easy to correct.
- All food entries, meals, daily logs, goals, macro targets, and weight logs support CRUD; manual editing must not dominate the scan-first flow.
- Firebase Auth only; no custom auth.

## 6. Work Contract

- Plan before multi-file or architecture changes; keep diffs small and focused; inspect files before editing.
- Within the already approved roadmap, continue reviewed plans without requesting another user approval. The user's standing 2026-10-28 instruction overrides older plan/skill approval pauses; required Antigravity pre-implementation and post-implementation review gates remain in force. Genuine scope changes and destructive actions still require their applicable authorization.
- Test-first for logic changes and bug fixes; add or update tests with the change.
- For UI changes, compare against the dark/light mockups and `.claude/design.md`, and verify with the `ui-diff` MCP pipeline or runtime screenshots (see `.claude/tools.md`).
- Firebase/GCP safety gates before any write/deploy: confirm active project/environment, read current Firestore/Storage rules first, run emulator/local tests where applicable, run a security review for auth/rules/user-data changes, and get explicit confirmation for destructive operations or deploys.
- Keep large logs, search results, and command output out of the main conversation; summarize instead.

### CI Cadence

- Routine `Verify` runs on every push and every pull request to `main`.
- An intermediate test APK build (`android-test-apk.yml`) is required after every meaningful user-visible stage, before any device, UI-diff, or completion validation claim.
- Signed release builds (`android-build.yml`) are restricted to release-candidate or tagged builds only.

## 7. Definition of Done

A task is done only when:

1. The implementation matches `requirements.md`, the design-handoff README, and `.claude/design.md`.
2. `fvm flutter analyze` passes, or failures are documented with a specific reason.
3. Relevant unit/widget/integration tests pass, or missing tests are explained.
4. UI changes have at least one runtime/visual verification path (ui-diff run or runtime screenshot).
5. Firebase/security changes include environment/rules verification and no leaked secrets.
6. The Antigravity MCP review gate (section 4) is green for non-trivial diffs.
7. Externally generated code (Codex/Gemini) has been inspected before acceptance, never merged blindly.
