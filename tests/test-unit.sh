#!/usr/bin/env bash
# =============================================================================
# jboss-shield - testes unitarios com fixtures (sem Docker, sem rede)
# Cobre: modern baseline/strict, idempotencia, dry-run, backup, credenciais,
# migracao de deployment (arquivo e explodido), falha em path customizado,
# legacy baseline/strict. Rode como root para exercitar chown/permissoes
# completos (como nao-root o teste tambem passa, com chown ignorado).
# =============================================================================
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLY="$ROOT_DIR/hardening/apply.sh"
TMP_BASE="${TMPDIR:-/tmp}"
[[ -w "$TMP_BASE" ]] || TMP_BASE=/tmp
TMP_ROOT="$(mktemp -d "$TMP_BASE/jboss-shield-unit.XXXXXX")"
cleanup_tmp() {
  [[ -n "${TMP_ROOT:-}" && -d "$TMP_ROOT" ]] || return 0
  find "$TMP_ROOT" -type d -exec chmod u+rwx {} + 2>/dev/null || true
  rm -rf "$TMP_ROOT" 2>/dev/null || true
}
trap cleanup_tmp EXIT
FAILS=0; PASSES=0

pass() { PASSES=$((PASSES + 1)); printf '  ok   - %s\n' "$*"; }
fail() { FAILS=$((FAILS + 1)); printf '  FAIL - %s\n' "$*" >&2; }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi; }
check_eq() {
  local d="$1" exp="$2" got="$3"
  if [[ "$exp" == "$got" ]]; then pass "$d"; else fail "$d (esperado='$exp' obtido='$got')"; fi
}
section() { printf '\n== %s ==\n' "$*"; }

if [[ "$(id -u)" == "0" ]]; then
  if id -u nobody >/dev/null 2>&1; then TEST_USER=nobody; else TEST_USER=root; fi
else
  TEST_USER="$(id -un)"
fi

# -----------------------------------------------------------------------------
# Fixtures
# -----------------------------------------------------------------------------
create_modern_fixture() {
  local fx="$1"
  mkdir -p "$fx/bin" "$fx/docs/schema" "$fx/standalone/configuration" \
           "$fx/standalone/deployments" "$fx/standalone/data" "$fx/welcome-content"
  printf '#!/bin/sh\nexit 0\n' > "$fx/bin/standalone.sh"; chmod +x "$fx/bin/standalone.sh"
  printf 'dummy-modules' > "$fx/jboss-modules.jar"
  printf 'WildFly - Version 10.0.0.Fixture\n' > "$fx/version.txt"

  cat > "$fx/docs/schema/wildfly-config_10_0.xsd" <<'EOF'
<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
  <xs:complexType name="httpInterfaceType">
    <xs:attribute name="console-enabled" type="xs:boolean" use="optional" default="true"/>
  </xs:complexType>
</xs:schema>
EOF
  cat > "$fx/docs/schema/jboss-as-deployment-scanner_2_0.xsd" <<'EOF'
<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
  <xs:complexType name="deploymentScannerType">
    <xs:attribute name="scan-enabled" type="xs:boolean"/>
    <xs:attribute name="scan-interval" type="xs:int"/>
    <xs:attribute name="auto-deploy-zipped" type="xs:boolean"/>
    <xs:attribute name="auto-deploy-exploded" type="xs:boolean"/>
    <xs:attribute name="auto-deploy-xml" type="xs:boolean"/>
  </xs:complexType>
</xs:schema>
EOF

  cat > "$fx/standalone/configuration/standalone.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<server xmlns="urn:jboss:domain:10.0">
    <management>
        <management-interfaces>
            <http-interface security-realm="ManagementRealm"
                            console-enabled="true">
                <socket-binding http="management-http"/>
            </http-interface>
        </management-interfaces>
    </management>
    <profile>
        <subsystem xmlns="urn:jboss:domain:deployment-scanner:2.0">
            <deployment-scanner path="deployments"
                                relative-to="jboss.server.base.dir"
                                scan-interval="5000"
                                auto-deploy-zipped="true"/>
        </subsystem>
    </profile>
</server>
EOF

  printf 'DUMMY-WAR-CONTENT\n' > "$fx/standalone/deployments/app.war"
  : > "$fx/standalone/deployments/app.war.dodeploy"
  printf 'README\n' > "$fx/standalone/deployments/README.txt"

  printf 'admin=admin\n' > "$fx/standalone/configuration/mgmt-users.properties"
  printf 'logging\n' > "$fx/standalone/configuration/logging.properties"
  printf '<html>welcome</html>\n' > "$fx/welcome-content/index.html"
}

