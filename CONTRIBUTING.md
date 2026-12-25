# Contributing

This repository is the harness of Eolent's agent dry runs: an AI agent builds an application on Eolent from an empty folder, and the harness records and judges the run. Pull requests are welcome for the scripts, the mail catcher and the suites.

- **Sign off every commit** (`git commit -s`, [DCO](https://developercertificate.org/)); a check enforces it.
- **No application code here.** The application an agent writes is the agent's, in a temporary folder; a client or a reference solution in this repository would be an answer a later run could read. CI refuses C#, Kotlin and Java files.
- **No secrets, no real people, no machine paths.** Addresses in suites and tests are `example.test` or `.test`. The leak check (`lib/leak_check.py`) runs on every pull request; install it locally with `git config core.hooksPath hooks`.
- **Tests:** `test/run-all.sh` runs everything that needs no agent, no identity provider and no model key.
- Keep a pull request to one item of the plan it belongs to.
