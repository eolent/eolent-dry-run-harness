#!/usr/bin/env bash
# idp-guard on a throwaway container and volume of its own (project name eolent-idp-guardtest, which the test's regex selects and nothing else matches).
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
img=""; for c in alpine busybox debian:12-slim debian:stable-slim; do docker image inspect "$c" >/dev/null 2>&1 && { img="$c"; break; }; done
[[ -n "$img" ]] || { docker pull -q alpine >/dev/null 2>&1 && img=alpine; }
[[ -n "$img" ]] || { echo "no image for the test"; exit 0; }
d="$(mktemp -d)"; proj="eolent-idp-guardtest"; vol="${proj}_data"
cleanup() { [[ -n "${cid:-}" ]] && docker rm -f "$cid" >/dev/null 2>&1; docker volume rm "$vol" >/dev/null 2>&1; rm -rf "$d"; }
trap cleanup EXIT
docker volume create --label "com.docker.compose.project=$proj" "$vol" >/dev/null || exit 1
cid="$(docker run -d --label "com.docker.compose.project=$proj" -v "$vol":/data "$img" sh -c 'echo hello > /data/f; sleep 600')" || exit 1
export IDP_GUARD_PROJECT_REGEX="^${proj}\$"
sleep 1
g="$here/lib/idp-guard.sh"
"$g" snapshot "$d" >/dev/null || exit 1
"$g" pause "$d" >/dev/null || exit 1
[[ "$(docker inspect -f '{{.State.Running}}' "$cid")" == false ]] || { echo "not paused"; exit 1; }
grep -q "^$(docker inspect -f '{{.Id}}' "$cid" | cut -c1-12)" "$d/paused.ids" || { echo "id not recorded"; exit 1; }
"$g" backup "$d" >/dev/null || exit 1
tar tzf "$d/backup/$vol.tar.gz" | grep -q '\./f$' || { echo "backup does not hold the file"; exit 1; }
"$g" resume "$d" >/dev/null || exit 1
[[ "$(docker inspect -f '{{.State.Running}}' "$cid")" == true ]] || { echo "not resumed"; exit 1; }
"$g" verify "$d" >/dev/null || exit 1
# a container of another project is neither stopped nor recorded
other="$(docker run -d --label "com.docker.compose.project=somethingelse" "$img" sleep 60)"
"$g" pause "$d" >/dev/null; [[ "$(docker inspect -f '{{.State.Running}}' "$other")" == true ]] || { docker rm -f "$other" >/dev/null; echo "stopped a container of another project"; exit 1; }
docker rm -f "$other" >/dev/null
exit 0
