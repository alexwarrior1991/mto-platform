#!/usr/bin/env bash
# Crea el cluster de kind del entorno local (kind.yaml) y hace que sus pods lleguen a Keycloak por el mismo
# nombre que el navegador. Si el cluster ya existe, lo deja como esta y solo repasa el DNS.
#
#   deploy/local/cluster.sh
set -euo pipefail
# shellcheck source=deploy/local/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
necesita docker kind kubectl

if kind get clusters 2>/dev/null | grep -qx "$MTO_CLUSTER"; then
  echo "El cluster de kind '$MTO_CLUSTER' ya existe."
else
  paso "Crear el cluster de kind '$MTO_CLUSTER'"
  kind create cluster --name "$MTO_CLUSTER" --config "$MTO_KIND_CONFIG" --image "$KIND_NODE_IMAGE" --wait 120s
fi

# El 'iss' de los tokens es http://auth.mto.local:8082 para todos. El navegador llega por /etc/hosts y el puerto
# que kind publica; un pod, por este nombre, que el DNS del cluster lleva al Service de Keycloak (que escucha en
# ese mismo puerto). En OpenShift no hace falta: los pods resuelven el host de la Route como cualquiera.
paso "Llevar $MTO_KEYCLOAK_HOST al Service de Keycloak en el DNS del cluster"
corefile=$(k -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')
if grep -q "name exact $MTO_KEYCLOAK_HOST " <<< "$corefile"; then
  echo "CoreDNS ya lo tiene."
else
  regla="    rewrite stop {\n        name exact $MTO_KEYCLOAK_HOST $MTO_KEYCLOAK_SERVICE\n        answer auto\n    }"
  # shellcheck disable=SC2001  # la regla va delante de la linea, con su sangria: es trabajo de sed
  nuevo=$(sed "s|^\( *\)kubernetes cluster.local|$regla\n&|" <<< "$corefile")
  if ! grep -q "name exact $MTO_KEYCLOAK_HOST " <<< "$nuevo"; then
    echo "No encuentro donde poner la regla en el Corefile de CoreDNS:" >&2
    echo "$corefile" >&2
    exit 1
  fi
  k -n kube-system create configmap coredns --from-literal=Corefile="$nuevo" --dry-run=client -o yaml \
    | k -n kube-system apply -f -
  k -n kube-system rollout restart deployment coredns
  k -n kube-system rollout status deployment coredns --timeout="$MTO_TIMEOUT"
fi
