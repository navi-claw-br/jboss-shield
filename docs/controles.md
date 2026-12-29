# Controles de hardening

Legenda: **B** = perfil `baseline`, **S** = perfil `strict` (inclui B).
Todos os módulos são numerados e executados em ordem; `90-verify` sempre roda no final
(qualquer `FAIL` derruba o build).

| Controle | Módulo | Perfil | O que muda | Impacto esperado | Como validar |
|---|---|---|---|---|---|
| Auto-deploy desligado (moderno) | `10-autodeploy` | B, S | `deployment-scanner` com `scan-enabled=false`, `auto-deploy-zipped/exploded/xml=false`; deployments migrados para `standalone/data/content` e registrados em `<deployments>` no `standalone*.xml`; arquivos removidos de `standalone/deployments` | App sobe pelo content repo (comportamento de deploy via CLI). Deploy "soltando war" em runtime deixa de existir. Deployments explodidos são zipados via `jar cfM` | Log de boot `WFLYSRV0010: Deployed "app.war"`; `90-verify` confere sha1 no content repo e ausência de conteúdo em `deployments` |
| Auto-deploy desligado (legado) | `10-autodeploy` | B, S | Remove `server/*/deploy/hdscanner-jboss-beans.xml` | Hot-deploy em runtime deixa de existir; boot continua deployando `deploy/` | Verificar ausência do arquivo; app sobe |
| Página default | `15-welcome-content` | B, S | Esvazia `welcome-content` | Raiz `/` sem app passa a 404 (sem fingerprint de WildFly) | `curl /` |
| Admin console (HAL) | `20-admin-console` | B, S | `console-enabled="false"` em `http-interface`/`https-interface` (standalone*.xml e domain.xml) | `/console/` → 404; `/management` e `jboss-cli` continuam funcionando; sem login no console web | `curl -i :9990/console/`; log `WFLYSRV0054: Admin console is not enabled` |
| Consoles EAP 5 | `30-legacy-console` | B, S | Remove `jmx-console.war`, `management/console-mgr.sar` (web-console) de todos os profiles | Consoles JMX/web somem; JMX local/RMI e apps em `deploy/` seguem | `find server -name 'jmx-console.war'` vazio |
| Invokers/ROOT default (EAP 5) | `35-legacy-remote` | S | Remove `httpha-invoker.sar`, `https-invoker.sar`, `http-invoker.sar`, `jmx-invoker-service.xml`, `deploy/jboss-web.deployer/ROOT.war` | **Pode quebrar** clientes EJB remotos via HTTP invoker e JMX remoto. Valide antes. Baseline não remove | Conferir ausência dos arquivos; smoke test dos clientes remotos |
| Filesystem lock (moderno) | `40-filesystem-lock` | B, S | `bin`, `modules`, `bundles`, `appclient`, `docs`, `deployments`, `welcome-content` → root:root 555/444; XMLs de configuração e credenciais → 444; diretórios `standalone/configuration` e `domain/configuration` → `1775 root:<gid>` (sticky); content repo: raiz e prefixos `1775` sticky, hashes 444/555 | Runtime lê tudo, mas não altera config, não planta arquivo em `deployments`, não troca jar; WildFly continua escrevendo `logging.properties` e `standalone_xml_history`. Management autenticado ainda pode adicionar conteúdo novo no repo (hash existente é imutável) | `docker exec <c> touch ...` deve falhar para `standalone.xml`, `deployments/evil.war`, `bin/evil`; `90-verify` valida permissões |
| Filesystem lock (legado) | `40-filesystem-lock` | B, S | `bin`, `lib`, `common`, `conf`, `server/*/conf`, `server/*/lib` → root:root sem escrita. `server/*/deploy` só com `SHIELD_LOCK_LEGACY_DEPLOY=1` | Apps que escrevem em `conf`/`lib` deixam de conseguir (não é esperado). `deploy` permanece gravável por padrão | `find <path> -perm /222` vazio |
| Credenciais default | `50-credentials` | B, S | Remove linhas `admin=admin`, `jmx=jmx`, `web-console=web-console`, `manager=manager` etc. de `mgmt-users.properties`, `application-users.properties` e `server/*/conf/props/*.properties` | Usuários/hashes legítimos da esteira são preservados; contas default conhecidas somem | `grep` pelos pares defaults; `90-verify` |
| Verificação final | `90-verify` | B, S | Confere scanner/console, content repo, deployments remanescentes, credenciais e permissões | Build falha (fail-closed) se algo não foi aplicado; warnings só em situações explicitamente toleradas (fallback de versão, runtime root no baseline) | Log `VERIFY OK/FAIL` e manifesto |

## Como desligar um módulo

- Perfil inteiro: `--profile none` (sem hardening — só para diagnóstico) ou `-p baseline`/`-p strict`.
- Módulo pontual: `-m "10-autodeploy,20-admin-console,40-filesystem-lock,90-verify"`.
  Em listas explícitas, coloque `50-credentials` **antes** de `40-filesystem-lock` (as credenciais
  precisam ser editáveis antes do lock).
  Atenção: se remover `90-verify`, use `--skip-verify` **ciente de que o build não valida nada**.
- Variáveis suportadas (build-args):
  - `SHIELD_MIGRATE_EXPLODED=0`: falha se existir deployment explodido (em vez de zipar).
  - `SHIELD_LOCK_LEGACY_DEPLOY=1`: trava `server/*/deploy` no legado (testar antes!).
  - `SHIELD_ALLOW_ROOT_RUNTIME=1`: permite runtime root no strict (lock de FS inefetivo).
  - `SHIELD_MODULES`, `SHIELD_PROFILE`, `SHIELD_JBOSS_HOME_ARG`, `SHIELD_RUNTIME_USER`.

## Diagnóstico rápido no runtime

```bash
# scanner desligado?
docker exec <c> grep -o 'scan-enabled="[^"]*"' $JBOSS_HOME/standalone/configuration/standalone.xml

# console desligado? (esperado 404)
docker exec <c> curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:9990/console/

# config imutável? (deve dar Permission denied)
docker exec <c> bash -lc 'echo x >> $JBOSS_HOME/standalone/configuration/standalone.xml'

# manifesto do build
docker run --rm --entrypoint cat <imagem> /opt/jboss-shield/manifest.txt
```
