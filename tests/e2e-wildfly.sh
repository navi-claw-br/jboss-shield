#!/usr/bin/env bash
# =============================================================================
# jboss-shield - E2E com WildFly real (precisa docker/podman + rede para pull)
# Fluxo: imagem "suja" (war em deployments + .dodeploy) -> hardening -> runtime.
# Valida: app sobe (content repo), console 404, management API viva, configs/
# deployments/bin imutaveis para o usuario jboss, USER restaurado.
# =============================================================================
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="${SHIELD_ENGINE:-}"
if [[ -z "$ENGINE" ]]; then
  if command -v docker >/dev/null 2>&1; then ENGINE=docker
  elif command -v podman >/dev/null 2>&1; then ENGINE=podman
  else echo "SKIP: docker/podman nao encontrado"; exit 0; fi
fi
BASE_IMAGE="${SHIELD_E2E_BASE_IMAGE:-quay.io/wildfly/wildfly:latest}"

STAMP="${RANDOM}-$$"
DIRTY="jboss-shield-e2e-dirty:$STAMP"
HARDENED="jboss-shield-e2e-hardened:$STAMP"
NAME="jboss-shield-e2e-$STAMP"
PORT=$(( 20000 + ($$ % 20000) ))
TMP_BASE="${TMPDIR:-/tmp}"
[[ -w "$TMP_BASE" ]] || TMP_BASE=/tmp
WORK="$(mktemp -d "$TMP_BASE/jboss-shield-e2e.XXXXXX")"
FAILS=0; PASSES=0

