#!/usr/bin/env bash
# Lo que comparten los scripts de este directorio: el nombre del cluster, el namespace, las versiones fijadas
# de lo que se instala y un kubectl que solo habla con el cluster de kind. No se ejecuta: se carga con source.
# shellcheck disable=SC2034  # las variables las usan los scripts que lo cargan

# El cluster de kind y su contexto de kubectl. Con otro nombre conviven varios, pero no a la vez: los puertos de
# localhost son los mismos (kind.yaml).
MTO_CLUSTER=${MTO_CLUSTER:-mto}
MTO_CONTEXT="kind-$MTO_CLUSTER"
# El de deploy/gitops/apps/values-local.yaml.
MTO_NAMESPACE=mto-local
# Cuanto se espera, como mucho, a cada cosa (una onda, un operador).
MTO_TIMEOUT=${MTO_TIMEOUT:-900s}

# El nombre con el que se llega a Keycloak, dentro y fuera del cluster (global.keycloakUrl de
# deploy/gitops/values/local/common.yaml), y el Service al que lo lleva el DNS del cluster.
MTO_KEYCLOAK_HOST=auth.mto.local
MTO_KEYCLOAK_SERVICE="mto-keycloak-nodeport.$MTO_NAMESPACE.svc.cluster.local"

# Versiones fijadas. La imagen del nodo es la de kind v0.30.0 (Kubernetes 1.34), con su digest. Los operadores
# son los de upstream, por sus manifiestos: en OpenShift los instala OLM (deploy/ansible, role operators), y
# Keycloak es alli RHBK, el mismo operador con otro nombre.
KIND_NODE_IMAGE=kindest/node:v1.34.0@sha256:7416a61b42b1662ca6ca89f02028ac133a309a2a30ba309614e8ec94d976dc5a
CNPG_VERSION=1.28.0
RABBITMQ_OPERATOR_VERSION=2.17.0
# La de compose.yaml y la del job realm del CI (26.1), en su ultimo parche.
KEYCLOAK_OPERATOR_VERSION=26.1.5

CNPG_MANIFEST="https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-${CNPG_VERSION%.*}/releases/cnpg-$CNPG_VERSION.yaml"
RABBITMQ_OPERATOR_MANIFEST="https://github.com/rabbitmq/cluster-operator/releases/download/v$RABBITMQ_OPERATOR_VERSION/cluster-operator.yml"
KEYCLOAK_OPERATOR_MANIFESTS="https://raw.githubusercontent.com/keycloak/keycloak-k8s-resources/$KEYCLOAK_OPERATOR_VERSION/kubernetes"

LOCAL=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
GITOPS=$(cd "$LOCAL/../gitops" && pwd)
# La configuracion del cluster de kind: los puertos de localhost. Con otra (otros puertos, un parche de
# containerd) cambian los puertos en los que se llega, no las URLs que conocen los servicios.
MTO_KIND_CONFIG=${MTO_KIND_CONFIG:-$LOCAL/kind.yaml}

# Siempre contra el cluster de kind, sea cual sea el contexto actual de quien ejecuta: estos scripts crean y
# borran cosas, y no deben hacerlo en otro cluster por descuido.
k() {
  kubectl --context "$MTO_CONTEXT" "$@"
}

necesita() {
  local programa
  for programa in "$@"; do
    command -v "$programa" >/dev/null || { echo "Hace falta $programa en el PATH (deploy/local/README.md, Requisitos)." >&2; exit 1; }
  done
}

paso() {
  echo
  echo "== $*"
}
