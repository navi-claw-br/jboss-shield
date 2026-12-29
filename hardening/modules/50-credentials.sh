#!/usr/bin/env bash
# =============================================================================
# 50-credentials.sh - remove contas default/fracas conhecidas dos properties.
# Nao inventa usuarios nem apaga usuarios legitimamente criados pela esteira
# (hashes arbitrarios em mgmt-users.properties sao preservados).
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"
MOD="50-credentials"
JH="$SHIELD_JBOSS_HOME"
DRY=0; shield_is_dry_run && DRY=1

PATTERN='^[[:space:]]*(admin|jmx|web-console|ejb|remote|user)[[:space:]]*=[[:space:]]*(admin|password|jmx|web-console|manager|changeme|secret)[[:space:]]*$'

files=()
if [[ "$SHIELD_FAMILY" == "modern" ]]; then
  for f in \
    "$JH/standalone/configuration/mgmt-users.properties" \
    "$JH/standalone/configuration/application-users.properties" \
    "$JH/domain/configuration/mgmt-users.properties" \
    "$JH/domain/configuration/application-users.properties"; do
    [[ -f "$f" ]] && files+=("$f")
  done
else
  for f in "$JH"/server/*/conf/props/*.properties "$JH"/conf/props/*.properties; do
    [[ -f "$f" ]] && files+=("$f")
  done
fi

removed=0
detail=""
for f in "${files[@]}"; do
  if grep -Eq "$PATTERN" "$f"; then
    n="$(grep -Ec "$PATTERN" "$f")"
    if [[ "$DRY" == "1" ]]; then
      shield_log "dry-run: removeria $n conta(s) default de $f"
    else
      shield_backup_path "$f"
      tmp="${f}.shield-tmp.$$"
      sed -E "/$PATTERN/d" "$f" > "$tmp" && cat "$tmp" > "$f"
      rm -f "$tmp"
    fi
    removed=$((removed + n))
    detail="${detail}${f##*/}($n) "
  fi
done

if [[ "$removed" -gt 0 ]]; then
  if [[ "$DRY" == "1" ]]; then
    shield_status "$MOD" "would-apply" "removeria=$removed [$detail]"
  else
    shield_status "$MOD" "applied" "removidas=$removed [$detail]"
  fi
else
  shield_status "$MOD" "skipped" "nenhuma credencial default conhecida"
fi
exit 0
