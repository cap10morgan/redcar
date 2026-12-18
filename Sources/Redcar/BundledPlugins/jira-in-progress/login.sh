#!/usr/bin/env bash
# Redcar "Log in" for Jira: signs the Atlassian CLI in through the browser
# (OAuth), so there is no API token to create or paste.
set -euo pipefail
command -v acli >/dev/null || {
  echo "Atlassian CLI not found. Install it with: brew tap atlassian/homebrew-acli && brew install acli"
  exit 1
}
echo "Opening Atlassian in your browser. Choose your Jira site and click Accept."
acli jira auth login --web </dev/null 2>&1
acli jira auth status 2>&1 | head -1
