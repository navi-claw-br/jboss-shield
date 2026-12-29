# jboss-shield 🜁

Hardening **modular e pós-build** para JBoss/EAP antigos (EAP 5, EAP 6, EAP 7 e WildFly).
Você constrói a imagem da aplicação como sempre ("imagem suja"); o jboss-shield entra
**depois**, por cima, removendo auto-deploy, consoles administrativos, escrita em
configuração/deployments e outras superfícies — **sem alterar o código da aplicação**.

```
   esteira          hardening (jboss-shield)             runtime
 ┌──────────┐     ┌───────────────────────────┐     ┌─────────────────────┐
 │ app.war  │ ──▶ │ FROM <sua-imagem-suja>    │ ──▶ │ imagem endurecida   │
 │ JBoss    │     │ detecta versão/estrutura  │     │ app continua no ar  │
 │ "suja"   │     │ aplica módulos + verifica │     │ sem auto-deploy     │
 └──────────┘     └───────────────────────────┘     └─────────────────────┘
```

## Por que overlay pós-build?

- A imagem base pode mudar (EAP 5, 6, 7, WildFly, layout da esteira) — o jboss-shield
  detecta família, versão e schema XSD, e aplica só o que faz sentido.
- A esteira não precisa mudar o Dockerfile da aplicação: o hardening é uma etapa extra
  que recebe a imagem já pronta e devolve outra tag.
- **Fail-closed**: ao final roda `90-verify`; qualquer controle não confirmado **falha o
  build** (exit != 0). Melhor não gerar imagem do que gerar imagem "meio endurecida".
- **Idempotente**: rodar de novo não duplica deployments nem corrompe configuração.
- **Não destrutivo para o app**: o que o JBoss precisa em tempo de boot continua
  gravável/legível (ver "Compatibilidade" abaixo).

## Início rápido

Pré-requisitos: a imagem "suja" precisa estar disponível localmente no engine
(`docker`/`podman`) — normalmente o resultado do job de build da aplicação.

```bash
# baseline (recomendado para começar)
./bin/jboss-shield build -i registry/minha-app:12-suja -t registry/minha-app:12-shielded

# perfil mais agressivo para legado (EAP 5/AS)
./bin/jboss-shield build -i registry/minha-app:12-suja -t registry/minha-app:12-shielded --profile strict

# inspecionar o que o wrapper detectou na base
./bin/jboss-shield inspect -i registry/minha-app:12-suja

# gerar um Dockerfile concreto para commitar na esteira (opcional)
./bin/jboss-shield dockerfile -i registry/minha-app:12-suja -p baseline > Dockerfile.hardened
```

O wrapper descobre automaticamente o `USER` e o `JBOSS_HOME` da imagem base, passa
como build-args, aplica o hardening e **restaura o `USER` original** (a imagem base não
é modificada; ENTRYPOINT/CMD/WORKDIR são preservados).

Equivalente manual (contexto = raiz deste repositório):

```bash
docker build -f hardening/Dockerfile \\
  --build-arg BASE_IMAGE=registry/minha-app:12-suja \\
  --build-arg SHIELD_RUNTIME_USER=jboss \\
  --build-arg SHIELD_PROFILE=baseline \\
  -t registry/minha-app:12-shielded .
```

Ao final do build, o manifesto fica em `/opt/jboss-shield/manifest.txt` (módulos,
status, versão detectada, runtime user) e também é impresso no log.

## O que é aplicado

