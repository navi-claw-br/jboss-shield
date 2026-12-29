#!/usr/bin/env bash
# =============================================================================
# jboss-shield - apply.sh
# Orquestrador de hardening: detecta a instalacao JBoss, executa os modulos
# selecionados (perfil baseline/strict ou lista customizada) e ao final roda
# a verificacao (90-verify). Build falha (exit != 0) se um modulo ou a
# verificacao falhar: fail-closed.
# =============================================================================
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SHIELD_TOOLKIT_DIR="$SELF_DIR"
# shellcheck source=lib/common.sh
source "$SELF_DIR/lib/common.sh"

usage() {
  cat <<'EOF'
Uso: apply.sh [opcoes]

  --profile <baseline|strict|none>  Perfil de hardening (default: baseline)
  --modules "a,b,c"                  Lista explicita de modulos (sobrepoe o perfil)
  --jboss-home <dir>                 JBOSS_HOME (default: env JBOSS_HOME ou autodeteccao)
  --runtime-user <user|uid[:gid]>    Usuario que executara o JBoss (default: dono do JBOSS_HOME)
  --runtime-group <gid|grupo>        Grupo do usuario de runtime (opcional)
  --allow-root-runtime               Permite runtime como root (perfil strict falha sem isso)
  --require-runtime-user             Exige --runtime-user (usado pelo Dockerfile)
  --backup-dir <dir>                 Copia arquivos alterados/removidos para <dir>
  --dry-run                          Mostra o plano sem alterar arquivos
  --skip-verify                      Nao executa o modulo 90-verify

Variaveis de ambiente equivalentes: SHIELD_PROFILE, SHIELD_MODULES,
SHIELD_RUNTIME_USER, SHIELD_JBOSS_HOME_ARG, SHIELD_MIGRATE_EXPLODED (0|1),
SHIELD_LOCK_LEGACY_DEPLOY (0|1), SHIELD_ALLOW_ROOT_RUNTIME (0|1),
SHIELD_REQUIRE_RUNTIME_USER (0|1), SHIELD_BASE_IMAGE (metadado do manifesto).
EOF
}

PROFILE="${SHIELD_PROFILE:-baseline}"
MODULES_ARG="${SHIELD_MODULES:-}"
JBOSS_HOME_ARG="${SHIELD_JBOSS_HOME_ARG:-${SHIELD_JBOSS_HOME:-}}"
RUNTIME_USER_ARG="${SHIELD_RUNTIME_USER:-}"
RUNTIME_GROUP_ARG=""
ALLOW_ROOT_RUNTIME="${SHIELD_ALLOW_ROOT_RUNTIME:-0}"
REQUIRE_RUNTIME_USER="${SHIELD_REQUIRE_RUNTIME_USER:-0}"
DRY_RUN=0
NO_VERIFY=0
BACKUP_DIR="${SHIELD_BACKUP_DIR:-}"

export SHIELD_MIGRATE_EXPLODED="${SHIELD_MIGRATE_EXPLODED:-1}"
export SHIELD_LOCK_LEGACY_DEPLOY="${SHIELD_LOCK_LEGACY_DEPLOY:-0}"
export SHIELD_REPORT="${SHIELD_REPORT:-$SELF_DIR/manifest.txt}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)              PROFILE="$2"; shift 2 ;;
    --modules)              MODULES_ARG="$2"; shift 2 ;;
    --jboss-home)           JBOSS_HOME_ARG="$2"; shift 2 ;;
    --runtime-user)         RUNTIME_USER_ARG="$2"; shift 2 ;;
    --runtime-group)        RUNTIME_GROUP_ARG="$2"; shift 2 ;;
    --allow-root-runtime)   ALLOW_ROOT_RUNTIME=1; shift ;;
    --require-runtime-user) REQUIRE_RUNTIME_USER=1; shift ;;
    --backup-dir)           BACKUP_DIR="$2"; shift 2 ;;
    --dry-run)              DRY_RUN=1; shift ;;
    --skip-verify)          NO_VERIFY=1; shift ;;
    -h|--help)              usage; exit 0 ;;
    *) shield_err "argumento desconhecido: $1"; usage; exit 2 ;;
  esac
