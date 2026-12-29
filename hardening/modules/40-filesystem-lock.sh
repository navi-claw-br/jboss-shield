#!/usr/bin/env bash
# =============================================================================
# 40-filesystem-lock.sh - trava escrita em bin/, modules/, conf/ e no diretorio
# de deployments/content. Os arquivos passam a ser root:root sem bit de escrita
# para ninguem (444/555, preservando bits de execucao). O runtime continua
# lendo normalmente, mas nao consegue alterar configuracao nem plantar artefato.
# Diretorios volateis (standalone/data em geral, tmp, log) continuam gravaveis.
# =============================================================================
set -uo pipefail
source "${SHIELD_TOOLKIT_DIR}/lib/common.sh"
MOD="40-filesystem-lock"
JH="$SHIELD_JBOSS_HOME"
DRY=0; shield_is_dry_run && DRY=1

if [[ "${SHIELD_RUNTIME_UID:-0}" == "0" ]]; then
  shield_warn "runtime user e root (uid 0): o lock de permissoes nao impede escrita pelo processo do JBoss. Use usuario nao-root (recomendado) ou readOnlyRootFilesystem no k8s/OpenShift."
fi

lock_path() {
  local p="$1"
  [[ -e "$p" && ! -L "$p" ]] || return 0
  if [[ "$DRY" == "1" ]]; then
    shield_log "dry-run: lock $p"
    return 0
  fi
  find "$p" \( -type d -o -type f \) -exec chown root:root {} + 2>/dev/null || true
  find "$p" -type d -exec chmod 555 {} + 2>/dev/null || true
  find "$p" -type f -exec chmod a-w,a+r {} + 2>/dev/null || true
}

targets=()
if [[ "$SHIELD_FAMILY" == "modern" ]]; then
  targets=(
    "$JH/bin"
    "$JH/modules"
    "$JH/bundles"
    "$JH/appclient"
    "$JH/docs"
    "$JH/standalone/deployments"
    "$JH/welcome-content"
  )
  for f in "$JH/jboss-modules.jar" "$JH/LICENSE.txt" "$JH/copyright.txt" "$JH/README.txt" "$JH/version.txt"; do
    [[ -f "$f" ]] && targets+=("$f")
  done
else
  targets=("$JH/bin" "$JH/lib" "$JH/common" "$JH/conf")
  for prof in "$JH"/server/*; do
    [[ -d "$prof" ]] || continue
    targets+=("$prof/conf" "$prof/lib")
    if [[ "${SHIELD_LOCK_LEGACY_DEPLOY:-0}" == "1" ]]; then
      targets+=("$prof/deploy")
    fi
  done
fi

# WildFly valida que content/<prefixo> seja gravavel ate para LEITURA
# (ContentRepositoryImpl.getDeploymentHashDir -> validateDir). Portanto:
#   - raiz content/ e diretorios de prefixo ficam root:<gid runtime> 1775 (sticky);
#   - diretorios de hash (conteudo em si) e arquivos ficam root:root sem escrita.
# O sticky impede que o runtime apague/renomeie os hashes existentes.
lock_content_repo() {
  local c="$1" d h
  [[ -d "$c" ]] || return 0
  if [[ "$DRY" == "1" ]]; then
    shield_log "dry-run: content repo (raiz/prefixos sticky, hashes travados): $c"
    return 0
  fi
  chown "root:${SHIELD_RUNTIME_GROUP}" "$c" 2>/dev/null || true
  chmod 1775 "$c" 2>/dev/null || true
  for d in "$c"/*; do
    [[ -d "$d" && ! -L "$d" ]] || continue
    chown "root:${SHIELD_RUNTIME_GROUP}" "$d" 2>/dev/null || true
    chmod 1775 "$d" 2>/dev/null || true
    for h in "$d"/*; do
      [[ -e "$h" && ! -L "$h" ]] || continue
      lock_path "$h"
    done
  done
}

# Configuracao: WildFly escreve logging.properties e standalone_xml_history em
# standalone/configuration durante o boot. Entao o DIRETORIO segue gravavel
# pelo runtime (sticky root:<gid> 1775 - impede apagar/renomear os arquivos
# travados), enquanto os XMLs de configuracao e credenciais ficam 444 root.
lock_config_dir() {
  local dir="$1" f
  [[ -d "$dir" && ! -L "$dir" ]] || return 0
  if [[ "$DRY" == "1" ]]; then
    shield_log "dry-run: config dir sticky + XML/credenciais travados: $dir"
    return 0
  fi
  chown "root:${SHIELD_RUNTIME_GROUP}" "$dir" 2>/dev/null || true
  chmod 1775 "$dir" 2>/dev/null || true
  for f in "$dir"/*.xml "$dir"/*.keystore "$dir"/*.jks "$dir"/*.p12 \
           "$dir"/mgmt-users.properties "$dir"/mgmt-groups.properties \
           "$dir"/application-users.properties "$dir"/application-roles.properties; do
    [[ -e "$f" && ! -L "$f" ]] || continue
    lock_path "$f"
  done
}

locked=0
for p in "${targets[@]}"; do
  [[ -e "$p" ]] || continue
  lock_path "$p"
  locked=$((locked + 1))
done
if [[ "$SHIELD_FAMILY" == "modern" ]]; then
  for c in "$JH/standalone/data/content" "$JH/domain/data/content"; do
    if [[ -d "$c" ]]; then
      lock_content_repo "$c"
      locked=$((locked + 1))
    fi
  done
  for d in "$JH/standalone/configuration" "$JH/domain/configuration"; do
    if [[ -d "$d" ]]; then
      lock_config_dir "$d"
      locked=$((locked + 1))
    fi
  done
fi

if [[ "$locked" -eq 0 ]]; then
  shield_status "$MOD" "skipped" "nenhum caminho encontrado"
elif [[ "$DRY" == "1" ]]; then
  shield_status "$MOD" "would-apply" "travaria $locked caminho(s)"
else
  shield_status "$MOD" "applied" "caminhos_travados=$locked runtime_uid=${SHIELD_RUNTIME_UID}"
fi
exit 0
