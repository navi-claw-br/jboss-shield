#!/usr/bin/env bash
# =============================================================================
# 30-legacy-console.sh - remove consoles administrativas do EAP 5 / AS 5-6
#   jmx-console.war e management/console-mgr.sar (web-console)
# Mantem o app (deploy/) intacto.
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"
MOD="30-legacy-console"
JH="$SHIELD_JBOSS_HOME"
DRY=0; shield_is_dry_run && DRY=1

if [[ "$SHIELD_FAMILY" != "legacy" ]]; then
  shield_status "$MOD" "skipped" "nao-aplicavel-a-modern"
  exit 0
fi

removed=0
detail=""

for prof in "$JH"/server/*; do
  [[ -d "$prof" ]] || continue
  for rel in \
    "deploy/jmx-console.war" \
    "deploy/management/console-mgr.sar" \
    "deploy/management/web-console.war" \
    "deploy/management/jmx-console.war"; do
    target="$prof/$rel"
    if [[ -e "$target" || -L "$target" ]]; then
      if [[ "$DRY" == "1" ]]; then
        shield_log "dry-run: removeria $target"
      else
        shield_remove_path "$target"
      fi
      removed=$((removed + 1))
      detail="${detail}${prof##*/}:${rel##*/} "
    fi
  done
done

if [[ "$removed" -gt 0 ]]; then
  if [[ "$DRY" == "1" ]]; then
    shield_status "$MOD" "would-apply" "removeria $removed item(ns): $detail"
  else
    shield_status "$MOD" "applied" "removidos=$removed [$detail]"
  fi
else
  shield_status "$MOD" "skipped" "consoles ausentes (ja removidas)"
fi
exit 0
