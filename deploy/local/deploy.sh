#!/usr/bin/env bash
# Despliega el entorno local en el cluster de kind: renderiza cada Application de deploy/gitops con sus values
# de local, exactamente como lo haria Argo CD (deploy/gitops/scripts/render.sh, el mismo render que valida el
# CI), y aplica el resultado en el orden de sus ondas, esperando a que cada onda este sana antes de la
# siguiente. Sin Argo CD: asi se despliega lo que hay en este checkout, sin subirlo a ningun sitio.
#
#   deploy/local/deploy.sh                 # todo, por ondas
#   deploy/local/deploy.sh infra realm     # solo esas Applications (en su orden)
#
# Lo que imita de Argo CD, con las mismas anotaciones de los charts:
# - la onda de cada Application (argocd.argoproj.io/sync-wave de deploy/gitops/apps): no empieza una onda hasta
#   que todo lo de la anterior esta sano;
# - dentro de una Application, la onda de cada recurso (la base antes que Keycloak) y los hooks: un Job con
#   hook se borra y se vuelve a crear en cada pasada (BeforeHookCreation), y los PostSync van al final;
# - "sano" es lo que mira Argo CD de cada tipo: un Deployment desplegado, un Job terminado, y los recursos de
#   los operadores (Cluster, Database, RabbitmqCluster, Keycloak) en su condicion de listo.
# Lo que no hace: ni prune, ni selfHeal, ni reintentos. Quitar algo de los charts no lo borra del cluster.
#
# Si existe deploy/local/overrides/<release>.yaml (mto-users.yaml, mto-realm.yaml...), se anade al final de los
# values de esa Application: otra etiqueta de imagen, otra revision del realm. Ese directorio no se sube a Git.
set -euo pipefail
# shellcheck source=deploy/local/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
necesita kubectl helm

diagnostico() {
  echo >&2
  echo "No ha quedado sano. Asi esta $MTO_NAMESPACE:" >&2
  k -n "$MTO_NAMESPACE" get pods -o wide >&2 || true
  k -n "$MTO_NAMESPACE" get events --sort-by=.lastTimestamp 2>/dev/null | tail -15 >&2 || true
}

trabajo=$(mktemp -d)
desplegando=""
al_salir() {
  local codigo=$?
  if [ "$codigo" -ne 0 ] && [ -n "$desplegando" ]; then diagnostico; fi
  rm -rf "$trabajo"
}
trap al_salir EXIT

paso "Renderizar el entorno local como Argo CD"
RENDER_EXTRA_VALUES=${MTO_LOCAL_OVERRIDES:-$LOCAL/overrides} "$GITOPS/scripts/render.sh" local "$trabajo/render"

