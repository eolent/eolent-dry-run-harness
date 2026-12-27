#!/usr/bin/env bash
# Runs one stage of a dry run: prepares the machine, starts the agent headless (lib/driver.py) in an empty folder, judges the result, records it under runs/<id>/,
# and puts the machine back.
#   DRYRUN_CONFIRM=yes DRYRUN_KEY_FILE=<file with the model key, outside every repository> ./run.sh crm-r5 [--model M] [--cap USD] [--no-agent]
#
# Nothing starts the agent without DRYRUN_CONFIRM=yes. With --no-agent everything around the agent is prepared, exercised and torn down (the guards, the catcher,
# the proxy, the clones, the oracle against nothing) and the model is never called: that is how the harness is tried without spending anything.
#
# What the run does, in order (docs/run-rules.md has the reasons):
#   1  preflight: tools, Node 22 first on the PATH, published packages only (no local feed, no source build), the model key readable (never printed)
#   2  lib/net-guard.sh selftest (strict): the mail ports 25, 465, 587 must be unreachable from inside the guard, or the run does not start
#   3  lib/idp-guard.sh: snapshot of containers and volumes, pause of the developer's own identity provider, backup of its volumes
#   4  clones: the identity provider's release tag (with ZITADEL's two compose files fetched beside it), the plugin at main
#   5  the mail catcher on a free loopback port, the allow-list proxy, shims for docker (lib/docker-shim.py) and for sudo/gh/brew/sdk
#   6  the agent: lib/driver.py, one goal per prompt, inside the Seatbelt guard, an empty environment (env -i) and a home folder of its own
#   7  the oracle (suites/crm/oracle.sh, C1-C16), the recording (lib/harness.py), the leak check, the work archive
#   8  teardown: only what this run started (by pid, by label dryrun.run, by compose project dryrun-<id>-idp); the developer's provider is started again
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
stage="${1:?usage: ./run.sh <stage> [--model M] [--cap USD] [--no-agent]}"; shift
model="${MODEL:-claude-sonnet-5-5}"; cap="${BUDGET_USD:-30}"; agent=1
while [[ $# -gt 0 ]]; do
  case "$1" in --model) model="$2"; shift;; --cap) cap="$2"; shift;; --no-agent) agent=0;; esac
  shift
done
[[ -f "$root/stages/$stage.md" ]] || { echo "No stage $stage (stages/$stage.md)."; exit 1; }
if [[ $agent -eq 1 ]]; then
  [[ "${DRYRUN_CONFIRM:-}" == yes ]] || { echo "Refusing to start the agent: set DRYRUN_CONFIRM=yes (the run spends money, up to ${cap} USD). Use --no-agent to try the harness for free."; exit 1; }
  [[ -x "$root/suites/crm/oracle.sh" ]] || { echo "Refusing to start the agent: suites/crm/oracle.sh is missing, so nothing would judge the run and the no-progress stop could not work (the oracle comes with its own pull request)."; exit 1; }
  [[ "${DRYRUN_AUTH:-apikey}" == apikey || "${DRYRUN_AUTH:-}" == subscription ]] || { echo "DRYRUN_AUTH must be apikey or subscription, not '${DRYRUN_AUTH}': the billing path is always an explicit choice."; exit 2; }
  [[ -r "${DRYRUN_KEY_FILE:-}" ]] || { echo "Set DRYRUN_KEY_FILE to a readable file that holds the model key (outside every repository)."; exit 1; }
fi
id="$stage-$(date -u +%Y%m%dT%H%M%SZ)"
short="$(printf '%s' "$id" | openssl dgst -sha256 -r | cut -c1-6)"
project="dryrun-$short-idp"
tmp_root="${DRYRUN_WORK_BASE:-${TMPDIR:-/tmp}}"; tmp_root="${tmp_root%/}"   # no trailing slash: a // in HOME makes NuGet's signature check fail ("File does not exist")
base="$tmp_root/dryrun-$id"
work="$base/work"; idp="$base/idp"; bin="$base/bin"; fakehome="$base/home"; plugin="$base/plugin"
run="$root/runs/$id"; raw="$root/raw/$id"; guard="$base/guard"
mkdir -p "$work" "$bin" "$fakehome" "$run" "$raw" "$guard" "$run/mail"
say() { echo "[$(date -u +%H:%M:%S)] $*"; }

