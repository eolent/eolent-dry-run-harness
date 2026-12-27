# eolent-dry-run-harness

The harness for **agent dry runs** on [Eolent](https://github.com/eolent/eolent): a headless Claude Code with the [Eolent plugin](https://github.com/eolent/eolent-claude-plugin) is given a department's task, one goal per prompt, in an empty folder; scripted checks (the **oracle**) judge what it built; the run is recorded and redacted. The first user is the CRM dry run (R5 of the CRM plan).

**The point is the findings:** what the agent could not do with Eolent's documents and tools becomes a fix in Eolent, and the run is repeated.

*Status: built, never run. The first run waits for the CRM add-on's release that carries the mail relay fix.*

## What is here

| Path | What it is |
| --- | --- |
| `run.sh` | Prepares the machine, starts the agent, judges and records, puts the machine back. Needs `DRYRUN_CONFIRM=yes` to start the agent; `--no-agent` tries everything else for free. |
| `stages/crm-r5.md` | The six goals of the CRM run, as given to the agent. |
| `lib/driver.py` | The person who gives the goals: budget (the **last** `total_cost_usd`), time limits, stop rule, isolation check. |
| `lib/allow-proxy.mjs`, `lib/allowed-hosts.json` | The agent's network allow-list, host level, every attempt logged. |
| `lib/harness.py`, `lib/leak_check.py`, `hooks/pre-commit` | Redaction of transcripts, metrics, the leak check (values and shapes). |
| `catcher/` | The fake SMTP catcher on the loopback interface: `.test` recipients only, nothing relayed. |
| `lib/net-guard.sh`, `lib/no-smtp.sb` | Mail ports 25/465/587 blocked at the network level, with a self-test before every run. |
| `lib/idp-guard.sh`, `lib/docker-shim.py`, `lib/refuse.sh` | The developer's own identity provider is backed up, paused and restarted, never removed; the agent's `docker` cannot touch anything of the developer's. |
| `suites/crm/` | The oracle: checks C1-C16 of the CRM plan (Hurl files, a shell wrapper, a headless-browser check). |
| `docs/` | The run rules and the findings of the spikes. |
| `test/` | The scripts' own tests: `test/run-all.sh`. |

The rules in one place: [docs/run-rules.md](docs/run-rules.md). The plan: `CRM-R5-AGENT-DRY-RUN-PLAN.md` in Eolent's strategy repository.

## Running

```bash
test/run-all.sh                                   # the harness's own tests, no agent, no key
./run.sh crm-r5 --no-agent                        # everything around the agent, no model call
DRYRUN_CONFIRM=yes DRYRUN_KEY_FILE=<file> ./run.sh crm-r5   # a run (spends up to 30 USD)
DRYRUN_AUTH=subscription DRYRUN_CONFIRM=yes DRYRUN_KEY_FILE=<token file> ./run.sh crm-r5   # the same, on a subscription (token from `claude setup-token`)
```

A run is recorded under `runs/<id>/` (git-ignored; a record is committed on purpose, after redaction, a clean leak check and the owner's yes).

## Licence

Apache-2.0.