done

case "$PROFILE" in
  baseline) DEFAULT_MODULES="10-autodeploy 15-welcome-content 20-admin-console 30-legacy-console 50-credentials 40-filesystem-lock 90-verify" ;;
  strict)   DEFAULT_MODULES="10-autodeploy 15-welcome-content 20-admin-console 30-legacy-console 35-legacy-remote 50-credentials 40-filesystem-lock 90-verify" ;;
  none)     DEFAULT_MODULES="" ;;
  *) shield_err "perfil invalido: $PROFILE (use baseline, strict ou none)"; exit 2 ;;
esac

if [[ -n "$MODULES_ARG" ]]; then
  MODULES="$(printf '%s' "$MODULES_ARG" | tr ', ' '  ') "
else
  MODULES="$DEFAULT_MODULES"
fi
if [[ "$NO_VERIFY" -eq 0 && " $MODULES " != *" 90-verify "* ]]; then
  MODULES="$MODULES 90-verify"
fi

# -----------------------------------------------------------------------------
# JBOSS_HOME + familia
# -----------------------------------------------------------------------------
if [[ -n "${SHIELD_JBOSS_HOME:-}" && -z "$JBOSS_HOME_ARG" ]]; then
  JBOSS_HOME_ARG="$SHIELD_JBOSS_HOME"
fi
if [[ -z "$JBOSS_HOME_ARG" ]]; then
  JBOSS_HOME_ARG="$(shield_find_jboss_home)" || {
    shield_err "JBOSS_HOME nao encontrado. Informe --jboss-home ou defina JBOSS_HOME."
    exit 2
  }
fi
JBOSS_HOME_ARG="${JBOSS_HOME_ARG%/}"
if [[ ! -d "$JBOSS_HOME_ARG" ]]; then
  shield_err "JBOSS_HOME invalido: $JBOSS_HOME_ARG"
  exit 2
fi

FAMILY="$(shield_detect_family "$JBOSS_HOME_ARG")"
if [[ "$FAMILY" == "unknown" ]]; then
  shield_err "nao foi possivel detectar a familia do JBoss em $JBOSS_HOME_ARG (modern=EAP6+/WildFly, legacy=EAP5/AS5-6)"
  exit 2
fi

# -----------------------------------------------------------------------------
# Runtime user / permissoes
# -----------------------------------------------------------------------------
if [[ "$REQUIRE_RUNTIME_USER" == "1" && -z "$RUNTIME_USER_ARG" ]]; then
  shield_err "SHIELD_RUNTIME_USER vazio. Use bin/jboss-shield build (recomendado) ou --build-arg SHIELD_RUNTIME_USER='<user do base>'."
  exit 2
fi

resolve_runtime_owner() {
  local spec="$1" user group uid gid
  if [[ -z "$spec" ]]; then
    stat -c '%u:%g' "$JBOSS_HOME_ARG"
    return 0
  fi
  if [[ "$spec" == *:* ]]; then
    user="${spec%%:*}"
    group="${spec#*:}"
  else
    user="$spec"
    group="$RUNTIME_GROUP_ARG"
  fi
  if [[ "$user" =~ ^[0-9]+$ ]]; then
    uid="$user"
  else
    uid="$(id -u "$user" 2>/dev/null)" || {
      shield_err "runtime user '$user' nao existe nesta imagem"
      return 1
    }
  fi
  if [[ -z "$group" ]]; then
    gid="$(getent passwd "$uid" 2>/dev/null | awk -F: '{print $4}')"
    [[ -n "$gid" ]] || gid=0
  elif [[ "$group" =~ ^[0-9]+$ ]]; then
    gid="$group"
  else
    gid="$(getent group "$group" 2>/dev/null | awk -F: '{print $3}')" || true
    if [[ -z "$gid" ]]; then
      shield_err "runtime group '$group' nao existe nesta imagem"
      return 1
    fi
  fi
  printf '%s:%s\n' "$uid" "$gid"
}

