#!/usr/bin/env bash
# Redcar "Log in" for Jira. Atlassian has no browser sign-in a local app can use
# without a server-held secret, so this uses an API token, but the user never
# pastes it: we open the token page, pick the token up from the clipboard when
# they click Copy, check it, store it in the Keychain and clear the clipboard.
set -euo pipefail

site="${REDCAR_CONFIG_SITE:-}"
site="${site%/}"; [[ -z "$site" || "$site" == https://* ]] || site="https://$site"
email="${REDCAR_CONFIG_EMAIL:-}"
if [[ -z "$site" || -z "$email" ]]; then
  echo "Enter your Jira site and Atlassian email above, then click Log in."
  exit 1
fi

# Don't mistake a token that was already on the clipboard for the new one.
before="$(pbpaste 2>/dev/null || true)"
open "https://id.atlassian.com/manage-profile/security/api-tokens"
echo "On the Atlassian page: Create API token, name it Redcar, then click Copy. Redcar picks it up from there."

deadline=$(( $(date +%s) + 300 ))
while (( $(date +%s) < deadline )); do
  sleep 1
  clip="$(pbpaste 2>/dev/null || true)"
  [[ "$clip" != "$before" && "$clip" =~ ^ATATT[A-Za-z0-9_=+/-]{20,}$ ]] || continue
  me="$(curl -sS --fail -u "$email:$clip" -H 'Accept: application/json' "$site/rest/api/3/myself")" || {
    echo "Jira didn't accept that token for $email at $site. Check the site and email, then try again."
    exit 1
  }
  # -U updates an existing item. The token is briefly visible in this process's
  # arguments; `security` has no non-interactive way to read it from stdin.
  security add-generic-password -U -s "Redcar Jira" -a "$email" -l "Redcar Jira ($site)" -w "$clip"
  printf '' | pbcopy
  echo "Signed in to Jira as $(jq -r .displayName <<<"$me")."
  exit 0
done
echo "No token was copied within 5 minutes. Click Log in to try again."
exit 1
