#!/usr/bin/env bash
# Redcar "Log in" for GitHub: signs gh in through the browser. The one-time code
# goes on the clipboard and the browser opens on the page that asks for it, so
# the user pastes once and clicks Authorize. Nothing to create or copy by hand.
set -euo pipefail
command -v gh >/dev/null || { echo "GitHub CLI not found. Install it with: brew install gh"; exit 1; }

# read:project lets the issue trigger see GitHub Projects status.
if gh auth status --hostname github.com >/dev/null 2>&1; then
  args=(auth refresh --hostname github.com --scopes read:project --clipboard)
else
  args=(auth login --hostname github.com --web --clipboard --git-protocol https --skip-ssh-key --scopes read:project)
fi

echo "Opening GitHub in your browser. Your one-time code is on the clipboard: paste it and click Authorize."
# Redcar runs this without a terminal, so gh won't open the browser itself.
(sleep 2; open "https://github.com/login/device") &
gh "${args[@]}" </dev/null 2>&1
echo "Signed in to GitHub as $(gh api user --jq .login)."
