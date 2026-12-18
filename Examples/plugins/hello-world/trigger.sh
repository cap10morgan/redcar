#!/bin/sh
# Poll trigger: print zero or more JSON events, one per line, then exit.
# Redcar fires each event id once, so a new id per minute means one event per minute.
set -eu
minute=$(date -u +%Y-%m-%dT%H:%M)
printf '{"id":"tick-%s","title":"%s says hi at %s","data":{"time":"%s"}}\n' \
  "$minute" "${REDCAR_CONFIG_GREETING:-Hello}" "$minute" "$minute"
