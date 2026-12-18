#!/usr/bin/env bash
# Redcar "Log in" for Jira: signs the Atlassian CLI in through the browser
# (OAuth), so there is no API token to create or paste. acli's browser login
# only works in a real terminal, so the manifest sets "terminal": true.
set -euo pipefail
command -v acli >/dev/null || {
  echo "Atlassian CLI not found. Install it with: brew tap atlassian/homebrew-acli && brew install acli"
  exit 1
}
echo "Your browser will open. Choose your Jira site and click Accept."
acli jira auth login --web
acli jira auth status
echo
echo "Done. You can close this window."
