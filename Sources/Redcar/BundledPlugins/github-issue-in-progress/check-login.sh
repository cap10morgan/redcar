#!/usr/bin/env bash
# Redcar login check for GitHub: exit 0 and say who is signed in, or exit 1 with why not.
set -uo pipefail
command -v gh >/dev/null || { echo "GitHub CLI (gh) is not installed"; exit 1; }
export GH_CONFIG_DIR="$HOME/Library/Application Support/Redcar/accounts/github"
headers="$(gh api --include user 2>/dev/null)" || { echo "Not signed in to GitHub"; exit 1; }
login="$(sed -n 's/^.*"login":"\([^"]*\)".*$/\1/p' <<<"$headers" | head -1)"
if ! grep -qi '^x-oauth-scopes:.*project' <<<"$headers"; then
  echo "Signed in as $login, but without access to GitHub Projects; log in again"
  exit 1
fi
echo "Signed in as $login"
