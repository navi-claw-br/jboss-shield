#!/usr/bin/env bash
# =============================================================================
# 90-verify.sh - valida os controles no estado final da imagem (fail-closed).
# Qualquer FAIL faz o build retornar erro (exit 1).
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"
MOD="90-verify"
JH="$SHIELD_JBOSS_HOME"

fails=0; warns=0; oks=0
ok()   { oks=$((oks + 1)); shield_log "VERIFY OK: $*"; }
warn() { warns=$((warns + 1)); shield_warn "VERIFY WARN: $*"; }
fail() { fails=$((fails + 1)); shield_err "VERIFY FAIL: $*"; }

if shield_is_dry_run; then
  shield_status "$MOD" "skipped" "dry-run"
  exit 0
fi

# -----------------------------------------------------------------------------
# Credenciais default conhecidas
# -----------------------------------------------------------------------------
PATTERN='^[[:space:]]*(admin|jmx|web-console|ejb|remote|user)[[:space:]]*=[[:space:]]*(admin|password|jmx|web-console|manager|changeme|secret)[[:space:]]*$'
credfiles=()
if [[ "$SHIELD_FAMILY" == "modern" ]]; then
  for f in \
    "$JH/standalone/configuration/mgmt-users.properties" \
    "$JH/standalone/configuration/application-users.properties" \
    "$JH/domain/configuration/mgmt-users.properties" \
    "$JH/domain/configuration/application-users.properties"; do
    [[ -f "$f" ]] && credfiles+=("$f")
  done
else
  for f in "$JH"/server/*/conf/props/*.properties "$JH"/conf/props/*.properties; do
    [[ -f "$f" ]] && credfiles+=("$f")
  done
fi
weakcred=0
for f in "${credfiles[@]}"; do
  if grep -Eq "$PATTERN" "$f"; then
    fail "credencial default ativa em $f"
    weakcred=1
  fi
done
[[ "$weakcred" == "0" ]] && ok "sem credenciais default conhecidas"

# -----------------------------------------------------------------------------
# Caminhos que devem estar travados (espelha o modulo 40)
# -----------------------------------------------------------------------------
lock_targets=()

if [[ "$SHIELD_FAMILY" == "modern" ]]; then
  # --- deployment-scanner ---
  for f in "$JH"/standalone/configuration/standalone*.xml "$JH"/domain/configuration/domain.xml; do
    [[ -f "$f" ]] || continue
    if grep -q '<deployment-scanner' "$f"; then
      if shield_xml_tags_have_attr "$f" deployment-scanner scan-enabled false; then
        ok "deployment-scanner desabilitado: ${f##*/}"
      elif grep -q 'scan-interval="86400000"' "$f" && ! grep -q 'scan-enabled="true"' "$f"; then
        warn "deployment-scanner sem attr scan-enabled; fallback scan-interval=86400000: $f"
      else
        fail "deployment-scanner potencialmente ativo em $f"
      fi
    fi

    # --- admin console ---
    for tag in http-interface https-interface; do
      shield_xml_tags_have_attr "$f" "$tag" console-enabled false
      rc=$?
      if [[ "$rc" -eq 0 ]]; then
        ok "console desabilitado ($tag): ${f##*/}"
      elif [[ "$rc" -eq 2 ]]; then
        :
      else
        fail "console nao confirmado desabilitado ($tag) em $f"
      fi
    done

    # --- integridade do content repo dos deployments em standalone*.xml ---
    if [[ "$f" == */standalone/configuration/* ]]; then
      while IFS= read -r sha; do
        [[ -z "$sha" ]] && continue
        cfile="$JH/standalone/data/content/${sha:0:2}/${sha:2}/content"
        if [[ -f "$cfile" ]]; then
          ok "content sha1=$sha presente ($(basename "$f"))"
        else
          fail "content repo sem sha1=$sha referenciado por $f ($cfile)"
        fi
      done < <(grep -o 'sha1="[0-9a-f]\{40\}"' "$f" 2>/dev/null | sed 's/^sha1="//; s/"$//')
    fi
  done

  # --- nao pode sobrar conteudo deployavel no diretorio com scanner desligado ---
  DEPDIR="$JH/standalone/deployments"
  if [[ -d "$DEPDIR" ]]; then
    leftover=0; names=""
    while IFS= read -r -d '' p; do
      base="${p##*/}"
      case "$base" in
        .*|README|README.txt|README.md) continue ;;
      esac
      case "$base" in
        *.dodeploy|*.deployed|*.undeployed|*.failed|*.skipdeploy|*.isdeploying|*.pending|*.tmp) continue ;;
      esac
      leftover=$((leftover + 1)); names="${names}${base} "
    done < <(find "$DEPDIR" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
    if [[ "$leftover" -gt 0 ]]; then
      fail "deployments remanescentes em $DEPDIR com auto-deploy desligado (nao subiriam): $names"
    else
      ok "diretorio deployments sem conteudo deployavel"
    fi
  fi

  lock_targets=(
    "$JH/bin"
    "$JH/modules"
    "$JH/bundles"
    "$JH/appclient"
    "$JH/docs"
    "$JH/standalone/deployments"
    "$JH/welcome-content"
  )
  for f in "$JH/jboss-modules.jar" "$JH/LICENSE.txt" "$JH/copyright.txt" "$JH/README.txt" "$JH/version.txt"; do
    [[ -f "$f" ]] && lock_targets+=("$f")
  done
else
  # ---------------- LEGACY ----------------
  for prof in "$JH"/server/*; do
    [[ -d "$prof" ]] || continue
    if [[ -f "$prof/deploy/hdscanner-jboss-beans.xml" ]]; then
      fail "hdscanner-jboss-beans.xml presente em ${prof##*/} (auto-deploy ativo)"
    else
      ok "hdscanner ausente (${prof##*/})"
    fi
    for rel in "deploy/jmx-console.war" "deploy/management/console-mgr.sar" "deploy/management/web-console.war" "deploy/management/jmx-console.war"; do
      if [[ -e "$prof/$rel" ]]; then
        fail "console web presente: $prof/$rel"
      fi
    done
    if [[ "$SHIELD_PROFILE" == "strict" ]]; then
      for rel in "deploy/httpha-invoker.sar" "deploy/https-invoker.sar" "deploy/http-invoker.sar" "deploy/jmx-invoker-service.xml" "deploy/jboss-web.deployer/ROOT.war"; do
        if [[ -e "$prof/$rel" ]]; then
          fail "superficie remota presente (strict): $prof/$rel"
        fi
      done
    fi
    lock_targets+=("$prof/conf" "$prof/lib")
  done
  ok "consoles legacy ausentes"
  lock_targets=("$JH/bin" "$JH/lib" "$JH/common" "$JH/conf" "${lock_targets[@]}")
