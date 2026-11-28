#!/usr/bin/env bash
# Levanta el entorno local entero sobre kind, de cero o sobre lo que ya haya: el cluster, los operadores, los
# secretos y la plataforma por ondas. Cada paso es su script, y se puede repetir solo (deploy/local/README.md).
#
#   deploy/local/up.sh                     # todo
#   deploy/local/up.sh infra realm users   # el cluster, los operadores, los secretos y solo esas Applications
set -euo pipefail
aqui=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

"$aqui/cluster.sh"
"$aqui/operators.sh"
"$aqui/secrets.sh"
"$aqui/deploy.sh" "$@"
