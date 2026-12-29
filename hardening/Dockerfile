# syntax=docker/dockerfile:1
# =============================================================================
# jboss-shield - overlay de hardening aplicado DEPOIS da imagem "suja" da app.
#
# Uso recomendado (descobre user/JBOSS_HOME da imagem base automaticamente):
#   bin/jboss-shield build -i registry/app:tag-dirty -t registry/app:tag-shielded
#
# Uso manual:
#   docker build -f hardening/Dockerfile \
#     --build-arg BASE_IMAGE=registry/app:tag-dirty \
#     --build-arg SHIELD_RUNTIME_USER=jboss \
#     --build-arg SHIELD_PROFILE=baseline \
#     -t registry/app:tag-shielded .
#
# A imagem base NAO e alterada: por cima dela aplicamos os modulos de
# hardening, sempre com backup/verificacao e mantendo ENTRYPOINT/CMD/WORKDIR.
# =============================================================================
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

# Globais de build da imagem (re-declarados para uso no RUN)
ARG BASE_IMAGE
ARG SHIELD_PROFILE=baseline
ARG SHIELD_MODULES=
ARG SHIELD_RUNTIME_USER=
ARG SHIELD_BASE_IMAGE=
ARG SHIELD_JBOSS_HOME_ARG=
ARG SHIELD_ALLOW_ROOT_RUNTIME=0
ARG SHIELD_MIGRATE_EXPLODED=1
ARG SHIELD_LOCK_LEGACY_DEPLOY=0

LABEL jboss-shield.hardened="true" \
      jboss-shield.profile="${SHIELD_PROFILE}"

USER root

COPY hardening/ /opt/jboss-shield/
RUN chmod +x /opt/jboss-shield/apply.sh /opt/jboss-shield/modules/*.sh \
    && if [ -z "${SHIELD_RUNTIME_USER}" ]; then \
         echo "ERRO: SHIELD_RUNTIME_USER vazio. Use: bin/jboss-shield build -i <base> -t <destino>" >&2; \
         exit 2; \
       fi \
    && SHIELD_BASE_IMAGE="${SHIELD_BASE_IMAGE:-$BASE_IMAGE}" /opt/jboss-shield/apply.sh --require-runtime-user \
    && cat /opt/jboss-shield/manifest.txt

# Restaura o usuario da imagem base (capturado pelo wrapper bin/jboss-shield)
USER ${SHIELD_RUNTIME_USER}
