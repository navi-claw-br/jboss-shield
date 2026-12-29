#!/usr/bin/env bash
# =============================================================================
# jboss-shield - lib/common.sh
# Funcoes comuns aos modulos de hardening.
# Dependencias: bash + coreutils + gawk/awk (sem python, jq ou xmlstarlet).
# =============================================================================
[[ -n "${_SHIELD_COMMON_LOADED:-}" ]] && return 0
_SHIELD_COMMON_LOADED=1

shield_log()  { printf '[jboss-shield] %s\n' "$*" >&2; }
shield_warn() { printf '[jboss-shield] WARN: %s\n' "$*" >&2; }
shield_err()  { printf '[jboss-shield] ERRO: %s\n' "$*" >&2; }

# shield_status <modulo> <status> [detalhe]
shield_status() {
  local mod="$1" st="$2"; shift 2 || true
  local detail="${*:-}"
  if [[ -n "${SHIELD_STATUS_FILE:-}" ]]; then
    printf '%s\t%s\t%s\n' "$mod" "$st" "$detail" >> "$SHIELD_STATUS_FILE"
  fi
  shield_log "module=$mod status=$st${detail:+ detail=$detail}"
}

shield_is_dry_run() { [[ "${SHIELD_DRY_RUN:-0}" == "1" ]]; }

# Diretorio temporario gravavel (TMPDIR pode nao existir/ser gravavel em builds)
shield_tmpdir() {
  local d="${TMPDIR:-/tmp}"
  if [[ -d "$d" && -w "$d" ]]; then printf '%s\n' "$d"; else printf '/tmp\n'; fi
}

shield_toolkit_dir() {
  printf '%s\n' "${SHIELD_TOOLKIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
}

# -----------------------------------------------------------------------------
# Deteccao de instalacao JBoss
# -----------------------------------------------------------------------------
shield_find_jboss_home() {
  local c found home
  if [[ -n "${SHIELD_JBOSS_HOME:-}" && -d "${SHIELD_JBOSS_HOME}" ]]; then
    printf '%s\n' "${SHIELD_JBOSS_HOME}"; return 0
  fi
  for c in /opt/jboss/eap /opt/eap /opt/eap7 /opt/eap74 /opt/jboss/wildfly /opt/wildfly \
           /opt/jboss-as /opt/jboss-as7 /usr/share/jbossas /usr/share/wildfly /opt/jboss \
           /usr/local/jboss /opt/jboss-eap /usr/jboss; do
    if [[ -f "$c/jboss-modules.jar" || -f "$c/bin/run.sh" || -f "$c/bin/standalone.sh" ]]; then
      printf '%s\n' "$c"; return 0
    fi
  done
  found="$(find / -maxdepth 5 -type f \( -name jboss-modules.jar -o -path '*/bin/run.sh' \) \
            -not -path '/proc/*' -not -path '/sys/*' 2>/dev/null | head -n 1 || true)"
  if [[ -z "$found" ]]; then
    return 1
  fi
  case "$found" in
    */jboss-modules.jar) home="$(dirname "$found")" ;;
    */bin/run.sh)        home="$(dirname "$(dirname "$found")")" ;;
    *)                   return 1 ;;
  esac
  printf '%s\n' "$home"
}

# modern = EAP 6/7 / WildFly (jboss-modules); legacy = EAP 5 / JBoss AS 5/6 (run.sh)
shield_detect_family() {
  local jh="$1"
  if [[ -f "$jh/jboss-modules.jar" && -f "$jh/bin/standalone.sh" ]]; then
    printf 'modern\n'; return 0
  fi
  if [[ -f "$jh/bin/run.sh" && -d "$jh/server" ]]; then
    printf 'legacy\n'; return 0
  fi
  if [[ -d "$jh/server" && ( -f "$jh/lib/jboss-main.jar" || -d "$jh/common/lib" ) ]]; then
    printf 'legacy\n'; return 0
  fi
  printf 'unknown\n'
}

shield_detect_version() {
  local jh="$1" v=""
  if [[ -f "$jh/version.txt" ]]; then
    v="$(head -n 1 "$jh/version.txt" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  fi
  if [[ -z "$v" && -f "$jh/.eap-version" ]]; then
    v="EAP $(head -n 1 "$jh/.eap-version" | tr -d '\r')"
  fi
  printf '%s\n' "${v:-unknown}"
}