started_pids=()
cleanup_done=0
teardown() {
  [[ $cleanup_done -eq 1 ]] && return; cleanup_done=1
  say "teardown: only what this run started"
  for p in "${started_pids[@]:-}"; do [[ -n "$p" ]] && kill "$p" 2>/dev/null || true; done
  # processes the agent started from the work folder (the host, the web server): by the path in their command line, this run's folder only
  # shellcheck disable=SC2009
  for p in $(pgrep -f "$base/work" 2>/dev/null || true); do kill "$p" 2>/dev/null || true; done
  # the run's own containers: labelled by the docker shim, or in the run's own compose project. Listed first; refused if anything else is in the list.
  ids="$( { docker ps -aq --filter "label=dryrun.run=$id"; docker ps -aq --filter "label=com.docker.compose.project=$project"; } | sort -u)"
  for c in $ids; do
    lp="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}|{{index .Config.Labels "dryrun.run"}}' "$c" 2>/dev/null || true)"
    if [[ "$lp" == "$project|"* || "$lp" == *"|$id" ]]; then docker rm -f "$c" >/dev/null 2>&1 && say "removed the run's container $c"; else say "NOT removed (not the run's): $c ($lp)"; fi
  done
  for v in $(docker volume ls -q --filter "label=com.docker.compose.project=$project"); do docker volume rm "$v" >/dev/null 2>&1 && say "removed the run's volume $v"; done
  docker network ls -q --filter "label=com.docker.compose.project=$project" | while read -r n; do docker network rm "$n" >/dev/null 2>&1 || true; done
  "$root/lib/idp-guard.sh" resume "$guard" || say "WARNING: the developer's provider did not come back: see $guard/paused.ids"
  "$root/lib/idp-guard.sh" verify "$guard" || say "WARNING: a volume is gone since the snapshot: see $guard"
  cp -R "$guard"/*.txt "$guard/paused.ids" "$run/" 2>/dev/null || true
}
trap teardown EXIT

# 1 preflight
for t in git curl jq openssl node npm dotnet docker python3 hurl; do command -v "$t" >/dev/null || { echo "missing tool: $t"; exit 1; }; done
node22="${NODE22_BIN:-$(ls -d "$HOME"/.nvm/versions/node/v22*/bin 2>/dev/null | tail -1)}"
[[ -x "$node22/node" ]] && "$node22/node" -v | grep -q '^v22' || { echo "Node 22 is required first on the agent's PATH: set NODE22_BIN to its bin folder."; exit 1; }
[[ "${EOLENT_FROM:-published}" == published ]] || { echo "EOLENT_FROM must be published (or unset): a source build is not a stranger's start."; exit 1; }
if [[ -n "${RestoreAdditionalProjectSources:-}" || -n "${NPM_CONFIG_REGISTRY:-}" && "${NPM_CONFIG_REGISTRY}" != https://registry.npmjs.org* ]]; then echo "A local feed is configured in this shell (RestoreAdditionalProjectSources or NPM_CONFIG_REGISTRY): a run uses the published packages only."; exit 1; fi
if dotnet nuget list source 2>/dev/null | grep -E '^\s+(/|[A-Za-z]:\\|file:)'; then echo "A local NuGet source is configured: remove it for the run."; exit 1; fi
claude="${CLAUDE_BIN:-$(command -v claude || true)}"; [[ $agent -eq 0 ]] || [[ -x "$claude" ]] || { echo "No Claude Code binary: set CLAUDE_BIN."; exit 1; }
real_docker="$(command -v docker)"
docker info >/dev/null 2>&1 || { echo "Docker does not answer."; exit 1; }
docker_host="${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null || true)}"
say "run $id: preflight ok"

# 2 the mail guard
NET_GUARD_STRICT=1 "$root/lib/net-guard.sh" selftest | tail -4 || { echo "The mail guard failed its self-test: the run does not start (docs/run-rules.md, mail)."; exit 1; }

# 3 the developer's own provider
"$root/lib/idp-guard.sh" snapshot "$guard"
"$root/lib/idp-guard.sh" pause "$guard"
"$root/lib/idp-guard.sh" backup "$guard" || { echo "The backup of the developer's provider failed: the run does not start."; exit 1; }

# 4 clones: the provider at the plugin's pinned tag, the plugin at main
git clone -q --depth 1 https://github.com/eolent/eolent-claude-plugin "$plugin"
plugin_commit="$(git -C "$plugin" rev-parse HEAD)"
plugin_version="$(jq -r .version "$plugin/plugins/eolent/.claude-plugin/plugin.json")"
git clone -q --depth 1 --branch "v$plugin_version" https://github.com/eolent/eolent-dotnet "$base/eolent-dotnet"
mkdir -p "$idp"; mv "$base/eolent-dotnet" "$idp/eolent-dotnet"; idp_dir="$idp/eolent-dotnet/deploy/reference-idp"
zv="$(tr -d '[:space:]' < "$idp_dir/ZITADEL_VERSION")"
mkdir -p "$idp_dir/.stack"
for f in docker-compose.yml .env.example; do curl -fsSL -o "$idp_dir/.stack/$f" "https://raw.githubusercontent.com/zitadel/zitadel/$zv/deploy/compose/$f"; done
(cd "$idp_dir/.stack" && { command -v sha256sum >/dev/null && sha256sum -c "$idp_dir/ZITADEL_FILES.sha256" || shasum -a 256 -c "$idp_dir/ZITADEL_FILES.sha256"; } >/dev/null) || { echo "ZITADEL's files do not match ZITADEL_FILES.sha256"; exit 1; }
# the conformance suite of goal 6 is run from a clone of the hub at the commit the release pins (github.com is not reachable for the agent)
hub_ref="$(tr -d '[:space:]' < "$idp/eolent-dotnet/build/hub-ref.txt")"; hub_dir="$base/hub"
git init -q "$hub_dir"; git -C "$hub_dir" fetch -q --depth 1 https://github.com/eolent/eolent "$hub_ref"; git -C "$hub_dir" checkout -q FETCH_HEAD
say "plugin $plugin_version at $plugin_commit; provider folder ready (ZITADEL $zv); hub at ${hub_ref:0:9}"

# 5 catcher, proxy, shims
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }
catcher_port="$(free_port)"
node "$root/catcher/server.mjs" --dir "$run/mail" --port "$catcher_port" > "$raw/catcher.out" 2>&1 & started_pids+=($!)
node "$root/lib/allow-proxy.mjs" --port 0 --log "$run/network.jsonl" > "$raw/proxy.out" 2>&1 & started_pids+=($!)
for _ in $(seq 50); do grep -q '^listening' "$raw/proxy.out" 2>/dev/null && grep -q '^listening' "$raw/catcher.out" 2>/dev/null && break; sleep 0.1; done
proxy_port="$(sed -n 's/^listening //p' "$raw/proxy.out")"; catcher_api="$(sed -n 's/^listening [0-9]* //p' "$raw/catcher.out")"
[[ -n "$proxy_port" && -n "$catcher_api" ]] || { echo "The proxy or the catcher did not start: $raw"; exit 1; }
idp_port="$(free_port)"; subnet="172.31.$((100 + RANDOM % 140)).0/24"
printf '#!/usr/bin/env bash\nexec python3 "%s/lib/docker-shim.py" "$@"\n' "$root" > "$bin/docker"; chmod +x "$bin/docker"
for t in sudo gh brew sdk; do ln -sf "$root/lib/refuse.sh" "$bin/$t"; done
mkdir -p "$fakehome/.docker"; [[ -d "$HOME/.docker/cli-plugins" ]] && ln -sfn "$HOME/.docker/cli-plugins" "$fakehome/.docker/cli-plugins"
say "catcher on 127.0.0.1:$catcher_port, proxy on 127.0.0.1:$proxy_port, provider port $idp_port"

agent_env=(
  HOME="$fakehome" USER="${USER:-run}" LANG="${LANG:-en_US.UTF-8}" TERM=dumb TMPDIR="${TMPDIR:-/tmp}"
  PATH="$bin:$node22:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.dotnet/tools"
  DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DISABLE_TELEMETRY=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1
  HTTPS_PROXY="http://127.0.0.1:$proxy_port" HTTP_PROXY="http://127.0.0.1:$proxy_port" https_proxy="http://127.0.0.1:$proxy_port" http_proxy="http://127.0.0.1:$proxy_port"
  NO_PROXY="localhost,127.0.0.1,::1" no_proxy="localhost,127.0.0.1,::1"
  EOLENT_IDP_PROJECT="$project" EOLENT_IDP_NETWORK="dryrun-$short" EOLENT_IDP_SUBNET="$subnet" EOLENT_IDP_PORT="$idp_port"
  DRYRUN_ID="$id" DRYRUN_ALLOWED_PROJECTS="dryrun-$short" DRYRUN_REAL_DOCKER="$real_docker" DRYRUN_SHIM_LOG="$run/docker-shim.jsonl"
)
[[ -n "$docker_host" ]] && agent_env+=(DOCKER_HOST="$docker_host")
# the oracle's environment: where things are, never a secret
# the oracle's browser lives in the developer's Playwright cache, not in the run's private home
case "$(uname -s)" in Darwin) pw_default="$HOME/Library/Caches/ms-playwright";; *) pw_default="$HOME/.cache/ms-playwright";; esac
oracle_env=("${agent_env[@]}" PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-$pw_default}" IDP_DIR="$idp_dir" WORK_DIR="$work" CATCHER_API="http://127.0.0.1:$catcher_api" CATCHER_PORT="$catcher_port" RUN_DIR="$run")
{
  echo "# Provenance of run $id"; echo
  echo "- Stage: $stage; started $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "- Client: $( [[ -x "$claude" ]] && "$claude" --version 2>&1 | head -n 1 || echo "not started (--no-agent)"); model $model; cap $cap USD; step limit 45 min; total limit 2 h"
  echo "- Plugin: eolent $plugin_version, commit $plugin_commit (eolent-claude-plugin main)"
  echo "- Packages: published only (nuget.org, npm); provider tag v$plugin_version of eolent-dotnet, ZITADEL $zv, cloned by the harness before the run"
  echo "- Machine: $(uname -sm), dotnet $(dotnet --version), node $("$node22/node" -v) (agent), npm $("$node22/npm" -v 2>/dev/null || true), docker $(docker version --format '{{.Server.Version}}' 2>/dev/null)"
  echo "- Harness commit: $(git -C "$root" rev-parse HEAD 2>/dev/null || echo none)"
  echo "- Network: allow-list proxy (lib/allowed-hosts.json), every attempt in network.jsonl; mail ports 25/465/587 blocked at the network level (lib/no-smtp.sb), mail goes to the catcher on 127.0.0.1:$catcher_port"
  echo "- Environment of the agent: empty apart from the proxy variables, a home folder of its own, the provider's per-run names; the model key only as the client's own variable"
} > "$run/PROVENANCE.md"

