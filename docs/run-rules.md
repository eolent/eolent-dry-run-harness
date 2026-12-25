# Run rules

What the harness enforces and why. The plan these come from is `CRM-R5-AGENT-DRY-RUN-PLAN.md` in Eolent's strategy repository (sections 4 to 9).

## The agent's start

An empty folder under a temporary directory, never inside a repository. Headless Claude Code (`claude -p`, one session continued per turn with `-c`), `--plugin-dir` at the
Eolent plugin's `main` (its commit is recorded), the model `claude-sonnet-5-5`. The agent's environment is empty (`env -i`) apart from the proxy variables, the per-run names of
the identity provider and the model key under the client's own variable name; its home folder is a fresh one, so it cannot read a developer's settings, caches or credentials.

## Goals

One goal per prompt, from `stages/<stage>.md`; each ends "When this step is complete, end your answer with the line STEP DONE." A turn that does not end with that line is a
question or a wait. The first time in a step the driver sends one fixed text ("decide yourself, I am not a developer ..."), later ones a plain "please go on", and the question
is recorded. **Neither text approves a command.** What the agent may not do is enforced by shims on its PATH (`lib/docker-shim.py`, `lib/refuse.sh`), by the client's
disallowed-tools list, and by the network guards, not by trust.

## Money and time

- Cap **30 USD per run**. The cost is the **last `total_cost_usd`** the session reported. The earlier drivers (S4, A5) added up each turn's value, but the value is already
  cumulative over a continued session: A5's result events read 0.13, 0.26, 3.56, 4.22, 4.49, 5.32, 6.25 USD, and the old summary said 11.57 for step 6 alone.
  `test/driver_test.py` carries that real series.
- 45 minutes per goal, 2 hours in all.
- Stop: cap reached, time reached, two consecutive turns over 8 USD in which no oracle check moved, an isolation breach (below). The driver does not look for mail: a catcher log cannot see mail sent elsewhere, so containment is enforced at the network level (see Mail).

## Isolation

The driver reads the session's `init` event after every turn: a `claude.ai` connector, an MCP server other than the application's own `eolent`, or a tool of another MCP server
makes the run void and stops it. (A5's session carried the developer's Google Drive, Atlassian and meeting connectors: it was not isolated.)

## Mail

1. Every address in a task is `.test` (reserved, never deliverable).
2. **The network, not the HTTP proxy, is the control.** The agent's client runs inside a Seatbelt policy (`lib/no-smtp.sb`, no root needed) that denies TCP connections to ports
   25, 465 and 587. Before every run `lib/net-guard.sh selftest` proves it: a control connection to a loopback listener must work inside the guard, and a connection to each of ten
   public SMTP endpoints must fail; one success refuses the run. The self-test also tries each endpoint without the guard and says so, so that "blocked" and "offline" are not confused
   (`NET_GUARD_STRICT=1`, which `run.sh` sets, calls an all-unreachable result inconclusive). Docker containers are outside the policy (their processes live in the VM); the oracle's C15
   checks the application's settings. Mail containment is enforced at the network level, not detected afterwards: this port guard with its pre-start self-test, the allow-list proxy for HTTP, and the docker shim for containers the agent starts. **Known gaps:** `docker run` and `create` refuse every mount option, but a compose file the agent writes could still mount a host folder (the shim checks compose projects, not their volumes); and a container the agent starts runs outside the Seatbelt policy and could reach a real mail host; nothing here would see it. The run is void only for what the guard, the self-test, the settings check (C15) or the leak check do detect.
3. The catcher (`catcher/server.mjs`) listens on a loopback port, accepts only `.test` recipients (550 for anything else), keeps each message as JSON and relays nothing.

## The developer's own identity provider

`lib/idp-guard.sh` records every container and volume, **stops (never removes) exactly the running containers of the developer's provider projects by id**, backs up their volumes
(read-only mounts), and after the run starts exactly those containers again and fails if one does not run or a volume is gone. The agent's provider is a compose project of its own
(`dryrun-<id>-idp`), with its own network, subnet and port, set through the provider's documented variables, and never the shared default. The docker shim refuses every `down`,
`rm`, `stop`, `prune` and volume or network removal that is not for a container or project of the run. Teardown removes only containers labelled for the run or in the run's
project, after listing them and refusing anything else.

## Network of the agent

`lib/allow-proxy.mjs`, host level only: the model, the package feeds, Microsoft's documentation. `github.com` is **not** on the list: a proxy without TLS interception sees the host and not the
repository, so "not `eolent-*`" cannot be enforced. The harness clones what the agent needs from GitHub (the provider's release tag and ZITADEL's two compose files) before the run. Every
attempt is logged.

## Secrets

The key is read from a file outside every repository and given to the client only. Transcripts are redacted before they are written (`lib/harness.py`): the exact values of the model key
and of the provider's generated passwords, JWTs, Bearer values, password-like assignments, the home folder and the user name. `lib/leak_check.py` looks for the values (locally) and
for the shapes (anywhere, so CI needs no secret). A run whose files hold a secret is refused.
