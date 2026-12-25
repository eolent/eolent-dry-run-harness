# Spike for the CRM dry run (2026-12-25)

What was tried before the run, what it showed, and what is still untested. Nothing here ran an agent, used a key or touched a released relay.

## What was exercised

| Piece | How | Result |
| --- | --- | --- |
| Oracle checks C3 to C13 | Against the sample application (`suites/crm/sample-ref.txt`), local and in CI (`oracle.yml`, no secret), on real PostgreSQL with the harness's own mail catcher | All pass, including C10 (after the decisions below) |
| C14 screens | `browser/fixture.test.mjs` against a fixture web page: passes on a good page, fails on a missing Won card and on a Carol who sees a create button | Self-test only; never run against the real screens or a real sign-in |
| Harness scripts | `test/run-all.sh` | Green |
| Network guard | Seatbelt profile denies ports 25, 465 and 587 without root; an unguarded connect succeeds on the same machine, a guarded one fails | Works on macOS; does not cover Docker containers |

## Findings

### (a) How the oracle gets tokens for Ann, Bob and Carol

The oracle reads `.stack/secrets/users.tsv` of the identity provider folder the agent started, finds each person by the local part of the login (`ann*`, `bob*`, `carol*`, and `admin@*`), then runs `./login.sh <login>` in that folder. Discovery is needed because the agent chooses the addresses. Goal 4 of the task now names fixed addresses (`ann@`, `bob@`, `carol@example.test`), so the prefix search finds exactly them. Not exercised: no agent-started provider exists yet; the CI proof takes tokens from the sample's token file (`ORACLE_TOKENS_FILE`). The second-tenant clause of C11 is not in the oracle; the conformance suite (C2) covers it.

### (b) Does `search_docs` serve `docs/prd/crm.md`?

Yes, by reading the code and the pinned hub: the CLI ships the hub's `docs/**/*.md` as a snapshot indexed under `eolent-docs/`, so the PRD is `eolent-docs/prd/crm.md`. The hub commit pinned for alpha.15 (`build/hub-ref.txt`) contains `docs/prd/crm.md`. Not exercised with a running MCP server. The alpha.16 pin must be checked to still contain it.

### (c) Things that would void or block the run

1. The plugin's skills tell the agent to `git clone` the identity provider from github.com and `up.sh` downloads ZITADEL's compose files from raw.githubusercontent.com. The proxy does not allow github.com, so the harness pre-clones the provider and pre-seeds the files (hash-checked).
2. The conformance suite needs a hub clone at `build/hub-ref.txt`. The harness now clones it and goal 6 names `{{HUB_DIR}}`; without that line the agent would be stuck.
3. The earlier A5 session carried claude.ai connectors. The driver voids a run on any connector or foreign MCP server, runs with an API key under `env -i` and a fresh HOME.
4. The `eolent` MCP server appears only after the application's `.mcp.json` exists (from turn 3); its tools are deferred and need `ToolSearch`.
5. (Decided 2026-12-25: the PRD is the source of truth.) Task and product disagreed on **C10**: PRD C4 says a one-to-one composer message is not blocked by a suppression (it only warns), but the task expects a refusal. The sample behaves as the PRD says. The task (goal 3 and 4) and C10 now expect what the PRD says: the second one-to-one e-mail from Ann is sent, and the catcher holds two messages.
6. Wording aligned with the product (decided 2026-12-25): goal 4 uses `ann@`, `bob@`, `carol@example.test`; statuses `working`/`disqualified`; source `web`; the default pipeline is kept with its leading `new` stage; reports are asked for the last 12 months. The gaps were: the task says "contacted" where the lead status is `working`; "website" where the default source is `web`; the default pipeline has an extra first stage `new`. The oracle accepts the extra stage and uses the product's words.
7. A deal's version can change after the Won move (other modules react in the background), so the oracle waits for it to settle before the reopen check and re-reads it. An agent following a script that holds an old version would hit 412.
8. A report range of 26 years (from 2000-01-01) was answered with 400 while one of a year was accepted (the limit was not looked up), so a check or an agent that asks for "all time" may fail.
9. The conversion body has only the person's names, so whether the Parties person carries the lead's e-mail (needed to send to the person in C9) was only shown for the oracle's own path.
10. The developer's own identity provider project on the machine is shared with the run; the harness only snapshots, pauses and resumes the container ids it recorded, and uses its own project names.

## Not tested because alpha.16 does not exist

The mail relay fix (eolent-dotnet#395) is merged but unreleased, so nothing that sends mail through the released packages was run: the real agent's C9 and C10 in a built application, goal 5's e-mail step, and the catcher receiving mail from a released host. The sample uses the source of the kernel.

## Also never run

The agent path of `run.sh` and the real `claude` flags; the agent starting the provider; C1, C2, C15 and C16 (need an agent's work folder); C14 against the real web application; Docker containers' mail egress (the Seatbelt profile does not see them).