# 6 the agent
if [[ $agent -eq 1 ]]; then
  say "starting the agent (cap $cap USD)"
  # DRYRUN_AUTH=subscription: the file holds a token from `claude setup-token` and the run counts against that subscription's usage
  # (the cap is still enforced by the driver from total_cost_usd; the subscription's own limits apply on top). Default: an API key.
  case "${DRYRUN_AUTH:-apikey}" in
    subscription) key_env=(CLAUDE_CODE_OAUTH_TOKEN="$(tr -d '[:space:]' < "$DRYRUN_KEY_FILE")") ;;
    apikey) key_env=(ANTHROPIC_API_KEY="$(tr -d '[:space:]' < "$DRYRUN_KEY_FILE")") ;;
    *) echo "DRYRUN_AUTH must be apikey or subscription"; exit 2 ;;
  esac
  env -i "${agent_env[@]}" "${key_env[@]}" \
    LEAK_SECRET_DIRS="" python3 "$root/lib/driver.py" --claude "$claude" --plugin-dir "$plugin/plugins/eolent" --work "$work" --raw "$raw" \
      --goals "$root/stages/$stage.md" --model "$model" --cap-usd "$cap" --sandbox-policy "$root/lib/no-smtp.sb" \
      --var "CATCHER_PORT=$catcher_port" --var "IDP_DIR=$idp_dir" --var "HUB_DIR=$hub_dir" \
      --oracle "env ${oracle_env[*]@Q} $root/suites/crm/oracle.sh --state" || true
