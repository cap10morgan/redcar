#!/usr/bin/env bash
# Redcar "Log in" for Jira. Atlassian has no browser sign-in a local app can use
# without a server-held secret, so this uses an API token, but the user never
# pastes it: we open the token page and pick the token up from the clipboard
# when they click Copy. The token only works together with the account's email
# and Jira site, which we guess (settings, git, GitHub, the email's domain, an
# existing jira-cli config) and verify against Jira, so usually nothing is typed.
set -euo pipefail
source "$(dirname "$0")/account.sh"

emails=()
add_email() { [[ "$1" == *@* ]] && [[ " ${emails[*]-} " != *" $1 "* ]] && emails+=("$1"); return 0; }
add_email "${REDCAR_CONFIG_EMAIL:-}"
[[ -f "$JIRA_ACCOUNT_FILE" ]] && add_email "$(jq -r '.email // empty' "$JIRA_ACCOUNT_FILE")"
add_email "$(git config --global user.email 2>/dev/null || true)"
add_email "$(GH_CONFIG_DIR="$HOME/Library/Application Support/Redcar/accounts/github" gh api user --jq '.email // empty' 2>/dev/null || true)"
add_email "$(gh api user --jq '.email // empty' 2>/dev/null || true)"

sites=()
add_site() { local s; s="$(jira_site_url "$1")"; [[ -n "$s" ]] && [[ " ${sites[*]-} " != *" $s "* ]] && sites+=("$s"); return 0; }
add_site "${REDCAR_CONFIG_SITE:-}"
[[ -f "$JIRA_ACCOUNT_FILE" ]] && add_site "$(jq -r '.site // empty' "$JIRA_ACCOUNT_FILE")"
add_site "$(sed -n 's/^server:[[:space:]]*//p' "$HOME/.config/.jira/.config.yml" 2>/dev/null | head -1)"
for e in "${emails[@]-}"; do
  [[ -n "$e" ]] || continue
  domain="${e#*@}"
  case "$domain" in gmail.com|googlemail.com|icloud.com|me.com|outlook.com|hotmail.com|yahoo.com|users.noreply.github.com) continue ;; esac
  # cloverleaf.ai might be cloverleaf, cloverleafai or cloverleaf-ai.
  add_site "${domain%%.*}"
  add_site "${domain//./}"
  add_site "${domain//./-}"
done

# Don't mistake a token that was already on the clipboard for the new one.
before="$(pbpaste 2>/dev/null || true)"
open "https://id.atlassian.com/manage-profile/security/api-tokens"
echo "On the Atlassian page: Create API token, name it Redcar, then click Copy. Redcar picks it up from there."

deadline=$(( $(date +%s) + 300 ))
token=""
while (( $(date +%s) < deadline )); do
  sleep 1
  clip="$(pbpaste 2>/dev/null || true)"
  if [[ "$clip" != "$before" && "$clip" =~ ^ATATT[A-Za-z0-9_=+/-]{20,}$ ]]; then token="$clip"; break; fi
done
[[ -n "$token" ]] || { echo "No token was copied within 5 minutes. Click Log in to try again."; exit 1; }
printf '' | pbcopy
echo "Got the token. Finding your Jira site..."

for site in "${sites[@]-}"; do
  for email in "${emails[@]-}"; do
    [[ -n "$site" && -n "$email" ]] || continue
    me="$(curl -sS --fail --max-time 10 -u "$email:$token" -H 'Accept: application/json' "$site/rest/api/3/myself" 2>/dev/null)" || continue
    # -U updates an existing item. The token is briefly visible in this process's
    # arguments; `security` has no non-interactive way to read it from stdin.
    security add-generic-password -U -s "Redcar Jira" -a "$email" -l "Redcar Jira ($site)" -w "$token"
    mkdir -p "$(dirname "$JIRA_ACCOUNT_FILE")"
    jq -n --arg site "$site" --arg email "$email" '{site: $site, email: $email}' >"$JIRA_ACCOUNT_FILE"
    # Show what we found in the category's settings.
    if [[ -n "${REDCAR_LOGIN_CONFIG:-}" ]]; then
      jq -n --arg site "${site#https://}" --arg email "$email" '{site: $site, email: $email}' >"$REDCAR_LOGIN_CONFIG"
    fi
    echo "Signed in to Jira as $(jq -r .displayName <<<"$me") at ${site#https://}."
    exit 0
  done
done
echo "Couldn't match the token to a Jira site. Enter your Jira site and email in settings, then click Log in again."
exit 1
