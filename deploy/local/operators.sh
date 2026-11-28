#!/usr/bin/env bash
# Instala en el cluster de kind los operadores que en OpenShift instala OLM (deploy/ansible, role operators),
# con los manifiestos de upstream en las versiones de common.sh: CloudNativePG, RabbitMQ Cluster Operator y
# Keycloak. El de Keycloak va en el namespace del entorno, que es el que vigila, como RHBK en OpenShift. Sin
# cert-manager (aqui nadie pide un Certificate), sin ODF y sin OpenShift GitOps.
#
#   deploy/local/operators.sh
set -euo pipefail
# shellcheck source=deploy/local/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
necesita kubectl

paso "Crear el namespace $MTO_NAMESPACE"
k create namespace "$MTO_NAMESPACE" --dry-run=client -o yaml | k apply -f -
k label namespace "$MTO_NAMESPACE" app.kubernetes.io/part-of=mto mto.alejandro.com/environment=local --overwrite

# --server-side: el CRD de CloudNativePG no cabe en la anotacion de kubectl apply.
paso "CloudNativePG $CNPG_VERSION"
k apply --server-side --force-conflicts -f "$CNPG_MANIFEST"

paso "RabbitMQ Cluster Operator $RABBITMQ_OPERATOR_VERSION"
k apply --server-side --force-conflicts -f "$RABBITMQ_OPERATOR_MANIFEST"

paso "Keycloak Operator $KEYCLOAK_OPERATOR_VERSION (en $MTO_NAMESPACE)"
k apply --server-side --force-conflicts -f "$KEYCLOAK_OPERATOR_MANIFESTS/keycloaks.k8s.keycloak.org-v1.yml"
k apply --server-side --force-conflicts -f "$KEYCLOAK_OPERATOR_MANIFESTS/keycloakrealmimports.k8s.keycloak.org-v1.yml"
k -n "$MTO_NAMESPACE" apply --server-side --force-conflicts -f "$KEYCLOAK_OPERATOR_MANIFESTS/kubernetes.yml"

paso "Esperar a los operadores"
k -n cnpg-system rollout status deployment cnpg-controller-manager --timeout="$MTO_TIMEOUT"
k -n rabbitmq-system rollout status deployment rabbitmq-cluster-operator --timeout="$MTO_TIMEOUT"
k -n "$MTO_NAMESPACE" rollout status deployment keycloak-operator --timeout="$MTO_TIMEOUT"
