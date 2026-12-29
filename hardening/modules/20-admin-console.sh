#!/usr/bin/env bash
# =============================================================================
# 20-admin-console.sh - desabilita o admin console (HAL) no management interface
# EAP 6+/WildFly: http-interface/https-interface console-enabled="false"
# Mantem a API de management (jboss-cli/health) funcionando.
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"
MOD="20-admin-console"
JH="$SHIELD_JBOSS_HOME"
DRY=0; shield_is_dry_run && DRY=1

if [[ "$SHIELD_FAMILY" != "modern" ]]; then
  shield_status "$MOD" "skipped" "nao-aplicavel-a-legacy"
  exit 0
fi

configs=()
for f in "$JH"/standalone/configuration/standalone*.xml "$JH"/domain/configuration/domain.xml; do
  [[ -f "$f" ]] && configs+=("$f")
done

found=0
changed=0
unsupported=0

for f in "${configs[@]}"; do
  if ! grep -qE '<(http|https)-interface' "$f"; then
    continue
  fi
  found=1

  ver="$(shield_config_root_version "$f")"
  xsd="$(shield_xsd_find "$JH" 'config' "$ver" || true)"
  if [[ -z "$xsd" ]] || ! shield_xsd_has_attr "$xsd" "console-enabled"; then
    shield_warn "schema de configuracao '$ver' ($xsd) nao declara console-enabled; console NAO foi alterado em $f"
    unsupported=$((unsupported + 1))
    continue
  fi

  # idempotencia: so reescreve se alguma interface nao esta com console-enabled=false
  needs=0
  for tag in http-interface https-interface; do
    shield_xml_tags_have_attr "$f" "$tag" console-enabled false
    rc=$?
    if [[ "$rc" -eq 1 ]]; then needs=1; fi
  done
  if [[ "$needs" -eq 0 ]]; then
    continue
  fi

  before="$(sha1sum "$f" | awk '{print $1}')"
  if [[ "$DRY" == "1" ]]; then
    shield_log "dry-run: aplicaria console-enabled=false em $f"
    changed=1
    continue
  fi
  shield_backup_path "$f"
  for tag in http-interface https-interface; do
    if grep -q "<$tag" "$f"; then
      if ! shield_xml_set_attrs "$f" "$tag" "console-enabled=false"; then
        exit 1
      fi
    fi
  done
  after="$(sha1sum "$f" | awk '{print $1}')"
  [[ "$before" != "$after" ]] && changed=1
done

if [[ "$found" == "0" ]]; then
  shield_status "$MOD" "skipped" "sem management-interfaces"
elif [[ "$changed" == "1" ]]; then
  detail="console-enabled=false configs=$changed"
  [[ "$unsupported" -gt 0 ]] && detail="$detail nao-suportados=$unsupported"
  if [[ "$DRY" == "1" ]]; then
    shield_status "$MOD" "would-apply" "$detail"
  else
    shield_status "$MOD" "applied" "$detail"
  fi
elif [[ "$unsupported" -gt 0 ]]; then
  shield_status "$MOD" "skipped" "schema-sem-suporte-console-enabled"
else
  shield_status "$MOD" "skipped" "already-hardened"
fi
exit 0
