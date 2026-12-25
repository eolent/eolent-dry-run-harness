#!/usr/bin/env bash
# Looks after the developer's OWN identity provider while a dry run uses the machine. It only ever STOPS and STARTS containers it recorded by id.
# It never runs `docker compose down`, never removes a container, a volume or a network, and never calls a provider script (`up.sh reset` and friends):
# those are what wiped a developer's provider once (reference-idp, shared compose project, 2026-12-03; fixed in the provider's scripts in alpha.4).
#   lib/idp-guard.sh snapshot DIR   writes DIR/containers-before.txt and DIR/volumes-before.txt (every container and volume of the machine, for comparing)
#   lib/idp-guard.sh pause DIR      records the RUNNING containers of the developer's provider projects in DIR/paused.ids and stops exactly those (docker stop)
#   lib/idp-guard.sh backup DIR     tars the volumes of those projects into DIR/backup/<volume>.tar.gz (read-only mounts; run it after `pause` so the data is quiet)
#   lib/idp-guard.sh resume DIR     starts exactly the recorded containers again and checks that each runs; exit 1 when one does not
#   lib/idp-guard.sh verify DIR     writes DIR/containers-after.txt, DIR/volumes-after.txt and fails when a volume that existed before is gone
# Which projects are "the developer's provider": compose projects whose name matches IDP_GUARD_PROJECT_REGEX (default ^eolent-idp) and does NOT start with
# dryrun- (the run's own). A run's own provider has its project name chosen by run.sh (dryrun-<id>-idp), so the two never meet.
set -uo pipefail
cmd="${1:-}"; dir="${2:-}"
[[ -n "$cmd" && -n "$dir" ]] || { sed -n '2,13p' "$0"; exit 2; }
regex="${IDP_GUARD_PROJECT_REGEX:-^eolent-idp}"
docker_bin="${DRYRUN_REAL_DOCKER:-docker}"
mkdir -p "$dir"

mine() {  # id|name|project|state of the developer's provider containers
  "$docker_bin" ps -a --filter label=com.docker.compose.project --format '{{.ID}}|{{.Names}}|{{.Label "com.docker.compose.project"}}|{{.State}}' \
    | awk -F'|' -v re="$regex" '$3 ~ re && $3 !~ /^dryrun-/ {print}'
}
projects() { mine | awk -F'|' '{print $3}' | sort -u; }

case "$cmd" in
  snapshot)
    "$docker_bin" ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.Label "com.docker.compose.project"}}|{{.State}}|{{.Ports}}' | sort > "$dir/containers-before.txt"
    "$docker_bin" volume ls -q | sort > "$dir/volumes-before.txt"
    echo "idp-guard: $(wc -l < "$dir/containers-before.txt" | tr -d ' ') containers, $(wc -l < "$dir/volumes-before.txt" | tr -d ' ') volumes recorded; the developer's provider: $(projects | tr '\n' ' ')" ;;
  pause)
    : > "$dir/paused.ids"
    while IFS='|' read -r id name project state; do
      [[ -z "$id" || "$state" != running ]] && continue
      echo "$id|$name|$project" >> "$dir/paused.ids"
    done < <(mine)
    n=$(wc -l < "$dir/paused.ids" | tr -d ' ')
    if [[ "$n" -eq 0 ]]; then echo "idp-guard: no running container of the developer's provider (nothing to pause)"; exit 0; fi
    # stop in reverse start order is not needed for docker stop; the ids are stopped one by one by id, never by project
    while IFS='|' read -r id name project; do "$docker_bin" stop "$id" >/dev/null && echo "idp-guard: stopped $name ($project)"; done < "$dir/paused.ids" ;;
  backup)
    mkdir -p "$dir/backup"
    img="${IDP_GUARD_IMAGE:-}"
    if [[ -z "$img" ]]; then for c in alpine busybox debian:12-slim debian:stable-slim; do "$docker_bin" image inspect "$c" >/dev/null 2>&1 && { img="$c"; break; }; done; fi
    [[ -n "$img" ]] || { echo "idp-guard: no local image (alpine, busybox, debian) to run tar in; set IDP_GUARD_IMAGE"; exit 1; }
    count=0
    for p in $(projects); do
      for v in $("$docker_bin" volume ls -q --filter "label=com.docker.compose.project=$p"); do
        "$docker_bin" run --rm -v "$v":/v:ro -v "$(cd "$dir/backup" && pwd)":/b "$img" tar czf "/b/$v.tar.gz" -C /v . || { echo "idp-guard: backup of $v failed"; exit 1; }
        count=$((count+1)); echo "idp-guard: backed up $v"
      done
    done
    echo "idp-guard: $count volume(s) backed up to $dir/backup" ;;
  resume)
    [[ -f "$dir/paused.ids" ]] || { echo "idp-guard: nothing recorded to resume"; exit 0; }
    bad=0
    while IFS='|' read -r id name project; do
      [[ -z "$id" ]] && continue
      "$docker_bin" start "$id" >/dev/null 2>&1
      for _ in 1 2 3 4 5 6 7 8 9 10; do [[ "$("$docker_bin" inspect -f '{{.State.Running}}' "$id" 2>/dev/null)" == true ]] && break; sleep 1; done
      if [[ "$("$docker_bin" inspect -f '{{.State.Running}}' "$id" 2>/dev/null)" == true ]]; then echo "idp-guard: running again $name ($project)"; else echo "idp-guard: NOT RUNNING after start: $name ($project)"; bad=1; fi
    done < "$dir/paused.ids"
    exit $bad ;;
  verify)
    "$docker_bin" ps -a --no-trunc --format '{{.ID}}|{{.Names}}|{{.Label "com.docker.compose.project"}}|{{.State}}|{{.Ports}}' | sort > "$dir/containers-after.txt"
    "$docker_bin" volume ls -q | sort > "$dir/volumes-after.txt"
    gone="$(comm -23 "$dir/volumes-before.txt" "$dir/volumes-after.txt")"
    if [[ -n "$gone" ]]; then echo "idp-guard: VOLUMES GONE since the snapshot:"; echo "$gone"; exit 1; fi
    echo "idp-guard: every volume of the snapshot still exists" ;;
  *) sed -n '2,13p' "$0"; exit 2 ;;
esac
