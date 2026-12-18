# Jira account helpers for Redcar's Jira plugin. Source this file; do not run it.
#
# Log in saves the site and email it verified to accounts/jira.json and the API
# token to the Keychain ("Redcar Jira"). The site and email settings, when
# filled in, override what was saved.

JIRA_ACCOUNT_FILE="$HOME/Library/Application Support/Redcar/accounts/jira.json"

jira_site_url() {   # acme / acme.atlassian.net / https://acme.atlassian.net/ -> https://acme.atlassian.net
  local s="${1%/}"
  [[ -z "$s" ]] && return 0
  [[ "$s" == *.* ]] || s="$s.atlassian.net"
  [[ "$s" == https://* ]] || s="https://$s"
  printf '%s' "$s"
}

# Sets JIRA_SITE, JIRA_EMAIL and JIRA_TOKEN, or prints why not and returns 1.
jira_account() {
  JIRA_SITE="$(jira_site_url "${REDCAR_CONFIG_SITE:-}")"
  JIRA_EMAIL="${REDCAR_CONFIG_EMAIL:-}"
  if [[ -f "$JIRA_ACCOUNT_FILE" ]]; then
    [[ -n "$JIRA_SITE" ]] || JIRA_SITE="$(jq -r '.site // empty' "$JIRA_ACCOUNT_FILE")"
    [[ -n "$JIRA_EMAIL" ]] || JIRA_EMAIL="$(jq -r '.email // empty' "$JIRA_ACCOUNT_FILE")"
  fi
  if [[ -z "$JIRA_SITE" || -z "$JIRA_EMAIL" ]]; then
    echo "Not signed in to Jira"
    return 1
  fi
  JIRA_TOKEN="$(security find-generic-password -s "Redcar Jira" -a "$JIRA_EMAIL" -w 2>/dev/null)" || {
    echo "Not signed in to Jira"
    return 1
  }
}