# Cada Application en una linea: onda y release, de menor a mayor onda.
awk '
  /^---/ { if (release != "") print onda, release; release = ""; onda = 0 }
  /argocd.argoproj.io\/sync-wave:/ { gsub(/"/, "", $2); onda = $2 }
  /^ *releaseName:/ { release = $2 }
  END { if (release != "") print onda, release }
' "$trabajo/render/00-apps.yaml" | sort -n > "$trabajo/aplicaciones"

if [ $# -gt 0 ]; then
  for pedida in "$@"; do
    grep -q " mto-$pedida\$" "$trabajo/aplicaciones" || { echo "No hay ninguna Application '$pedida' en deploy/gitops/apps." >&2; exit 2; }
  done
  elegidas=$(printf 'mto-%s\n' "$@")
  grep -F -w -f <(echo "$elegidas") "$trabajo/aplicaciones" > "$trabajo/elegidas"
  mv "$trabajo/elegidas" "$trabajo/aplicaciones"
fi

# Parte el render de una Application en un fichero por recurso, con nombre <fase>.<onda>.<n>.yaml: la fase es
# 2 para un hook PostSync y 1 para todo lo demas (un hook Sync corre con los recursos de su onda), y la onda,
# la de su anotacion sync-wave mas 500 (para que una negativa ordene bien como texto).
partir() {
  local release=$1 destino=$2
  mkdir -p "$destino"
  awk -v destino="$destino" '
    function volcar() {
      if (documento ~ /(^|\n)kind:/) {
        n++
        fichero = sprintf("%s/%d.%03d.%03d.yaml", destino, fase, onda + 500, n)
        printf "%s", documento > fichero
        close(fichero)
      }
      documento = ""; fase = 1; onda = 0
    }
    BEGIN { fase = 1; onda = 0 }
    /^---/ { volcar(); next }
    /argocd.argoproj.io\/sync-wave:/ { valor = $2; gsub(/"/, "", valor); onda = valor }
    /argocd.argoproj.io\/hook: *PostSync/ { fase = 2 }
    { documento = documento $0 "\n" }
    END { volcar() }
  ' "$trabajo/render/$release.yaml"
}

# El tipo y el nombre del recurso de un fichero: "Deployment mto-users".
recurso() {
  awk '/^kind:/ && tipo == "" { tipo = $2 } /^  name:/ && nombre == "" { nombre = $2 } END { print tipo, nombre }' "$1"
}

aplicar() {
  local fichero=$1 tipo nombre
  read -r tipo nombre < <(recurso "$fichero")
  # Un Job no se puede modificar: como el hook de Argo CD con BeforeHookCreation, se borra y se vuelve a crear.
  if [ "$tipo" = Job ]; then
    k -n "$MTO_NAMESPACE" delete job "$nombre" --ignore-not-found --wait=true >/dev/null
  fi
  k -n "$MTO_NAMESPACE" apply -f "$fichero"
}

# Lo ultimo que dijo cada contenedor del ultimo pod de un Job, los de inicio tambien: el que fallo puede ser
# cualquiera, y los que no llegaron a arrancar no tienen nada que decir.
ultimas_lineas() {
  local pod contenedor
  pod=$(k -n "$MTO_NAMESPACE" get pods -l "job-name=$1" --sort-by=.metadata.creationTimestamp -o name | tail -1)
  [ -n "$pod" ] || return 0
  for contenedor in $(k -n "$MTO_NAMESPACE" get "$pod" -o jsonpath='{.spec.initContainers[*].name} {.spec.containers[*].name}'); do
    k -n "$MTO_NAMESPACE" logs "$pod" -c "$contenedor" --tail=15 2>/dev/null | sed "s/^/  [$contenedor] /" || true
  done
}

# Espera a que un Job termine, bien o mal: kubectl wait solo sabe esperar una de las dos cosas.
esperar_job() {
  local nombre=$1 limite=$((SECONDS + ${MTO_TIMEOUT%s})) estado
  while [ "$SECONDS" -lt "$limite" ]; do
    estado=$(k -n "$MTO_NAMESPACE" get job "$nombre" \
      -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}{" "}{end}' 2>/dev/null || true)
    case " $estado" in
      *" Complete "*) echo "job/$nombre terminado"; return 0 ;;
      *" Failed "*)
        echo "El Job $nombre ha fallado. Las ultimas lineas de su ultimo pod:" >&2
        ultimas_lineas "$nombre" >&2
        return 1 ;;
    esac
    sleep 5
  done
  echo "El Job $nombre no ha terminado en $MTO_TIMEOUT." >&2
  return 1
}

esperar() {
  local fichero=$1 tipo nombre
  read -r tipo nombre < <(recurso "$fichero")
  case "$tipo" in
    Deployment) k -n "$MTO_NAMESPACE" rollout status "deployment/$nombre" --timeout="$MTO_TIMEOUT" ;;
    Job) esperar_job "$nombre" ;;
    Cluster) k -n "$MTO_NAMESPACE" wait --for=condition=Ready "clusters.postgresql.cnpg.io/$nombre" --timeout="$MTO_TIMEOUT" ;;
    Database) k -n "$MTO_NAMESPACE" wait --for=jsonpath='{.status.applied}'=true "databases.postgresql.cnpg.io/$nombre" --timeout="$MTO_TIMEOUT" ;;
    RabbitmqCluster) k -n "$MTO_NAMESPACE" wait --for=condition=AllReplicasReady "rabbitmqclusters.rabbitmq.com/$nombre" --timeout="$MTO_TIMEOUT" ;;
    Keycloak) k -n "$MTO_NAMESPACE" wait --for=condition=Ready "keycloaks.k8s.keycloak.org/$nombre" --timeout="$MTO_TIMEOUT" ;;
  esac
}

desplegando=si
for onda in $(cut -d' ' -f1 "$trabajo/aplicaciones" | uniq); do
  releases=$(awk -v onda="$onda" '$1 == onda { print $2 }' "$trabajo/aplicaciones")
  paso "Onda $onda: $(echo "$releases" | tr '\n' ' ')"
  inicio=$SECONDS
  for release in $releases; do
    partir "$release" "$trabajo/partes/$release"
  done
  # Cada tramo (fase y onda de recurso) de todas las Applications de la onda: se aplica entero y se espera.
  for tramo in $(for release in $releases; do ls "$trabajo/partes/$release"; done | cut -d. -f1,2 | sort -u); do
    for release in $releases; do
      for fichero in "$trabajo/partes/$release/$tramo".*.yaml; do
        if [ -e "$fichero" ]; then aplicar "$fichero"; fi
      done
    done
    for release in $releases; do
      for fichero in "$trabajo/partes/$release/$tramo".*.yaml; do
        if [ -e "$fichero" ]; then esperar "$fichero"; fi
      done
    done
  done
  echo "Onda $onda sana en $((SECONDS - inicio)) s."
done

desplegando=""
paso "Arriba"
cat <<FIN
  SPA           http://localhost:4200
  Backoffice    http://localhost:8085
  API           http://localhost:8090
  Keycloak      http://$MTO_KEYCLOAK_HOST:8082   (127.0.0.1 $MTO_KEYCLOAK_HOST en /etc/hosts)
  gRPC (field)  localhost:9094, en claro

El realm no trae usuarios: deploy/local/user.sh crea uno con todos los perfiles.
FIN