| Módulo | baseline | strict | EAP 6/7 + WildFly | EAP 5 / AS 5-6 |
|---|---|---|---|---|
| `10-autodeploy` | ✅ | ✅ | `deployment-scanner` desligado (`scan-enabled=false` + `auto-deploy-*=false`) e deployments migrados para o content repository (`standalone/data/content` + `<deployments>` no XML), como um deploy via CLI | remove `hdscanner-jboss-beans.xml` de cada profile |
| `15-welcome-content` | ✅ | ✅ | esvazia `welcome-content` (remove página default/fingerprint) | n/a |
| `20-admin-console` | ✅ | ✅ | `console-enabled="false"` nas management interfaces (console HAL some; API de management e CLI continuam) | n/a |
| `30-legacy-console` | ✅ | ✅ | n/a | remove `jmx-console.war`, `console-mgr.sar` (web-console) |
| `35-legacy-remote` | — | ✅ | n/a | remove `httpha-invoker.sar`, `jmx-invoker-service.xml` e `ROOT.war` default do JBoss |
| `40-filesystem-lock` | ✅ | ✅ | `bin/modules/bundles/deployments` read-only; config com diretório sticky-gravável (exigência do WildFly) e XMLs/credenciais 444; content repo com hashes 444 e raiz/prefixos sticky; arquivos root:root sem escrita | `bin/conf/lib/common` e `server/*/conf|lib` read-only; `server/*/deploy` travável só com `SHIELD_LOCK_LEGACY_DEPLOY=1` |
| `50-credentials` | ✅ | ✅ | remove contas default conhecidas (`admin=admin` etc.); preserva usuários/hashes legítimos da esteira | idem, em `server/*/conf/props/*.properties` |
| `90-verify` | ✅ | ✅ | valida scanner, console, integridade do content repo, ausência de deployments remanescentes e permissões | valida hdscanner/consoles ausentes, credenciais e permissões |

Detalhes de cada controle, impacto e como desligar: **[docs/controles.md](docs/controles.md)**.
Arquitetura e decisões: **[docs/arquitetura.md](docs/arquitetura.md)**.
Integração na esteira: **[docs/pipeline.md](docs/pipeline.md)**.

## Modos de uso

```bash
# perfil básico (padrão): tudo acima exceto 35-legacy-remote
./bin/jboss-shield build -i <base> -t <destino> -p baseline

# perfil strict: adiciona remoção de invokers/ROOT no legado
./bin/jboss-shield build -i <base> -t <destino> -p strict

# módulos específicos (sobrescreve o perfil; 90-verify é adicionado ao final)
./bin/jboss-shield build -i <base> -t <destino> -m "10-autodeploy,20-admin-console,40-filesystem-lock,90-verify"

# permitir runtime root no perfil strict (o lock de FS fica ineficaz; use com consciência)
./bin/jboss-shield build -i <base> -t <destino> -p strict --allow-root-runtime
```

Build-args extras podem ser passados após `--`, por exemplo
`-- --build-arg SHIELD_LOCK_LEGACY_DEPLOY=1`.

## O segredo para não quebrar o app (moderno)

Desligar o `deployment-scanner` sozinho **quebra** o boot: o WildFly deixa de fazer
deploy dos arquivos que estão em `standalone/deployments`. O jboss-shield então
**migra** os deployments existentes para o content repository (o mesmo mecanismo de um
`deploy` via `jboss-cli.sh`):

- calcula o SHA-1 de cada artefato (arquivos e deployments explodidos — estes são
  empacotados com `jar cfM`);
- copia para `standalone/data/content/<2>/<38>/content`;
- registra `<deployments><deployment name="..." runtime-name="..."><content sha1="..."/></deployment></deployments>`
  em todos os `standalone*.xml`;
- remove os arquivos/markers de `standalone/deployments`.

Resultado: no runtime **não há mais auto-deploy**, mas o app sobe exatamente como
subiria via CLI. Se houver um `deployment-scanner` com `path`/`relative-to` customizado,
o módulo **falha** em vez de adivinhar (fail-closed).

## Compatibilidade e limites (leia antes de produção)

- **WildFly/EAP moderno exige certos diretórios graváveis**: `standalone/data/content`
  (raiz e prefixos) e `standalone/configuration` (o boot escreve `logging.properties` e
  `standalone_xml_history`). Por isso eles ficam `1775` (sticky, root:<gid do runtime>)
  e *os filhos sensíveis* (XMLs, credenciais, hashes do content repo) ficam 444/555
  root:root. O sticky impede que o runtime apague/renomeie o que está travado.
  Consequência: um `jboss-cli` autenticado ainda consegue adicionar conteúdo novo e
  alterar configuração em runtime? Alterar `standalone.xml` não: o arquivo e o
  diretório sticky bloqueiam; adicionar conteúdo novo no repo é possível se houver
  credencial de management — o console está desligado e o scanner também.