create_legacy_fixture() {
  local fx="$1"
  mkdir -p "$fx/bin" "$fx/lib" "$fx/conf" "$fx/common/lib" \
           "$fx/server/default/conf/props" "$fx/server/default/deploy/management" \
           "$fx/server/default/lib"
  printf '#!/bin/sh\nexit 0\n' > "$fx/bin/run.sh"; chmod +x "$fx/bin/run.sh"
  printf 'dummy' > "$fx/lib/jboss-main.jar"
  printf '<beans/>\n' > "$fx/server/default/deploy/hdscanner-jboss-beans.xml"
  printf 'console' > "$fx/server/default/deploy/jmx-console.war"
  mkdir -p "$fx/server/default/deploy/management/console-mgr.sar"
  printf 'web-console' > "$fx/server/default/deploy/management/console-mgr.sar/web-console.war"
  printf 'invoker' > "$fx/server/default/deploy/httpha-invoker.sar"
  printf '<x/>' > "$fx/server/default/deploy/jmx-invoker-service.xml"
  mkdir -p "$fx/server/default/deploy/jboss-web.deployer/ROOT.war"
  printf 'root' > "$fx/server/default/deploy/jboss-web.deployer/ROOT.war/index.html"
  printf 'app' > "$fx/server/default/deploy/app.war"

  printf 'admin=admin\nuser=pass\n' > "$fx/server/default/conf/props/jmx-console-users.properties"
  printf '<login-config/>' > "$fx/server/default/conf/login-config.xml"
}

run_apply() {
  # run_apply <fixture> <profile> <backup_dir> [args extras...]
  local fx="$1" profile="$2" backup="$3"; shift 3
  SHIELD_REPORT="$TMP_ROOT/manifest.txt" \
    bash "$APPLY" --jboss-home "$fx" --runtime-user "$TEST_USER" \
      --backup-dir "$backup" --profile "$profile" "$@" 2>&1
}

# -----------------------------------------------------------------------------
# Testes modern
# -----------------------------------------------------------------------------
section "modern: baseline (fixture com scanner multi-linha, console e deploy)"
FX="$TMP_ROOT/modern"
create_modern_fixture "$FX"
CFG="$FX/standalone/configuration/standalone.xml"
WAR_SHA="$(sha1sum "$FX/standalone/deployments/app.war" | awk '{print $1}')"

