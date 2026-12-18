#!/usr/bin/env bash
# Redcar "Log in" for GitHub: signs in through the browser as whichever account
# approves it there. The one-time code goes on the clipboard and the browser
# opens on the page that asks for it, so the user pastes once and clicks Authorize.
set -euo pipefail
command -v gh >/dev/null || { echo "GitHub CLI not found. Install it with: brew install gh"; exit 1; }

# Redcar's own gh login, kept apart from the user's, so signing in here never
# switches the account they use in the terminal (and vice versa).
export GH_CONFIG_DIR="$HOME/Library/Application Support/Redcar/accounts/github"
mkdir -p "$GH_CONFIG_DIR"

echo "Opening GitHub in your browser. Your one-time code is on the clipboard: paste it and click Authorize."
# Redcar runs this without a terminal, so gh won't open the browser itself.
(sleep 2; open "https://github.com/login/device") &
# read:project lets the issue trigger see GitHub Projects status.
gh auth login --hostname github.com --web --clipboard --git-protocol https --skip-ssh-key \
  --scopes read:project </dev/null 2>&1
echo "Signed in to GitHub as $(gh api user --jq .login)."