RUNTIME_OWNER="$(resolve_runtime_owner "$RUNTIME_USER_ARG")" || exit 2
RUNTIME_UID="${RUNTIME_OWNER%%:*}"
RUNTIME_GROUP="${RUNTIME_OWNER#*:}"
if [[ -z "$RUNTIME_USER_ARG" ]]; then
  RUNTIME_USER_ARG="$(stat -c '%U' "$JBOSS_HOME_ARG")"
fi

export SHIELD_JBOSS_HOME="$JBOSS_HOME_ARG"
export SHIELD_FAMILY="$FAMILY"
export SHIELD_VERSION="$(shield_detect_version "$JBOSS_HOME_ARG")"
export SHIELD_PROFILE="$PROFILE"
export SHIELD_RUNTIME_USER="$RUNTIME_USER_ARG"
export SHIELD_RUNTIME_GROUP="$RUNTIME_GROUP"
export SHIELD_RUNTIME_UID="$RUNTIME_UID"
export SHIELD_RUNTIME_OWNER="$RUNTIME_OWNER"
export SHIELD_ALLOW_ROOT_RUNTIME="$ALLOW_ROOT_RUNTIME"
export SHIELD_DRY_RUN="$DRY_RUN"
export SHIELD_BACKUP_DIR="$BACKUP_DIR"

if [[ -n "$BACKUP_DIR" && "$DRY_RUN" != "1" ]]; then
  mkdir -p "$BACKUP_DIR"
fi

STATUS_FILE="$(mktemp "$(shield_tmpdir)/jboss-shield-status.XXXXXX")"
export SHIELD_STATUS_FILE="$STATUS_FILE"
trap 'rm -f "$STATUS_FILE"' EXIT

shield_log "JBOSS_HOME=$JBOSS_HOME_ARG family=$FAMILY profile=$PROFILE runtime=$RUNTIME_USER_ARG ($RUNTIME_OWNER)"
if [[ "$RUNTIME_UID" == "0" ]]; then
  if [[ "$PROFILE" == "strict" && "$ALLOW_ROOT_RUNTIME" != "1" ]]; then
    shield_err "runtime e root: o lock de filesystem nao protege contra o proprio processo. Rode o JBoss como usuario nao-root ou use --allow-root-runtime."
    exit 2
  fi
  shield_warn "runtime e root: controle de filesystem (modulo 40) sera ineficaz contra o proprio processo."
fi
if [[ "$DRY_RUN" == "1" ]]; then
  shield_log "modo dry-run: nenhum arquivo sera alterado"
fi

# -----------------------------------------------------------------------------
# Execucao dos modulos
# -----------------------------------------------------------------------------
overall_rc=0
for mod in $MODULES; do
  [[ -n "$mod" ]] || continue
  mod_file="$SELF_DIR/modules/${mod}.sh"
  if [[ ! -f "$mod_file" ]]; then
    shield_err "modulo nao encontrado: $mod ($mod_file)"
    exit 2
  fi
  if ! bash "$mod_file"; then
    shield_err "modulo $mod falhou"
    overall_rc=1
    break
  fi
done

# -----------------------------------------------------------------------------
# Manifesto
# -----------------------------------------------------------------------------
if [[ "$DRY_RUN" != "1" && -f "$STATUS_FILE" ]]; then
  {
    printf '# jboss-shield manifest\n'
    printf 'timestamp=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    printf 'base_image=%s\n' "${SHIELD_BASE_IMAGE:-unknown}"
    printf 'profile=%s\n' "$PROFILE"
    printf 'family=%s\n' "$FAMILY"
    printf 'version=%s\n' "${SHIELD_VERSION}"
    printf 'jboss_home=%s\n' "$JBOSS_HOME_ARG"
    printf 'runtime_user=%s\n' "$RUNTIME_USER_ARG"
    printf 'runtime_owner=%s\n' "$RUNTIME_OWNER"
    printf 'modules:\n'
    while IFS=$'\t' read -r m s d; do
      printf '  %s=%s%s\n' "$m" "$s" "${d:+ ($d)}"
    done < "$STATUS_FILE"
  } > "$SHIELD_REPORT" 2>/dev/null || shield_warn "nao foi possivel escrever o manifesto em $SHIELD_REPORT"
fi

exit "$overall_rc"