else
  say "--no-agent: the model is not called"
fi

# 7 judge and record
if [[ -x "$root/suites/crm/oracle.sh" ]]; then
  env -i "${oracle_env[@]}" TRANSCRIPT="$raw" "$root/suites/crm/oracle.sh" --full > "$run/oracle.jsonl" 2> "$raw/oracle.err" || true
fi
export LEAK_SECRET_DIRS="$idp_dir/.stack/secrets"
# the key's exact value goes to the redaction and to the leak check, not only its shape
[[ $agent -eq 1 ]] && export LEAK_VALUE_FILES="$DRYRUN_KEY_FILE"
[[ $agent -eq 1 ]] && { python3 "$root/lib/harness.py" finish --run "$run" --raw "$raw" || true; }
# the archive leaves out build output, dependencies, git, logs and the development scripts' state
# the archive is made from a copy whose text files are redacted (account names, home and temp folders, values)
rm -rf "$base/work-copy"; mkdir "$base/work-copy"
tar -C "$base" --exclude=bin --exclude=obj --exclude=node_modules --exclude=.git --exclude=dist --exclude=.run --exclude='*.log' --exclude=.dev --exclude='.env*' -cf - work 2>/dev/null | tar -C "$base/work-copy" -xf - || true
python3 "$root/lib/harness.py" redact "$base/work-copy" || true
tar -C "$base/work-copy" -czf "$run/work.tar.gz" work 2>/dev/null || true
for f in "$run/PROVENANCE.md" "$run/docker-shim.jsonl" "$run/oracle.jsonl" "$run/mail"; do [[ -e "$f" ]] && python3 "$root/lib/harness.py" redact "$f"; done || true
code=0; python3 "$root/lib/leak_check.py" "$run" || code=$?
[[ $code -eq 0 ]] || { echo "The run's files hold a secret (or look like it): the run is refused, nothing is committed. Rotate the key if anything left this machine."; exit 1; }
say "finished $id; the record is $run (committed only after a yes, plan RQ3)"
