# Arquitetura

## Visão geral

O jboss-shield é um **overlay de imagem**: o Dockerfile em `hardening/Dockerfile`
recebe a imagem "suja" já construída pela esteira (`ARG BASE_IMAGE`), roda como root,
aplica os módulos e restaura o `USER` da base.

```
┌──────────────────────────── hardening/Dockerfile ────────────────────────────┐
│ ARG BASE_IMAGE                                                              │
│ FROM ${BASE_IMAGE}                                                          │
│ USER root                                                                   │
│ COPY hardening/ /opt/jboss-shield/                                          │
│ RUN /opt/jboss-shield/apply.sh  ──┬─▶ detecta JBOSS_HOME / família / versão │
│                                    ├─▶ roda módulos (perfil ou lista)       │
│                                    ├─▶ 90-verify (fail-closed)              │
│                                    └─▶ manifest.txt em /opt/jboss-shield   │
│ USER ${SHIELD_RUNTIME_USER}   (restaurado pelo wrapper)                     │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Decisões-chave

1. **Overlay pós-build, não "imagem base própria"**
   A esteira continua dona da imagem da aplicação; o hardening é uma etapa
   independente, aplicada à imagem final. Facilita adotar em pipelines existentes,
   permite A/B e rollback por tag (a imagem suja original continua intacta).

2. **Modular por módulo numerado + perfis**
   Cada arquivo `hardening/modules/NN-nome.sh` é idempotente, checa a família do JBoss e
   registra `shield_status`. O orquestrador `apply.sh` combina perfis (`baseline`/`strict`)
   ou lista explícita e sempre anexa `90-verify`. Novos controles = novo módulo;
   versões antigas da base = módulos se auto-desligam quando não se aplicam.

3. **Sem dependências externas**
   A imagem do JBoss costuma ser mínima (sem Python/jq/xmlstarlet). Tudo é feito com
   `bash` + coreutils + `awk`. O parse de tags XML (inclusive multi-linha) está em
   `hardening/lib/xmlattr.awk` (`set` de atributos) e `xmltagcheck.awk` (validação).
   A compatibilidade de atributos com cada versão é checada contra os XSDs distribuídos
   em `$JBOSS_HOME/docs/schema` (evita gerar XML que o server rejeita no boot).

4. **Auto-deploy sem quebrar app: migração para o content repository**
   No WildFly/EAP 6+, `deployment-scanner` desligado significa que arquivos deixados em
   `standalone/deployments` **não são deployados no boot**. Para manter o app no ar, o
   módulo 10 reproduz o que um `deploy` de CLI faz:
   - hash SHA-1 do artefato → `standalone/data/content/<2-char>/<resto>/content`
   - entrada `<deployment name="..." runtime-name="..."><content sha1="..."/></deployment>`
     em `<deployments>` (criando o bloco antes de `<deployment-overlays>`/`</server>`
     se não existir)
   - remoção do artefato e markers de `deployments`
   Deployments explodidos (diretórios) são zipados com `jar cfM` (sem MANIFEST extra).
   Cenário de path customizado (`<deployment-scanner path="...">` diferente de
   `deployments`/`jboss.server.base.dir`) **falha explicitamente** — não adivinhamos
   diretórios de deployment.

5. **Permissões que o WildFly respeita**
   Testado contra WildFly 42 (e estrutura igual desde EAP 6/7):
   - `ContentRepositoryImpl` exige que `data/content` **e cada prefixo**
     (`content/10`, ...) sejam graváveis mesmo para leitura (`validateDir`) → ficam
     `root:<gid runtime> 1775` (sticky). Os diretórios de hash e arquivos `content`
     ficam `root:root` sem escrita (444/555).
   - `standalone/configuration` precisa ser gravável no boot (WildFly escreve
     `logging.properties` e cria `standalone_xml_history`) → diretório `1775` sticky;
     os `*.xml`, keystores e `*-users.properties` ficam 444 root. O sticky impede
     `mv`/`rm` de arquivos travados pelo usuário de runtime.
   - `bin`, `modules`, `deployments`, `welcome-content` ficam 555/444 root:root.
   - Nada de `chmod -R` em `JBOSS_HOME` inteiro: `standalone/data` (exceto content),
     `tmp`, `log` continuam do runtime.

6. **Fail-closed + manifesto**
   `90-verify` verifica: atributos do scanner/console, ausência de conteúdo deployável
   remanescente em `deployments`, existência dos hashes referenciados no XML,
   credenciais default e permissões dos caminhos travados. `FAIL` → exit 1 → build
   quebrado. O manifesto (`/opt/jboss-shield/manifest.txt`) registra versão detectada,
   runtime user, módulos e status para auditoria/rastreabilidade da imagem.
   `--backup-dir` (opcional) guarda cópias dos arquivos alterados/removidos; em builds
   Docker não é usado (o rollback natural é a tag anterior da imagem).

7. **Dry-run**
   `--dry-run` percorre os módulos sem alterar arquivos (útil para revisar o plano em
   uma imagem antes de gerar a versão endurecida).

## Detecção

- **modern**: `$JBOSS_HOME/jboss-modules.jar` + `bin/standalone.sh` (EAP 6/7 e WildFly).
- **legacy**: `$JBOSS_HOME/bin/run.sh` + `server/` (EAP 5, JBoss AS 5/6).
- `JBOSS_HOME`: env, ou `--jboss-home`/`SHIELD_JBOSS_HOME_ARG` (o wrapper extrai de
  `Config.Env` da imagem base), ou busca em caminhos usuais.
- Runtime user: `--runtime-user` (wrapper usa `Config.User` da base) ou dono do
  `JBOSS_HOME`.

## Fluxo de dados do apply.sh

```
apply.sh
 ├─ parse args/env (perfil, módulos, runtime user, jboss home, backup, dry-run)
 ├─ resolve JBOSS_HOME + família (modern/legacy)
 ├─ resolve uid:gid do runtime (getent/id; fallback gid 0 para uid arbitrário OpenShift)
 ├─ exporta SHIELD_* para os módulos
 ├─ executa módulos em ordem; status em arquivo temporário
 ├─ grava manifest.txt
 └─ exit != 0 se módulo/verify falhou
```
