#!/usr/bin/env bash
# Renderiza un entorno como lo haria Argo CD: la App of Apps (apps/ con values-<entorno>.yaml) y, por cada
# Application que genera, su chart con sus ficheros de values en el mismo orden y saltando los que no
# existen (ignoreMissingValueFiles). Deja un fichero por Application en el directorio de salida, para
# kubeconform. Lo usan el job deploy del CI y deploy/local/deploy.sh; en local hace falta helm.
#
#   deploy/gitops/scripts/render.sh staging /tmp/render-staging     (o local, crc o prod)
#
# Produccion no renderiza sin la etiqueta de cada imagen (values/prod/<servicio>.yaml), sin la revision del
# realm ni sin la version de las dos imagenes de Red Hat (values/prod/realm.yaml e infra.yaml), como en Argo
# CD. Para comprobar los charts y el resto de los values de prod antes de que esten puestas, RENDER_IMAGE_TAG
# da una etiqueta de ejemplo a todos los servicios, y al realm y a la infraestructura una revision y unas
# imagenes de ejemplo (solo aqui: Argo CD no las ve):
#
#   RENDER_IMAGE_TAG=sha-0000000 deploy/gitops/scripts/render.sh prod /tmp/render-prod
#
# RENDER_APPS_VALUES son ficheros de values de mas para la App of Apps (los de apps/, separados por comas), los
# mismos que argocd_value_files del inventario le da a la Application raiz detras del de su entorno:
#
#   RENDER_APPS_VALUES=values-crc-mini.yaml deploy/gitops/scripts/render.sh crc /tmp/render-crc-mini
#
# RENDER_EXTRA_VALUES es un directorio con values de mas, uno por Application (<release>.yaml: mto-users.yaml,
# mto-realm.yaml...), que se leen los ultimos. Lo usa deploy/local/deploy.sh con deploy/local/overrides, para
# probar en local otra etiqueta u otra revision sin tocar los values (tampoco lo ve Argo CD).
set -euo pipefail

entorno=${1:?uso: render.sh <local|crc|staging|prod> <directorio de salida>}
salida=${2:?uso: render.sh <local|crc|staging|prod> <directorio de salida>}
gitops=$(cd "$(dirname "$0")/.." && pwd)
helm=${HELM:-helm}
# Las imagenes de ejemplo que acompanan a RENDER_IMAGE_TAG: un digest que no existe, solo para renderizar.
digest_ejemplo=sha256:0000000000000000000000000000000000000000000000000000000000000000
ejemplo_redis=registry.redhat.io/rhel9/redis-7@$digest_ejemplo
ejemplo_python=registry.access.redhat.com/ubi9/python-312@$digest_ejemplo

mkdir -p "$salida"
apps=(-f "$gitops/apps/values-$entorno.yaml")
IFS=',' read -ra de_mas <<< "${RENDER_APPS_VALUES:-}"
# ${x[@]+...}: con set -u, bash anterior a la 4.4 (el de macOS) da por no definido un array vacio.
for fichero in ${de_mas[@]+"${de_mas[@]}"}; do
  apps+=(-f "$gitops/apps/$fichero")
done
"$helm" template "mto-$entorno" "$gitops/apps" "${apps[@]}" > "$salida/00-apps.yaml"

# Cada Application en una linea: release|chart|namespace|values1,values2,...
awk '
  /^---/ { if (release != "") print release "|" path "|" ns "|" files; release = ""; path = ""; ns = ""; files = "" }
  /^ *releaseName:/ { release = $2 }
  /^ *path: deploy\/gitops\/charts\// { path = $2 }
  /^ *namespace:/ && in_destination { ns = $2 }
  /^ *destination:/ { in_destination = 1; next }
  /^ *[a-zA-Z]+:/ && !/^ *namespace:/ && !/^ *server:/ { in_destination = 0 }
  /^ *- \.\.\/\.\.\/values\// { files = files (files == "" ? "" : ",") $2 }
  END { if (release != "") print release "|" path "|" ns "|" files }
' "$salida/00-apps.yaml" | while IFS='|' read -r release path namespace files; do
  chart="$gitops/../../$path"
  argumentos=()
  IFS=',' read -ra ficheros <<< "$files"
  for fichero in ${ficheros[@]+"${ficheros[@]}"}; do
    [ -f "$chart/$fichero" ] && argumentos+=(-f "$chart/$fichero")
  done
  if [ -n "${RENDER_EXTRA_VALUES:-}" ] && [ -f "$RENDER_EXTRA_VALUES/$release.yaml" ]; then
    argumentos+=(-f "$RENDER_EXTRA_VALUES/$release.yaml")
  fi
  echo "$release: $(( ${#argumentos[@]} / 2 )) ficheros de values"
  if [ -n "${RENDER_IMAGE_TAG:-}" ]; then
    case "$path" in
      deploy/gitops/charts/mto-service) argumentos+=(--set-string "image.tag=$RENDER_IMAGE_TAG") ;;
      deploy/gitops/charts/mto-realm)
        argumentos+=(--set-string "git.revision=v0.0.0" --set-string "images.python=$ejemplo_python") ;;
      deploy/gitops/charts/mto-infra) argumentos+=(--set-string "redis.image=$ejemplo_redis") ;;
    esac
  fi
  "$helm" template "$release" "$chart" --namespace "$namespace" ${argumentos[@]+"${argumentos[@]}"} > "$salida/$release.yaml"
done