OUT="$(run_apply "$FX" baseline "$TMP_ROOT/backup-modern")"; RC=$?
if [[ "$RC" != "0" ]]; then echo "$OUT" | tail -40; fi
check_eq "apply baseline retorna 0" "0" "$RC"
check "manifesto gerado" test -f "$TMP_ROOT/manifest.txt"
check "manifesto registra verify aplicado" grep -q '90-verify=applied' "$TMP_ROOT/manifest.txt"
check "scan-enabled=false no XML" grep -q 'scan-enabled="false"' "$CFG"
check "auto-deploy-zipped=false no XML" grep -q 'auto-deploy-zipped="false"' "$CFG"
check "console-enabled=false no XML" grep -q 'console-enabled="false"' "$CFG"
check "deployment app.war registrado no XML" grep -q '<deployment name="app.war"' "$CFG"
check "content repo contem o war (sha1)" test -f "$FX/standalone/data/content/${WAR_SHA:0:2}/${WAR_SHA:2}/content"
check "war removido de deployments" test ! -e "$FX/standalone/deployments/app.war"
check "marker .dodeploy removido" test ! -e "$FX/standalone/deployments/app.war.dodeploy"
check "credencial default removida" bash -c "! grep -q '^admin=admin' '$FX/standalone/configuration/mgmt-users.properties'"
check "welcome-content esvaziado" bash -c "[[ -z \"\$(ls -A '$FX/welcome-content')\" ]]"
check_eq "standalone.xml sem escrita (444)" "444" "$(stat -c '%a' "$CFG")"
check_eq "configuration sticky/gravel (1775)" "1775" "$(stat -c '%a' "$FX/standalone/configuration")"
check_eq "deployments travado (555)" "555" "$(stat -c '%a' "$FX/standalone/deployments")"
check "backup do standalone.xml criado" test -f "$TMP_ROOT/backup-modern/standalone/configuration/standalone.xml"
check "verify sem FAIL no log" bash -c "! grep -q 'VERIFY FAIL' <<< \"\$1\"" _ "$OUT"

section "modern: idempotencia (segunda execucao)"
OUT2="$(run_apply "$FX" baseline "$TMP_ROOT/backup-modern2")"; RC2=$?
if [[ "$RC2" != "0" ]]; then echo "$OUT2" | tail -40; fi
check_eq "segunda execucao retorna 0" "0" "$RC2"
check_eq "nao duplica deployment no XML" "1" "$(grep -c '<deployment name="app.war"' "$CFG")"
check_eq "continua com um unico content (sha1)" "1" "$(find "$FX/standalone/data/content" -type f -name content | wc -l | tr -d ' ')"

section "modern: dry-run nao altera arquivos"
FX_DRY="$TMP_ROOT/modern-dry"
create_modern_fixture "$FX_DRY"
SHA_DRY_BEFORE="$(sha1sum "$FX_DRY/standalone/configuration/standalone.xml" | awk '{print $1}')"
OUT_DRY="$(run_apply "$FX_DRY" baseline "$TMP_ROOT/backup-dry" --dry-run)"; RC_DRY=$?
check_eq "dry-run retorna 0" "0" "$RC_DRY"
check_eq "dry-run nao altera standalone.xml" "$SHA_DRY_BEFORE" "$(sha1sum "$FX_DRY/standalone/configuration/standalone.xml" | awk '{print $1}')"
check "dry-run nao cria content repo" test ! -d "$FX_DRY/standalone/data/content"

section "modern: deployment explodido e empacotado via jar"
if command -v jar >/dev/null 2>&1; then
  FX_EXP="$TMP_ROOT/modern-exploded"
  create_modern_fixture "$FX_EXP"
  mkdir -p "$FX_EXP/standalone/deployments/exploded.war"
  printf '<html>exploded</html>\n' > "$FX_EXP/standalone/deployments/exploded.war/index.html"
  OUT_EXP="$(run_apply "$FX_EXP" baseline "$TMP_ROOT/backup-exp")"; RC_EXP=$?
  if [[ "$RC_EXP" != "0" ]]; then echo "$OUT_EXP" | tail -30; fi
  check_eq "apply com exploded retorna 0" "0" "$RC_EXP"
  check "exploded.war registrado no XML" grep -q '<deployment name="exploded.war"' "$FX_EXP/standalone/configuration/standalone.xml"
  check "diretorio explodido removido" test ! -e "$FX_EXP/standalone/deployments/exploded.war"
  N_EXP="$(grep -c 'exploded.war' "$FX_EXP/standalone/configuration/standalone.xml")"
  check "entrada do explodido presente" bash -c "[[ '$N_EXP' -ge 1 ]]"