fi

# -----------------------------------------------------------------------------
# Filesystem lock
# -----------------------------------------------------------------------------
if [[ "${SHIELD_RUNTIME_UID:-0}" == "0" ]]; then
  if [[ "$SHIELD_PROFILE" == "strict" && "${SHIELD_ALLOW_ROOT_RUNTIME:-0}" != "1" ]]; then
    fail "runtime root: lock de filesystem ineficaz (use usuario nao-root)"
  else
    warn "runtime root: lock de filesystem ineficaz contra o proprio processo"
  fi
else
  writable=0
  for p in "${lock_targets[@]}"; do
    [[ -e "$p" ]] || continue
    w="$(find "$p" \( -type d -o -type f \) -perm /222 2>/dev/null | head -n 3 || true)"
    if [[ -n "$w" ]]; then
      fail "caminho ainda gravavel pelo runtime: $p ($(printf '%s' "$w" | tr '\n' ' '))"
      writable=1
    fi
  done
  # content repo: raiz e prefixos precisam ser gravaveis (exigencia do WildFly);
  # os hashes/diretorios de conteudo (mindepth 2) devem estar travados.
  for c in "$JH/standalone/data/content" "$JH/domain/data/content"; do
    [[ -d "$c" ]] || continue
    cw="$(find "$c" -mindepth 2 \( -type d -o -type f \) -perm /222 2>/dev/null | head -n 3 || true)"
    if [[ -n "$cw" ]]; then
      fail "content repo com hashes gravaveis pelo runtime: $c ($(printf '%s' "$cw" | tr '\n' ' '))"
      writable=1
    fi
  done

  # config dirs: diretorio precisa ser gravavel pelo runtime (logging/history),
  # com sticky, e XMLs/credenciais nao podem ter escrita.
  for cd in "$JH/standalone/configuration" "$JH/domain/configuration"; do
    [[ -d "$cd" ]] || continue
    if [[ "$(stat -c '%a' "$cd" 2>/dev/null)" != "1775" ]]; then
      fail "config dir sem modo 1775 (sticky+gravavel p/ runtime): $cd ($(stat -c '%a' "$cd" 2>/dev/null))"
      writable=1
    fi
    cw="$(find "$cd" -maxdepth 1 -type f \( -name '*.xml' -o -name '*.keystore' -o -name '*.jks' -o -name '*.p12' -o -name 'mgmt-users.properties' -o -name 'mgmt-groups.properties' -o -name 'application-users.properties' -o -name 'application-roles.properties' \) -perm /222 2>/dev/null | head -n 3 || true)"
    if [[ -n "$cw" ]]; then
      fail "config/credenciais gravaveis pelo runtime em $cd ($(printf '%s' "$cw" | tr '\n' ' '))"
      writable=1
    fi
  done
  [[ "$writable" == "0" ]] && ok "filesystem lock verificado (bin/modules/deployments/config-xml/content-hashes sem escrita)"
fi

# -----------------------------------------------------------------------------
# Resultado
# -----------------------------------------------------------------------------
if [[ "$fails" -gt 0 ]]; then
  shield_status "$MOD" "failed" "fails=$fails warns=$warns"
  exit 1
fi
shield_status "$MOD" "applied" "ok=$oks warns=$warns"
exit 0