# -----------------------------------------------------------------------------
# XML / XSD helpers
# -----------------------------------------------------------------------------
# shield_xsd_find <jboss_home> <chave> <versao>  ex: deployment-scanner 2.0
shield_xsd_find() {
  local jh="$1" key="$2" ver="$3" v matches
  v="${ver//./_}"; v="${v//:/_}"
  matches="$(compgen -G "$jh/docs/schema/*${key}_${v}.xsd" 2>/dev/null | head -n 1 || true)"
  [[ -n "$matches" ]] && printf '%s\n' "$matches"
  [[ -n "$matches" ]]
}

shield_xsd_has_attr() {
  local xsd="$1" attr="$2"
  [[ -f "$xsd" ]] || return 1
  grep -q "name=\"${attr}\"" "$xsd"
}

# Versao do namespace raiz (urn:jboss:domain:...)
shield_config_root_version() {
  local f="$1"
  grep -m1 -o 'urn:jboss:domain:[^"]*' "$f" 2>/dev/null | head -n 1 | sed 's/^urn:jboss:domain://'
}

# Versao de um subsystem: shield_subsystem_version <arquivo> <prefixo-urn>
shield_subsystem_version() {
  local f="$1" prefix="$2"
  grep -m1 -o "${prefix}[0-9.]*" "$f" 2>/dev/null | head -n 1 | sed "s|^${prefix}||"
}

# shield_xml_set_attrs <arquivo> <tag> "attr=valor attr2=valor2"
shield_xml_set_attrs() {
  local f="$1" tag="$2" attrs="$3" tool tmp
  tool="$(shield_toolkit_dir)/lib/xmlattr.awk"
  tmp="${f}.shield-tmp.$$"
  if ! awk -v tag="$tag" -v attrs="$attrs" -f "$tool" "$f" > "$tmp"; then
    rm -f "$tmp"
    shield_err "falha ao processar XML: $f"
    return 1
  fi
  cat "$tmp" > "$f"
  rm -f "$tmp"
}

# shield_xml_tags_have_attr <arquivo> <tag> <attr> <valor>
# retorno: 0 = todas as tags possuem attr=valor; 1 = alguma nao possui; 2 = tag ausente
shield_xml_tags_have_attr() {
  local f="$1" tag="$2" attr="$3" value="$4" tool rc
  tool="$(shield_toolkit_dir)/lib/xmltagcheck.awk"
  awk -v tag="$tag" -v attr="$attr" -v value="$value" -f "$tool" "$f"
  rc=$?
  return $rc
}

# -----------------------------------------------------------------------------
# Backup / remocao
# -----------------------------------------------------------------------------
shield_backup_path() {
  local path="$1" rel dest
  [[ -n "${SHIELD_BACKUP_DIR:-}" ]] || return 0
  [[ -e "$path" || -L "$path" ]] || return 0
  rel="${path#"$SHIELD_JBOSS_HOME"/}"
  dest="$SHIELD_BACKUP_DIR/$rel"
  mkdir -p "$(dirname "$dest")"
  if [[ ! -e "$dest" ]]; then
    cp -a "$path" "$dest"
  fi
}

shield_remove_path() {
  local path="$1"
  [[ -e "$path" || -L "$path" ]] || return 0
  shield_backup_path "$path"
  rm -rf -- "$path"
}

# shield_xml_get_attr_values <arquivo> <tag> <attr>
# imprime (uma por linha) o valor de attr em cada tag de abertura <tag ...>
shield_xml_get_attr_values() {
  local f="$1" tag="$2" attr="$3"
  awk -v tag="$tag" -v attr="$attr" '
    BEGIN { intag = 0; buf = "" }
    function flush(t,   re) {
      re = attr "=\"[^\"]*\""
      if (match(t, re)) {
        print substr(t, RSTART + length(attr) + 2, RLENGTH - length(attr) - 3)
      }
    }
    {
      line = $0
      while (length(line) > 0) {
        if (!intag) {
          m = match(line, "<" tag "([ \t>/]|$)")
          if (m == 0) break
          line = substr(line, m); intag = 1; buf = ""
        }
        if (intag) {
          p = index(line, ">")
          if (p == 0) { buf = buf line; line = "" }
          else { buf = buf substr(line, 1, p); line = substr(line, p + 1); flush(buf); intag = 0; buf = "" }
        }
      }
    }
  ' "$f"
}

# shield_add_deployment_entry <arquivo-config> <name> <sha1>
shield_add_deployment_entry() {
  local cf="$1" name="$2" sha="$3" tmp
  tmp="${cf}.shield-tmp.$$"
  if grep -q '<deployments' "$cf"; then
    awk -v name="$name" -v sha="$sha" '
      BEGIN { done = 0 }
      {
        if (!done && $0 ~ /^[[:space:]]*<\/deployments>[[:space:]]*$/) {
          print "        <deployment name=\"" name "\" runtime-name=\"" name "\">"
          print "            <content sha1=\"" sha "\"/>"
          print "        </deployment>"
          done = 1
        }
        print
      }
      END { if (!done) exit 1 }
    ' "$cf" > "$tmp" || { rm -f "$tmp"; return 1; }
  else
    awk -v name="$name" -v sha="$sha" '
      BEGIN { done = 0 }
      {
        if (!done && ($0 ~ /^[[:space:]]*<deployment-overlays[ >]/ || $0 ~ /^<\/server>[[:space:]]*$/)) {
          print "    <deployments>"
          print "        <deployment name=\"" name "\" runtime-name=\"" name "\">"
          print "            <content sha1=\"" sha "\"/>"
          print "        </deployment>"
          print "    </deployments>"
          done = 1
        }
        print
      }
      END { if (!done) exit 1 }
    ' "$cf" > "$tmp" || { rm -f "$tmp"; return 1; }
  fi
  cat "$tmp" > "$cf"
  rm -f "$tmp"
}