pass() { PASSES=$((PASSES + 1)); printf '  ok   - %s\n' "$*"; }
fail() { FAILS=$((FAILS + 1)); printf '  FAIL - %s\n' "$*" >&2; }
cleanup() {
  "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
  [[ "${SHIELD_E2E_KEEP:-0}" == "1" ]] || {
    "$ENGINE" rmi -f "$HARDENED" >/dev/null 2>&1 || true
    "$ENGINE" rmi -f "$DIRTY" >/dev/null 2>&1 || true
  }
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "== jboss-shield E2E WildFly (engine=$ENGINE base=$BASE_IMAGE) =="

if ! "$ENGINE" image inspect "$BASE_IMAGE" >/dev/null 2>&1; then
  echo "  .. puxando $BASE_IMAGE"
  "$ENGINE" pull "$BASE_IMAGE" >/dev/null 2>&1 || { echo "FAIL: nao foi possivel puxar $BASE_IMAGE"; exit 1; }
fi

# -----------------------------------------------------------------------------
# 1) imagem "suja" da esteira: war dropado em deployments com .dodeploy
# -----------------------------------------------------------------------------
cat > "$WORK/Dockerfile" <<'EOF'
FROM BASE_IMAGE_PLACEHOLDER
USER root
RUN mkdir -p /tmp/war \
 && printf '<html><body>APP-OK</body></html>\n' > /tmp/war/index.html \
 && cd /tmp/war && jar cf /tmp/app.war . \
 && cp /tmp/app.war $JBOSS_HOME/standalone/deployments/ \
 && mkdir -p $JBOSS_HOME/standalone/deployments/exploded.war \
 && printf '<html><body>EXPLODED-OK</body></html>\n' > $JBOSS_HOME/standalone/deployments/exploded.war/index.html \
 && touch $JBOSS_HOME/standalone/deployments/app.war.dodeploy \
 && touch $JBOSS_HOME/standalone/deployments/exploded.war.dodeploy \
 && chown -R jboss:root $JBOSS_HOME/standalone/deployments
USER jboss
EOF
sed -i "s|BASE_IMAGE_PLACEHOLDER|$BASE_IMAGE|" "$WORK/Dockerfile"
"$ENGINE" build -q -t "$DIRTY" "$WORK" >/dev/null 2>&1 || { echo "FAIL: build da imagem suja"; exit 1; }

# -----------------------------------------------------------------------------
# 2) hardening via wrapper (descobre USER/JBOSS_HOME da base)
# -----------------------------------------------------------------------------
echo "  .. aplicando hardening"
OUT="$("$ROOT_DIR/bin/jboss-shield" build -i "$DIRTY" -t "$HARDENED" --engine "$ENGINE" 2>&1)"; RC=$?
if [[ "$RC" != "0" ]]; then
  echo "$OUT" | tail -40
  echo "FAIL: hardening falhou"; exit 1
fi
if grep -q 'VERIFY FAIL' <<<"$OUT"; then
  echo "$OUT" | grep 'VERIFY FAIL'
  fail "verify reportou FAIL"
else
  pass "hardening build + verify sem FAIL"
fi

# -----------------------------------------------------------------------------
# 3) runtime
# -----------------------------------------------------------------------------
USER_SPEC="$("$ENGINE" image inspect "$HARDENED" --format '{{.Config.User}}')"
if [[ "$USER_SPEC" == "jboss" ]]; then
  pass "USER da imagem restaurado para jboss"
else
  fail "USER da imagem esperado 'jboss', obtido '$USER_SPEC'"
fi

"$ENGINE" run -d --name "$NAME" -p "127.0.0.1:${PORT}:8080" "$HARDENED" >/dev/null || { echo "FAIL: run"; exit 1; }

UP=0
for _ in $(seq 1 60); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/app/" 2>/dev/null || true)"
  if [[ "$code" == "200" ]]; then UP=1; break; fi
  sleep 1
done
if [[ "$UP" == "1" ]]; then pass "app responde 200 em /app/"; else
  fail "app nao respondeu 200 em /app/ (ver logs abaixo)"
  "$ENGINE" logs "$NAME" 2>&1 | tail -30
fi

if curl -s "http://127.0.0.1:${PORT}/app/" 2>/dev/null | grep -q 'APP-OK'; then
  pass "conteudo do app correto (deployment via content repo)"
else
  fail "conteudo do app inesperado"
fi
if curl -s "http://127.0.0.1:${PORT}/exploded/" 2>/dev/null | grep -q 'EXPLODED-OK'; then
  pass "deployment explodido migrado/zipado e servindo em /exploded/"
else
  fail "deployment explodido nao serviu em /exploded/"
fi

CCODE="$("$ENGINE" exec "$NAME" curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:9990/console/ 2>/dev/null || true)"
if [[ "$CCODE" == "404" || "$CCODE" == "403" ]]; then
  pass "admin console indisponivel (HTTP $CCODE)"
else
  fail "admin console deveria estar desabilitado, obtido HTTP $CCODE"
fi
MCODE="$("$ENGINE" exec "$NAME" curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:9990/management 2>/dev/null || true)"
if [[ "$MCODE" == "401" || "$MCODE" == "200" || "$MCODE" == "403" ]]; then
  pass "management API continua respondendo (HTTP $MCODE)"
else
  fail "management API nao respondeu como esperado (HTTP $MCODE)"
fi

# protecao de escrita como usuario de runtime (jboss)
WRITES_OK=1
if "$ENGINE" exec "$NAME" bash -lc 'echo x >> "$JBOSS_HOME/standalone/configuration/standalone.xml"' >/dev/null 2>&1; then WRITES_OK=0; fi
if "$ENGINE" exec "$NAME" bash -lc 'mv "$JBOSS_HOME/standalone/configuration/standalone.xml" /tmp/x' >/dev/null 2>&1; then WRITES_OK=0; fi
if "$ENGINE" exec "$NAME" bash -lc 'echo evil > "$JBOSS_HOME/standalone/deployments/evil.war"' >/dev/null 2>&1; then WRITES_OK=0; fi
if "$ENGINE" exec "$NAME" bash -lc 'touch "$JBOSS_HOME/bin/evil"' >/dev/null 2>&1; then WRITES_OK=0; fi
if [[ "$WRITES_OK" == "1" ]]; then
  pass "escrita bloqueada em config XML, deployments e bin (usuario jboss)"
else
  fail "alguma escrita proibida foi permitida (config/deployments/bin)"
fi

LOGS="$("$ENGINE" logs "$NAME" 2>&1 || true)"
if grep -q 'Admin console is not enabled' <<<"$LOGS"; then pass "log confirma admin console desabilitado"; else fail "log sem 'Admin console is not enabled'"; fi
if grep -q 'Deployed "app.war"' <<<"$LOGS"; then pass "log confirma deploy do app.war"; else fail "log sem deploy do app.war"; fi
if grep -q 'Deployed "exploded.war"' <<<"$LOGS"; then pass "log confirma deploy do exploded.war"; else fail "log sem deploy do exploded.war"; fi

if "$ENGINE" exec "$NAME" bash -lc 'grep -q "scan-enabled=\"false\"" "$JBOSS_HOME/standalone/configuration/standalone.xml"'; then
  pass "standalone.xml com scan-enabled=false"
else
  fail "standalone.xml sem scan-enabled=false"
fi

echo "passes=$PASSES fails=$FAILS"
[[ "$FAILS" -eq 0 ]]
