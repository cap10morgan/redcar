#!/usr/bin/env bash
# Redcar "Log in" for GitHub: signs in through the browser as whichever account
# approves it there. Runs in Terminal ("terminal": true in plugin.json) because
# gh only shows and copies the one-time code reliably when it has a terminal.
set -euo pipefail
command -v gh >/dev/null || { echo "GitHub CLI not found. Install it with: brew install gh"; exit 1; }

# Redcar's own gh login, kept apart from the user's, so signing in here never
# switches the account they use in the terminal (and vice versa).
export GH_CONFIG_DIR="$HOME/Library/Application Support/Redcar/accounts/github"
mkdir -p "$GH_CONFIG_DIR"

echo "Press Enter to open GitHub. Your one-time code is copied for you: paste it there and click Authorize."
echo
# read:project lets the issue trigger see GitHub Projects status.
# A flaky network can time out fetching the code; try again rather than make
# the user start over.
for attempt in 1 2 3; do
  if gh auth login --hostname github.com --web --clipboard --git-protocol https --skip-ssh-key --scopes read:project; then
    break
  fi
  if [[ $attempt == 3 ]]; then
    echo "Couldn't reach GitHub. Check your network connection, then click Log in again."
    exit 1
  fi
  echo "Couldn't reach GitHub; trying again in 3 seconds..."
  sleep 3
done
echo
echo "Signed in to GitHub as $(gh api user --jq .login). You can close this window."
