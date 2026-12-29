#!/usr/bin/env bash
# =============================================================================
# 10-autodeploy.sh - desabilita auto-deploy de forma compativel com apps
# =============================================================================
# MODERN (EAP 6/7, WildFly):
#   - deployment-scanner: scan-enabled=false (ou scan-interval=86400000 quando
#     o schema nao declara scan-enabled) + auto-deploy-* = false
#   - como scanner desabilitado nao faz boot-deploy de arquivos em
#     standalone/deployments, os deployments existentes sao migrados para o
#     content repository (standalone/data/content) e registrados em
#     <deployments> no standalone*.xml - exatamente como um deploy via CLI.
#     Assim o app continua subindo, mas nao ha mais auto-deploy em runtime.
# LEGACY (EAP 5 / AS 5-6):
#   - remove hdscanner-jboss-beans.xml de cada profile (server/*/deploy)
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"

MOD="10-autodeploy"
JH="$SHIELD_JBOSS_HOME"
DRY="0"
shield_is_dry_run && DRY="1"

if [[ "$SHIELD_FAMILY" == "legacy" ]]; then
  found=0; changed=0
  for prof in "$JH"/server/*; do
    [[ -d "$prof" ]] || continue
    hs="$prof/deploy/hdscanner-jboss-beans.xml"
    if [[ -f "$hs" ]]; then
      found=1
      if [[ "$DRY" == "1" ]]; then
        shield_log "dry-run: removeria $hs"
      else
        shield_remove_path "$hs"
      fi
      changed=1
    fi
  done
  if [[ "$changed" == "1" ]]; then
    if [[ "$DRY" == "1" ]]; then
      shield_status "$MOD" "would-apply" "removeria hdscanner-jboss-beans.xml"
    else
      shield_status "$MOD" "applied" "hdscanner removido (auto-deploy em runtime desabilitado)"
    fi
  else
    shield_status "$MOD" "skipped" "hdscanner-jboss-beans.xml ausente (ja desabilitado)"
  fi
  exit 0
fi

# -----------------------------------------------------------------------------
# MODERN
# -----------------------------------------------------------------------------
configs=()
for f in "$JH"/standalone/configuration/standalone*.xml "$JH"/domain/configuration/domain.xml; do
  [[ -f "$f" ]] && configs+=("$f")
done

scanner_found=0
scanner_changed=0
scanner_notes=""

for f in "${configs[@]}"; do
  grep -q '<deployment-scanner' "$f" || continue
  scanner_found=1

  # Caminho customizado de deployment: nao sabemos migrar com seguranca.
  if [[ "$f" == */standalone/configuration/* ]]; then
    while IFS= read -r p; do
      [[ -z "$p" ]] && continue
      if [[ "$p" != "deployments" ]]; then
        shield_err "deployment-scanner com path='$p' em $f. A migracao automatica cobre apenas path='deployments' (relative-to='jboss.server.base.dir'). Ajuste a configuracao ou exclua o modulo 10 explicitamente."
        exit 1
      fi
    done < <(shield_xml_get_attr_values "$f" "deployment-scanner" "path")
    while IFS= read -r rt; do
      [[ -z "$rt" ]] && continue
      if [[ "$rt" != "jboss.server.base.dir" ]]; then
        shield_err "deployment-scanner com relative-to='$rt' em $f (suportado apenas jboss.server.base.dir)."
        exit 1
      fi
    done < <(shield_xml_get_attr_values "$f" "deployment-scanner" "relative-to")
  fi

  ver="$(shield_subsystem_version "$f" 'urn:jboss:domain:deployment-scanner:')"
  xsd="$(shield_xsd_find "$JH" 'deployment-scanner' "$ver" || true)"
  attrs=""
  if [[ -n "$xsd" ]]; then
    if shield_xsd_has_attr "$xsd" "scan-enabled"; then
      attrs="scan-enabled=false"
    else
      shield_warn "schema $xsd nao declara scan-enabled; usando scan-interval=86400000"
      attrs="scan-interval=86400000"
    fi
    for a in auto-deploy-zipped auto-deploy-exploded auto-deploy-xml; do
      if shield_xsd_has_attr "$xsd" "$a"; then
        attrs="$attrs $a=false"
      fi
    done
  else
    shield_warn "schema do deployment-scanner nao encontrado em $JH/docs/schema (versao '$ver'); aplicando atributos padrao EAP6+/WildFly"
    attrs="scan-enabled=false auto-deploy-zipped=false auto-deploy-exploded=false auto-deploy-xml=false"
  fi

  # idempotencia: se todas as tags ja estao com scan-enabled=false, nao reescreve
  if shield_xml_tags_have_attr "$f" deployment-scanner scan-enabled false; then
    continue
  fi
  if [[ -n "$xsd" ]] && ! shield_xsd_has_attr "$xsd" "scan-enabled" \
     && grep -q 'scan-interval="86400000"' "$f" && ! grep -q 'scan-enabled="true"' "$f"; then
    continue
  fi

  before="$(sha1sum "$f" | awk '{print $1}')"
  if [[ "$DRY" == "1" ]]; then
    shield_log "dry-run: aplicaria em $f: deployment-scanner -> $attrs"
    scanner_changed=1
    continue
  fi
  shield_backup_path "$f"
  if ! shield_xml_set_attrs "$f" "deployment-scanner" "$attrs"; then
    exit 1
  fi
  after="$(sha1sum "$f" | awk '{print $1}')"
  if [[ "$before" != "$after" ]]; then
    scanner_changed=1
  fi
done
if [[ "$scanner_found" == "1" && "$DRY" != "1" ]]; then
  scanner_notes="configs_alterados=$scanner_changed"
fi

# -----------------------------------------------------------------------------
# Migracao dos deployments (standalone) para o content repository
# -----------------------------------------------------------------------------
DEPDIR="$JH/standalone/deployments"
migrated=0
migrated_names=""

if [[ -d "$DEPDIR" ]]; then
  entries=()
  while IFS= read -r -d '' p; do
    base="${p##*/}"
    case "$base" in
      .*|README|README.txt|README.md) continue ;;
    esac
    case "$base" in
      *.dodeploy|*.deployed|*.undeployed|*.failed|*.skipdeploy|*.isdeploying|*.pending|*.tmp) continue ;;
    esac
    entries+=("$p")
  done < <(find "$DEPDIR" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)

  if [[ "${#entries[@]}" -gt 0 ]]; then
    if [[ "$DRY" == "1" ]]; then
      shield_log "dry-run: migraria ${#entries[@]} deployment(s) de $DEPDIR para standalone/data/content"
      migrated=${#entries[@]}
      migrated_names="$(for p in "${entries[@]}"; do printf '%s,' "${p##*/}"; done)"
    else
      mkdir -p "$JH/standalone/data/content"
      chown "$SHIELD_RUNTIME_OWNER" "$JH/standalone/data" 2>/dev/null || true
      chmod 755 "$JH/standalone/data" 2>/dev/null || true

      NAMES=()
      SHAS=()
      for p in "${entries[@]}"; do
        name="${p##*/}"
        src="$p"
        tmpzip=""
        if [[ -d "$p" ]]; then
          if [[ "${SHIELD_MIGRATE_EXPLODED:-1}" != "1" ]]; then
            shield_err "deployment explodido '$name' encontrado e SHIELD_MIGRATE_EXPLODED!='1'. Com o scanner desabilitado ele NAO subiria; use SHIELD_MIGRATE_EXPLODED=1 (empacota em zip via jar) ou trate manualmente."
            exit 1
          fi
          jar_cmd="$(command -v jar || true)"
          if [[ -z "$jar_cmd" ]]; then
            shield_err "jar nao encontrado: necessario para empacotar deployment explodido '$name'"
            exit 1
          fi
          tmpzip="$(mktemp "$(shield_tmpdir)/shield-deploy.XXXXXX")"
          if ! ( cd "$p" && "$jar_cmd" cfM "$tmpzip" . ); then
            rm -f "$tmpzip"
            shield_err "falha ao empacotar deployment explodido: $p"
            exit 1
          fi
          src="$tmpzip"
        fi
        sha="$(sha1sum "$src" | awk '{print $1}')"
        pfx="${sha:0:2}"; rest="${sha:2}"
        cdir="$JH/standalone/data/content/$pfx/$rest"
        mkdir -p "$cdir"
        if [[ ! -f "$cdir/content" ]]; then
          cp "$src" "$cdir/content.shield-tmp"
          mv "$cdir/content.shield-tmp" "$cdir/content"
        fi
        rm -f "${tmpzip:-}"
        NAMES+=("$name")
        SHAS+=("$sha")
        shield_log "deployment '$name' migrado para content repo sha1=$sha"
      done

      # Registra as entradas em todos os standalone*.xml (todos compartilham
      # o mesmo diretorio standalone/deployments por padrao)
      for cf in "$JH"/standalone/configuration/standalone*.xml; do
        [[ -f "$cf" ]] || continue
        for i in "${!NAMES[@]}"; do
          name="${NAMES[$i]}"
          sha="${SHAS[$i]}"
          esc="$(printf '%s' "$name" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g')"
          if grep -q "<deployment name=\"$esc\"" "$cf"; then
            continue
          fi
          shield_backup_path "$cf"
          if ! shield_add_deployment_entry "$cf" "$esc" "$sha"; then
            shield_err "falha ao registrar deployment '$name' em $cf"
            exit 1
          fi
        done
      done

      # Remove arquivos originais e markers (agora o conteudo vive no repo)
      for p in "${entries[@]}"; do
        name="${p##*/}"
        shield_remove_path "$p"
        rm -f "$DEPDIR/$name.dodeploy" "$DEPDIR/$name.deployed" "$DEPDIR/$name.undeployed" \
              "$DEPDIR/$name.failed" "$DEPDIR/$name.skipdeploy" "$DEPDIR/$name.isdeploying" \
              "$DEPDIR/$name.pending" "$DEPDIR/$name.tmp"
      done

      migrated="${#entries[@]}"
      migrated_names="$(IFS=,; echo "${NAMES[*]}")"
    fi
  fi
fi

if [[ "$DRY" == "1" ]]; then
  if [[ "$scanner_changed" == "1" || "$migrated" -gt 0 ]]; then
    shield_status "$MOD" "would-apply" "scanner=$scanner_found migraria=$migrated"
  else
    shield_status "$MOD" "skipped" "already-hardened"
  fi
  exit 0
fi

if [[ "$scanner_changed" == "1" || "$migrated" -gt 0 ]]; then
  detail="scanner=$scanner_found $scanner_notes migrados=$migrated"
  [[ -n "$migrated_names" ]] && detail="$detail [$migrated_names]"
  shield_status "$MOD" "applied" "$detail"
elif [[ "$scanner_found" == "1" ]]; then
  shield_status "$MOD" "skipped" "already-hardened"
else
  shield_status "$MOD" "skipped" "sem deployment-scanner na configuracao"
fi
exit 0
