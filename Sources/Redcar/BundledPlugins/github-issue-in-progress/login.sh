#!/usr/bin/env bash
# Redcar "Log in" for GitHub: OAuth device flow, done here rather than through
# `gh auth login`, which needs a terminal to work reliably. Signs in as whichever
# account approves in the browser, then hands the token to Redcar's own gh login.
set -euo pipefail
command -v gh >/dev/null || { echo "GitHub CLI not found. Install it with: brew install gh"; exit 1; }

# Redcar's own gh login, kept apart from the user's, so signing in here never
# switches the account they use in the terminal (and vice versa).
export GH_CONFIG_DIR="$HOME/Library/Application Support/Redcar/accounts/github"
mkdir -p "$GH_CONFIG_DIR"

# GUESS: GitHub CLI's public OAuth app, so the token works for gh exactly as if
# gh had made it. A Redcar OAuth app with device flow enabled would replace this.
client_id="178c6fc778ccc68e1d6a"
# repo/read:org/gist are gh's defaults; read:project lets the issue trigger
# see GitHub Projects status.
scopes="repo read:org gist read:project"

post() { curl -sS --fail-with-body --retry 3 --retry-all-errors -H 'Accept: application/json' -X POST "$@"; }

start="$(post https://github.com/login/device/code --data-urlencode "client_id=$client_id" --data-urlencode "scope=$scopes")"
user_code="$(jq -r .user_code <<<"$start")"
device_code="$(jq -r .device_code <<<"$start")"
interval="$(jq -r '.interval // 5' <<<"$start")"
expires="$(jq -r '.expires_in // 900' <<<"$start")"

printf '%s' "$user_code" | pbcopy
echo "Your code is $user_code (already copied). Paste it on the GitHub page that just opened and click Authorize."
open "https://github.com/login/device"

deadline=$(( $(date +%s) + expires ))
while (( $(date +%s) < deadline )); do
  sleep "$interval"
  reply="$(post https://github.com/login/oauth/access_token --data-urlencode "client_id=$client_id" \
    --data-urlencode "device_code=$device_code" \
    --data-urlencode "grant_type=urn:ietf:params:oauth:grant-type:device_code")" || continue
  token="$(jq -r '.access_token // empty' <<<"$reply")"
  if [[ -n "$token" ]]; then
    gh auth login --hostname github.com --git-protocol https --with-token <<<"$token"
    echo "Signed in to GitHub as $(gh api user --jq .login)."
    exit 0
  fi
  case "$(jq -r .error <<<"$reply")" in
    authorization_pending) ;;
    slow_down) interval=$(( interval + 5 )) ;;
    access_denied) echo "Sign-in was cancelled on GitHub."; exit 1 ;;
    expired_token) break ;;
    *) echo "GitHub said: $(jq -r '.error_description // .error' <<<"$reply")"; exit 1 ;;
  esac
done
echo "The code expired before it was approved. Click Log in to try again."
exit 1
