#!/usr/bin/env bash
# Starts the catcher in the foreground: catcher/catcher.sh <dir> [smtp-port]. Prints `listening <smtp port> <http port>`.
exec node "$(cd "$(dirname "$0")" && pwd)/server.mjs" --dir "${1:?usage: catcher.sh <dir> [port]}" --port "${2:-0}"
