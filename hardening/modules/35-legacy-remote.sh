#!/usr/bin/env bash
# =============================================================================
# 35-legacy-remote.sh (perfil strict) - remove superficies remotas tambem
#   - httpha-invoker.sar / http-invoker.sar (HTTP invoker, EJB remoto via HTTP)
#   - jmx-invoker-service.xml (JMX remoto via RMI)
#   - deploy/jboss-web.deployer/ROOT.war (pagina default do JBoss)
# Impacto: clientes remotos de EJB que usem HTTP invoker deixam de funcionar.
# Na duvida, valide antes; o perfil baseline NAO remove estes itens.
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"
MOD="35-legacy-remote"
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
    "deploy/httpha-invoker.sar" \
    "deploy/https-invoker.sar" \
    "deploy/http-invoker.sar" \
    "deploy/jmx-invoker-service.xml" \
    "deploy/jboss-web.deployer/ROOT.war"; do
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
  shield_status "$MOD" "skipped" "itens ausentes (ja removidos)"
fi
exit 0
