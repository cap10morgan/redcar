#!/usr/bin/env bash
# Redcar "Log out" for GitHub: forgets Redcar's own gh login. The user's terminal
# gh login is separate and stays signed in.
set -uo pipefail
export GH_CONFIG_DIR="$HOME/Library/Application Support/Redcar/accounts/github"
command -v gh >/dev/null || exit 0
login="$(gh api user --jq .login 2>/dev/null)"
# --user stops gh from asking which account to log out; there's no terminal to answer.
if [[ -n "$login" ]]; then
  gh auth logout --hostname github.com --user "$login" >/dev/null 2>&1 && exit 0
fi
# Token already invalid or gh refused: drop the login file so check reports signed out.
rm -f "$GH_CONFIG_DIR/hosts.yml"