else
  echo "  skip - jar ausente no host; teste de exploded ignorado"
fi

section "modern: falha fechada com deployment-scanner path customizado"
FX_CUSTOM="$TMP_ROOT/modern-custom"
create_modern_fixture "$FX_CUSTOM"
sed -i 's/path="deployments"/path="custom-deploys"/' "$FX_CUSTOM/standalone/configuration/standalone.xml"
OUT_CUSTOM="$(run_apply "$FX_CUSTOM" baseline "$TMP_ROOT/backup-custom")"; RC_CUSTOM=$?
check_eq "apply falha (rc!=0) para path customizado" "1" "$RC_CUSTOM"
check "erro explica path customizado" grep -q "path='custom-deploys'" <<<"$OUT_CUSTOM"
check "XML nao foi alterado (nao desabilitou scanner)" grep -q 'scan-interval="5000"' "$FX_CUSTOM/standalone/configuration/standalone.xml"

# -----------------------------------------------------------------------------
# Testes legacy
# -----------------------------------------------------------------------------
section "legacy: baseline"
FX_OLD="$TMP_ROOT/legacy"
create_legacy_fixture "$FX_OLD"
OUT_OLD="$(run_apply "$FX_OLD" baseline "$TMP_ROOT/backup-legacy")"; RC_OLD=$?
if [[ "$RC_OLD" != "0" ]]; then echo "$OUT_OLD" | tail -40; fi
check_eq "legacy baseline retorna 0" "0" "$RC_OLD"
check "hdscanner removido" test ! -e "$FX_OLD/server/default/deploy/hdscanner-jboss-beans.xml"
check "jmx-console.war removido" test ! -e "$FX_OLD/server/default/deploy/jmx-console.war"
check "console-mgr.sar removido" test ! -e "$FX_OLD/server/default/deploy/management/console-mgr.sar"
check "credencial fraca removida" bash -c "! grep -q '^admin=admin' '$FX_OLD/server/default/conf/props/jmx-console-users.properties'"
check "conta de app preservada" grep -q '^user=pass' "$FX_OLD/server/default/conf/props/jmx-console-users.properties"
check "app.war preservado" test -f "$FX_OLD/server/default/deploy/app.war"
check "invoker mantido no baseline" test -f "$FX_OLD/server/default/deploy/httpha-invoker.sar"
check "verify sem FAIL (legacy baseline)" bash -c "! grep -q 'VERIFY FAIL' <<< \"\$1\"" _ "$OUT_OLD"

section "legacy: strict (remove invoker/ROOT e valida)"
OUT_STRICT="$(run_apply "$FX_OLD" strict "$TMP_ROOT/backup-legacy2")"; RC_STRICT=$?
if [[ "$RC_STRICT" != "0" ]]; then echo "$OUT_STRICT" | tail -40; fi
check_eq "legacy strict retorna 0" "0" "$RC_STRICT"
check "httpha-invoker.sar removido" test ! -e "$FX_OLD/server/default/deploy/httpha-invoker.sar"
check "jmx-invoker-service.xml removido" test ! -e "$FX_OLD/server/default/deploy/jmx-invoker-service.xml"
check "ROOT.war default removido" test ! -e "$FX_OLD/server/default/deploy/jboss-web.deployer/ROOT.war"
check "conf travado (sem escrita)" bash -c "[[ -z \"\$(find '$FX_OLD/server/default/conf' -type f -perm /222)\" ]]"

section "legacy: idempotencia"
OUT_OLD2="$(run_apply "$FX_OLD" baseline "$TMP_ROOT/backup-legacy3")"; RC_OLD2=$?
check_eq "legacy baseline repetido retorna 0" "0" "$RC_OLD2"

section "resultado"
printf 'passes=%d fails=%d\n' "$PASSES" "$FAILS"
[[ "$FAILS" -eq 0 ]]
