#!/usr/bin/env bash
# Tira el entorno local: borra el cluster de kind con todo lo que tiene (los datos, los secretos generados y
# las imagenes que descargo el nodo). No queda nada que limpiar a mano.
#
#   deploy/local/down.sh
set -euo pipefail
# shellcheck source=deploy/local/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
necesita kind

kind delete cluster --name "$MTO_CLUSTER"
