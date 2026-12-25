# AGENTS.md

Guidance for AI coding agents (and humans) working in this repository.

## What this repository is

The harness for **agent dry runs** on [Eolent](https://github.com/eolent/eolent): it starts a headless Claude Code with the Eolent plugin in an empty folder, gives it a department's task in goals, judges the result with scripted checks (the oracle), and records the run. The first user is the CRM dry run (`suites/crm/`, `stages/crm-r5.md`).

## Rules

1. **The agent must never see the oracle.** Nothing in `suites/` is copied into a run's work folder. A reference solution (any `.cs`, `.csproj`, `.kt`, `.java` file) is not kept here; CI refuses it.
2. **Never print, log or store a key or token.** The model key and the identity provider's bearer tokens are read from the environment or a file outside the repository, used, and never echoed. Transcripts are redacted before they are committed (`lib/harness.py`); `lib/leak_check.py` checks the values and the shapes.
3. **No real mail, ever.** Every address is `example.test` or `.test`. A run's mail goes to the catcher (`catcher/`) on the loopback interface; `lib/net-guard.sh` proves before a run that ports 25, 465 and 587 reach nothing.
4. **The developer's own identity provider is never torn down.** `lib/idp-guard.sh` only stops and starts the containers it recorded, by id. No `down`, no volume removal, no `up.sh reset` against anything this harness did not create (its compose project name is its own).
5. **No blanket approval.** The driver answers an agent's question only with the fixed texts of `lib/driver.py`; it never approves whatever the agent proposes.
6. **One cost rule.** The cost of a run is the **last** `total_cost_usd` of the session, never the sum of the turns (the sum counted every turn twice or more in the earlier drivers). `test/` holds the test.
7. Sign off every commit (`git commit -s`). Sample data uses invented names and `.test` domains. Name no customer, employer or private repository, and put no path of a machine in a file.

## Checks before proposing a change

```bash
test/run-all.sh
```