- **API de management continua de pé** (porta 9990) — necessária para CLI, health,
  probes do OpenShift. O que fica desabilitado é o **admin console (HAL)**. Se você
  quiser eliminar totalmente a porta de management, faça em outra camada (rede/NetworkPolicy
  ou removendo o socket binding em um perfil próprio, validando probes).
- **Deployments explodidos** viram arquivo (`jar cfM`) no content repo. Se a aplicação
  escrevia dentro do próprio diretório de deployment, isso deixa de funcionar (e já não
  seria compatível com o objetivo de deployment imutável). Ajuste a app para usar
  diretórios graváveis (`standalone/data`, volumes).
- **Runtime como root**: permissões não protegem contra o próprio processo. O baseline
  apenas avisa; o strict falha, a menos que você passe `--allow-root-runtime`. O ideal é
  a imagem base já rodar non-root (WildFly/EAP oficiais rodam).
- **EAP 5 / AS 5-6**: o baseline remove hdscanner, consoles, credenciais default e
  trava `conf`/`lib`/`bin`. O diretório `server/*/deploy` não é travado por padrão
  (o deployer legado pode precisar escrever markers). Para travar, use
  `SHIELD_LOCK_LEGACY_DEPLOY=1` **depois de validar** no seu EAP 5. O módulo 35
  (strict) remove HTTP invoker/JMX remoto/ROOT default — valide clientes remotos.
- **Camadas Docker preservam arquivos removidos**: o overlay protege o runtime, mas
  quem baixar a imagem ainda consegue inspecionar camadas antigas. Para elimininação
  forense, gere a imagem suja já sem os artefatos ou use squash/export.
- **Schema XSD ausente**: o módulo 20 (console) só altera `http-interface` quando o
  schema da versão declara `console-enabled` (evita gerar XML inválido em versões
  antigas). Sem schema, o verify acusa FAIL — trate ou remova o módulo explicitamente.
- **Não substitui** patch de aplicação, WAF, NetworkPolicy, segredos externos, etc.
  É uma camada de redução de superfície para JBoss antigo.
- **Sempre valide em staging** antes de promover a imagem endurecida.

## Requisitos da imagem base

- `bash` + coreutils + `awk` + `sed` + `find` (presentes em imagens WildFly/EAP).
- Para deployments explodidos: `jar` no `PATH` (vem do JDK usado pelo JBoss).
- Permissão de `root` durante o build (o Dockerfile muda para `USER root` e restaura o
  `USER` original no final).

## Testes

```bash
make test-unit     # fixtures EAP5/modern, sem docker/rede (45 asserts)
make test-e2e      # WildFly real: imagem suja -> hardening -> boot + HTTP (precisa docker/podman + pull)
make lint          # bash -n em todos os scripts
```

Cobertura do unit test: patch de XML multi-linha, migração de war e de diretório
explodido para content repo, idempotência, dry-run, backup, credenciais default,
falha fechada para path customizado, legacy baseline/strict e permissões.

E2E valida no WildFly real: app responde 200 pelo content repo, `/console/` retorna
404, `/management` continua respondendo (401), `standalone.xml`/`deployments`/`bin` não
aceitam escrita pelo usuário `jboss`, `USER` restaurado e logs de boot.

## Estrutura

```
bin/jboss-shield            CLI (build / dockerfile / inspect)
hardening/Dockerfile        overlay multi-stage de hardening pós-build
hardening/apply.sh          orquestrador (perfis, módulos, manifesto)
hardening/lib/              funções comuns + parse/check de XML em awk
hardening/modules/          módulos numerados e independentes
tests/                      unit (fixtures) + e2e (WildFly real)
docs/                       arquitetura, controles, pipeline
examples/                   snippet de CI
```

## Licença

MIT — veja [LICENSE](LICENSE).
