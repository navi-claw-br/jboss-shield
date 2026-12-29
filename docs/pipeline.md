# Integração na esteira (CI/CD)

O jboss-shield roda **depois** do build da imagem da aplicação. O único requisito é
que a imagem "suja" esteja disponível no engine Docker/Podman do job de hardening
(`docker build`/`docker load`/`docker pull`).

## GitLab CI (exemplo)

```yaml
stages: [build, harden]

variables:
  APP_IMAGE: "$CI_REGISTRY_IMAGE/minha-app:$CI_COMMIT_SHORT_SHA"

build-app:
  stage: build
  image: docker:27
  services: [docker:27-dind]
  script:
    - docker login -u "$CI_REGISTRY_USER" -p "$CI_REGISTRY_PASSWORD" "$CI_REGISTRY"
    - docker build -t "$APP_IMAGE-suja" .
    - docker push "$APP_IMAGE-suja"

harden:
  stage: harden
  image: docker:27
  services: [docker:27-dind]
  needs: [build-app]
  script:
    - apk add --no-cache bash git
    - git clone --depth 1 https://github.com/navi-claw-br/jboss-shield.git /opt/jboss-shield
    - docker login -u "$CI_REGISTRY_USER" -p "$CI_REGISTRY_PASSWORD" "$CI_REGISTRY"
    - docker pull "$APP_IMAGE-suja"
    - /opt/jboss-shield/bin/jboss-shield build -i "$APP_IMAGE-suja" -t "$APP_IMAGE-shielded" --profile baseline
    - docker push "$APP_IMAGE-shielded"
```

## GitHub Actions (exemplo)

```yaml
jobs:
  harden:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/checkout@v4
        with:
          repository: navi-claw-br/jboss-shield
          path: jboss-shield
      - run: docker pull "${{ vars.APP_IMAGE_DIRTY }}"
      - run: |
          ./jboss-shield/bin/jboss-shield build \
            -i "${{ vars.APP_IMAGE_DIRTY }}" \
            -t "${{ vars.APP_IMAGE_SHIELDED }}" \
            --profile baseline
      - run: |
          echo "${{ secrets.REGISTRY_PASSWORD }}" | docker login "${{ vars.REGISTRY_HOST }}" \
            -u "${{ secrets.REGISTRY_USER }}" --password-stdin
          docker push "${{ vars.APP_IMAGE_SHIELDED }}"
```

## Boas práticas de pipeline

- **Tags imutáveis**: publique a imagem endurecida com tag por digest/commit
  (ex.: `app:1.2.3-shielded`). A imagem suja original continua no registry para
  rollback/diagnóstico.
- **Rode o hardening só uma vez por imagem**: o overlay é idempotente, mas não faz
  sentido reaplicar sobre uma imagem já endurecida (modo perfil `none` ou tags
  diferentes para evitar confusão).
- **Kubernetes/OpenShift**:
  - rode como non-root (o wrapper preserva o `USER` da base; se a base é root, corrija
    isso primeiro — ou aceite o aviso do baseline).
  - `securityContext.readOnlyRootFilesystem: true` é **complementar**, não trivial:
    o WildFly escreve em `standalone/configuration/logging.properties`,
    `standalone/configuration/standalone_xml_history`, `standalone/tmp`,
    `standalone/log` e em partes de `standalone/data`. Para usar rootfs read-only,
    monte `emptyDir` nesses caminhos — e teste com a versão exata do EAP/WildFly;
    o `USER` arbitrário do OpenShift (uid desconhecido, gid 0) é suportado pelo
    jboss-shield (permissões 444/555 e diretórios sticky com grupo do runtime).
  - probes de readiness/liveness na porta de management continuam funcionando
    (`/console/` desabilitado, API de management ativa).
- **Validação pós-deploy**: além do `90-verify` no build, faça um smoke test HTTP da
  aplicação (o `tests/e2e-wildfly.sh` é um exemplo executável).
