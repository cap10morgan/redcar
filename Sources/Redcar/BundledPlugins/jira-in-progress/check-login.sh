#!/usr/bin/env bash
# Redcar login check for Jira: exit 0 and say who is signed in, or exit 1 with why not.
set -uo pipefail
command -v acli >/dev/null || { echo "Atlassian CLI (acli) is not installed"; exit 1; }
out="$(acli jira auth status 2>&1)" || { echo "Not signed in to Jira"; exit 1; }
printf '%s\n' "$out" | grep -v '^\s*$' | head -1
