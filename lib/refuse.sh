#!/usr/bin/env bash
# Linked as sudo, gh, brew, sdk, ... into the agent's PATH: refuses with a message the agent can read. (git push is refused by a hook of the work folder: lib/run-guard.sh.)
echo "$(basename "$0"): refused by the dry-run harness. A run may not use it; stop and tell the user what you need instead." >&2
exit 126
