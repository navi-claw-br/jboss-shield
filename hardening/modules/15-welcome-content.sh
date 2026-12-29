#!/usr/bin/env bash
# =============================================================================
# 15-welcome-content.sh - remove a pagina default do WildFly/EAP (fingerprint)
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"
MOD="15-welcome-content"
JH="$SHIELD_JBOSS_HOME"
DRY=0; shield_is_dry_run && DRY=1

if [[ "$SHIELD_FAMILY" != "modern" ]]; then
  shield_status "$MOD" "skipped" "nao-aplicavel-a-legacy"
  exit 0
fi

dir="$JH/welcome-content"
if [[ ! -d "$dir" ]]; then
  shield_status "$MOD" "skipped" "welcome-content-ausente"
  exit 0
fi
count="$(find "$dir" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$count" == "0" ]]; then
  shield_status "$MOD" "skipped" "already-empty"
  exit 0
fi
if [[ "$DRY" == "1" ]]; then
  shield_status "$MOD" "would-apply" "removeria $count itens de welcome-content"
  exit 0
fi
find "$dir" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
shield_status "$MOD" "applied" "welcome-content esvaziado ($count itens)"
exit 0
