#!/usr/bin/env bash
#
# Ensambla el realm 'mto' completo sobre el Keycloak local.
#
# El realm BASE lo crea el contenedor al arrancar con --import-realm (mto-realm-local.json): trae
# los ajustes del realm y 'mto-frontend', y nada mas. Todo lo demas -los clientes de cada servicio,
# sus permisos y sus perfiles- lo aporta cada repositorio con su propia importacion parcial, para
# que un rol se pueda cambiar en el mismo commit que el codigo que lo comprueba (SecurityRoles).
#
# EL ORDEN IMPORTA. Un compuesto solo puede nombrar roles de clientes que ya existan en el realm:
# mto-ops-cross-service.json los nombra todos y mto-positions-cross-service.json seis, asi que van
# DESPUES de las parciales que los crean; y la de mto-notification va la PRIMERA, porque los perfiles
# de los demas nombraran sus permisos. Al reves Keycloak responde "App doesn't exist in role
# definitions" y no aplica nada. Y un usuario solo puede llevar un perfil que ya exista: los ficheros
# de desarrollo van al final, detras de los perfiles de puesto que nombran los de mto-resources.
#
# Uso:
#   ./keycloak/apply-partials.sh                 # con los usuarios de desarrollo
#   ./keycloak/apply-partials.sh --no-dev-users  # solo clientes, roles y perfiles
#
# Espera los diez repositorios de servicio como hermanos en el mismo directorio.

set -euo pipefail

KC_URL="${KC_URL:-http://localhost:8082}"
KC_REALM="${KC_REALM:-mto}"
KC_ADMIN_USER="${KC_BOOTSTRAP_ADMIN_USERNAME:-admin}"
KC_ADMIN_PASSWORD="${KC_BOOTSTRAP_ADMIN_PASSWORD:-admin}"

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLATAFORMA="$(dirname "$AQUI")"
HERMANOS="$(dirname "$PLATAFORMA")"

CON_USUARIOS=1
case "${1:-}" in
  --no-dev-users) CON_USUARIOS=0 ;;
  "") ;;
  *) echo "Opcion desconocida: $1 (solo se admite --no-dev-users)" >&2; exit 2 ;;
esac

# Primero las parciales que CREAN los clientes; despues las que los nombran.
FICHEROS=(
  # La primera: notification-inbox y los demas permisos de mto-notification-api los nombraran los
  # perfiles de todos los servicios (cada persona tiene su bandeja), y un compuesto solo puede
  # nombrar roles de un cliente que ya exista.
  "$HERMANOS/mto-notification/keycloak/mto-notification-partial-import.json"
  "$HERMANOS/mto-configuration/keycloak/mto-configuration-partial-import.json"
  "$HERMANOS/mto-stock/keycloak/mto-stock-partial-import.json"
  "$HERMANOS/mto-gateway/keycloak/mto-gateway-partial-import.json"
  # Personal, organizacion y flota: sus perfiles nombran config-read de mto-configuration-api y la
  # bandeja de mto-notification-api, que ya existen. Va antes que mantenimiento porque los perfiles de
  # mantenimiento nombran resources-read (sus selectores de dotacion y vehiculos). Trae dos cuentas de
  # servicio: mto-resources-svc (lee de la Admin API quien tiene cada perfil de puesto) y mto-telematics-svc
  # (la pasarela de los GPS); sus roles se conceden abajo.
  "$HERMANOS/mto-resources/keycloak/mto-resources-partial-import.json"
  "$HERMANOS/mto-maintenance/keycloak/mto-maintenance-partial-import.json"
  "$HERMANOS/mto-users/keycloak/mto-users-partial-import.json"
  # La consola de campo (gRPC): su cuenta de servicio nombra mto-maintenance-api, que ya existe.
  "$HERMANOS/mto-field/keycloak/mto-field-partial-import.json"
  # El control de produccion: sus perfiles nombran roles de mto-configuration-api, mto-resources-api,
  # mto-stock-api y mto-notification-api, y su cuenta de servicio, mto-stock-api; todos existen ya.
  "$HERMANOS/mto-production/keycloak/mto-production-partial-import.json"
  # Los ficheros: solo el cliente mto-files-api y su ops-metrics. Ni perfiles ni cuenta de servicio: los
  # permisos sobre los ficheros de un modulo son los roles de ese modulo. No nombra nada de nadie; va
  # delante del backoffice y de las cruzadas, que si lo nombran a el.
  "$HERMANOS/mto-files/keycloak/mto-files-partial-import.json"
  # El backoffice web solo aporta su cliente de login (Authorization Code con secreto) con los
  # audience mapper hacia todos los API: no declara roles, comprueba los de mto-configuration-api.
  "$HERMANOS/mto-backoffice/keycloak/mto-backoffice-partial-import.json"
  "$AQUI/mto-ops-cross-service.json"
  # Los perfiles de puesto (operario, jefe de equipo, supervisor...): cruzan siete servicios, asi que
  # van detras de todas sus parciales. Los usuarios de puesto de mto-resources-dev.json los nombran.
  "$AQUI/mto-positions-cross-service.json"
  # La cuenta de servicio con la que los ServiceMonitor de OpenShift raspan las metricas de cada servicio:
  # audiencia hacia todos los API, que ya existen; sus roles (solo ops-metrics) se conceden abajo.
  "$AQUI/mto-metrics-cross-service.json"
)

# Los ficheros de desarrollo (usuarios con contrasena 'local' y los secretos fijos de los clientes
# confidenciales) van aparte: sus clientes no se importan tal cual (ver aplicar_desarrollo).
DESARROLLO=()
if [[ $CON_USUARIOS -eq 1 ]]; then
  DESARROLLO=(
    "$HERMANOS/mto-notification/keycloak/mto-notification-dev.json"
    "$HERMANOS/mto-configuration/keycloak/mto-configuration-dev.json"
    "$HERMANOS/mto-stock/keycloak/mto-stock-dev.json"
    "$HERMANOS/mto-maintenance/keycloak/mto-maintenance-dev.json"
    "$HERMANOS/mto-users/keycloak/mto-users-dev.json"
    "$HERMANOS/mto-field/keycloak/mto-field-dev.json"
    # Ademas de los de recursos, los usuarios de cada puesto: detras de mto-positions-cross-service.json.
    "$HERMANOS/mto-resources/keycloak/mto-resources-dev.json"
    "$HERMANOS/mto-production/keycloak/mto-production-dev.json"
    "$HERMANOS/mto-backoffice/keycloak/mto-backoffice-dev.json"
  )
fi

# Se comprueban todos antes de aplicar ninguno: dejar el realm a medias por un fichero que falta
# es peor que no haber empezado.
faltan=0
for fichero in "${FICHEROS[@]}" ${DESARROLLO[@]+"${DESARROLLO[@]}"}; do
  if [[ ! -f "$fichero" ]]; then
    echo "No se encuentra $fichero" >&2
    faltan=1
  fi
done
if [[ $faltan -eq 1 ]]; then
  echo >&2
  echo "Los once repositorios tienen que estar como hermanos en $HERMANOS." >&2
  exit 1
fi

for herramienta in curl python3; do
  command -v "$herramienta" >/dev/null || { echo "Hace falta $herramienta" >&2; exit 1; }
done

# En MSYS2, Cygwin o Git Bash, 'python3' suele ser el Python NATIVO de Windows, y ese no entiende
# las rutas del shell: un '/drives/c/...' o un '/c/...' no significan nada para el. Bash resuelve
# el [[ -f ]] de arriba y Python despues no encuentra el fichero, de modo que la comprobacion
# previa da via libre y la ejecucion revienta a mitad de camino, que es justo lo que esa
# comprobacion existe para evitar.
#
#   FileNotFoundError: [Errno 2] No such file or directory:
#   '/drives/c/Users/.../mto-configuration/keycloak/mto-configuration-partial-import.json'
#
# cygpath es la traduccion oficial y solo existe en esos entornos; fuera de ellos la ruta ya
# sirve tal cual y la funcion no hace nada.
ruta_nativa() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -w "$1"
  else
    printf '%s' "$1"
  fi
}

echo "Pidiendo token de administrador a $KC_URL"
# end="" y no un print a secas: en Windows, print() traduce el \n a \r\n, y la sustitucion de
# ordenes de bash quita el salto de linea final PERO NO EL RETORNO DE CARRO. El token queda con un
# \r pegado, la cabecera sale como 'Authorization: Bearer eyJ...\r' y el analizador HTTP la
# rechaza por malformada: 400 con el cuerpo vacio y NADA en el log de Keycloak, porque la peticion
# no llega a su codigo. El sintoma no se parece en nada a su causa.
TOKEN="$(curl -sS --fail-with-body -X POST \
  "$KC_URL/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli \
  -d "username=$KC_ADMIN_USER" -d "password=$KC_ADMIN_PASSWORD" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["access_token"], end="")')"

# Ultima linea de defensa: cualquier \r que llegue hasta aqui, venga de donde venga, rompe la
# cabecera igual. Es la segunda vez que este guion se cae por no traducir entre el mundo de bash y
# el de Windows, asi que se limpia y ya.
TOKEN="${TOKEN//$'\r'/}"

if [[ -z "$TOKEN" ]]; then
  echo "No se ha podido obtener el token de administrador de $KC_URL" >&2
  exit 1
fi

# El rol por defecto del realm (default-roles-mto): el compuesto que Keycloak da a todo usuario que
# crea el mismo, por la consola, por kcadm o por mto-users, y que trae offline_access. Se lee del
# realm en vez de escribir su nombre: es de Keycloak, no de ningun fichero de aqui.
rol_por_defecto_del_realm() {
  curl -sS --fail-with-body "$KC_URL/admin/realms/$KC_REALM" \
    -H "Authorization: Bearer $TOKEN" \
    | python3 -c 'import json,sys; print((json.load(sys.stdin).get("defaultRole") or {}).get("name", ""), end="")'
}

# Aplica un fichero con partialImport. Con 'sin-secretos' deja fuera los clientes que solo traen
# {clientId, secret}: de esos se encarga poner_secretos. Con un tercer argumento, ese rol de realm se
# anade a los realmRoles de cada usuario del fichero (ver ROL_POR_DEFECTO, abajo).
importar() {
  local fichero="$1" modo="${2:-}" rol_de_usuarios="${3:-}" nombre cuerpo respuesta
  nombre="$(basename "$fichero")"
  echo "Aplicando $nombre"

  # La estrategia por defecto de partialImport es FAIL: sin ifResourceExists el script no se puede
  # reejecutar. Y tiene que ser OVERWRITE y no SKIP porque una importacion parcial reescribe el rol
  # entero: con SKIP, mto-ops-cross-service.json se saltaria por existir ya el rol y el perfil de
  # explotacion se quedaria sin el Actuator de stock y del gateway, que es justo para lo que existe.
  cuerpo="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
if sys.argv[2] == "sin-secretos":
    clientes = [c for c in d.get("clients", []) or [] if not set(c) <= {"clientId", "secret"}]
    if clientes:
        d["clients"] = clientes
    else:
        d.pop("clients", None)
if sys.argv[3]:
    for usuario in d.get("users", []) or []:
        roles = usuario.setdefault("realmRoles", [])
        if sys.argv[3] not in roles:
            roles.append(sys.argv[3])
d["ifResourceExists"] = "OVERWRITE"
json.dump(d, sys.stdout)
' "$(ruta_nativa "$fichero")" "$modo" "$rol_de_usuarios")"

  respuesta="$(curl -sS --fail-with-body -X POST \
    "$KC_URL/admin/realms/$KC_REALM/partialImport" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    --data-binary "$cuerpo")"

  python3 -c '
import json, sys
r = json.loads(sys.argv[1] or "{}")
print("   ", r.get("overwritten", 0), "sobrescritos,", r.get("added", 0), "anadidos,", r.get("skipped", 0), "omitidos")
' "$respuesta"
}

for fichero in "${FICHEROS[@]}"; do
  importar "$fichero"
done

# El id interno de un cliente por su clientId, o vacio si no esta en el realm.
id_de_cliente() {
  curl -sS --fail-with-body "$KC_URL/admin/realms/$KC_REALM/clients?clientId=$1" \
    -H "Authorization: Bearer $TOKEN" \
    | python3 -c 'import json,sys; c=json.load(sys.stdin); print(c[0]["id"] if c else "", end="")'
}

# Los ficheros de desarrollo no se importan tal cual. Una importacion parcial con OVERWRITE
# sustituye el cliente ENTERO por lo que trae el fichero, y los de desarrollo reabren cada cliente
# confidencial solo con {clientId, secret}. Medido sobre Keycloak 26.1.5 con un realm recien
# creado: tras aplicarlos, mto-backoffice se quedaba sin redirect URI, sin post-logout y sin sus
# cinco audience mapper, asi que el login no podia funcionar; y las tres cuentas de servicio
# (mto-configuration-svc, mto-maintenance-svc y mto-users-svc) sin su audiencia hacia
# mto-stock-api, sin la cuenta de servicio y con el flujo de navegador abierto.
#
# Ese era tambien el origen del 'serviceAccountsEnabled' en false que este guion reponia con un
# paso propio convencido de que partialImport no aplicaba el flag: si lo aplica, y lo que lo borraba
# era el fichero de desarrollo. Ahora de esos ficheros se importa todo menos los clientes que solo
# traen el secreto, y el secreto se pone sobre el cliente ya importado. scripts/check_applied_realm.py
# lo comprueba en el CI contra un Keycloak de verdad.
poner_secretos() {
  local fichero="$1" pares cliente secreto id_cliente representacion
  pares="$(python3 -c '
import json, sys
for c in json.load(open(sys.argv[1], encoding="utf-8")).get("clients", []) or []:
    if set(c) <= {"clientId", "secret"} and "secret" in c:
        print(c["clientId"] + "\t" + c["secret"])
' "$(ruta_nativa "$fichero")")"

  [[ -z "$pares" ]] && return 0

  while IFS=$'\t' read -r cliente secreto; do
    # El \r de Windows: sin quitarlo, el clientId viaja dentro de la URL y el secreto con el.
    cliente="${cliente//$'\r'/}"
    secreto="${secreto//$'\r'/}"
    [[ -z "$cliente" ]] && continue

    echo "    secreto local de $cliente"
    id_cliente="$(id_de_cliente "$cliente")"
    if [[ -z "$id_cliente" ]]; then
      echo "   no esta en el realm; se omite" >&2
      continue
    fi

    # Se lee el cliente entero y se devuelve con el secreto, en vez de mandar solo el secreto: un
    # PUT parcial funciona en Keycloak por casualidad, no por contrato.
    representacion="$(curl -sS --fail-with-body "$KC_URL/admin/realms/$KC_REALM/clients/$id_cliente" \
      -H "Authorization: Bearer $TOKEN" \
      | python3 -c 'import json,sys; d=json.load(sys.stdin); d["secret"]=sys.argv[1]; json.dump(d,sys.stdout)' "$secreto")"

    curl -sS --fail-with-body -X PUT \
      "$KC_URL/admin/realms/$KC_REALM/clients/$id_cliente" \
      -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
      --data-binary "$representacion"
  done <<< "$pares"
}

# Los usuarios de desarrollo llevan en su fichero solo sus perfiles, y partialImport no anade los
# roles por defecto del realm: se quedaban sin offline_access, y quien pide ese scope (mto-mobile, para
# trabajar sin cobertura) recibia 'not_allowed: Offline tokens not allowed for the user or client'.
# Las aplicaciones web no lo piden, asi que nada mas fallaba. Se les anade aqui, al importarlos, en vez
# de en los ocho ficheros: un usuario de desarrollo nuevo lo recibe sin que nadie se acuerde. Como la
# importacion es OVERWRITE, cada pasada los deja igual. scripts/check_applied_realm.py entra con cada
# uno pidiendo offline_access.
ROL_POR_DEFECTO=""
if [[ $CON_USUARIOS -eq 1 ]]; then
  ROL_POR_DEFECTO="$(rol_por_defecto_del_realm)"
  ROL_POR_DEFECTO="${ROL_POR_DEFECTO//$'\r'/}"
  if [[ -z "$ROL_POR_DEFECTO" ]]; then
    echo "El realm '$KC_REALM' no dice su rol por defecto; los usuarios de desarrollo se quedarian sin offline_access." >&2
    exit 1
  fi
  echo "Los usuarios de desarrollo llevaran ademas el rol por defecto del realm, $ROL_POR_DEFECTO"
fi

for fichero in ${DESARROLLO[@]+"${DESARROLLO[@]}"}; do
  importar "$fichero" sin-secretos "$ROL_POR_DEFECTO"
  poner_secretos "$fichero"
done

# Lo que una importacion parcial no puede traer: los roles de la cuenta de servicio de un cliente.
# mto-maintenance-svc llama a mto-stock y necesita stock-read y stock-write de mto-stock-api, pero
# un partialImport no asigna roles a usuarios de servicio y la parcial de mantenimiento tampoco
# deberia decidir por si sola que puede tocar en el almacen de otro. Se hace aqui, en el entorno
# local, por la API de administracion; en un entorno desplegado es una decision que se toma en la
# consola (Clients -> mto-maintenance-svc -> Service accounts roles). Reejecutable: asignar un rol
# que ya esta asignado no cambia nada.
conceder_roles_de_servicio() {
  local cliente_svc="$1" cliente_api="$2"; shift 2
  local roles=("$@")
  echo "Concediendo a la cuenta de servicio de $cliente_svc los roles ${roles[*]} de $cliente_api"

  local id_svc id_api usuario_svc
  id_svc="$(id_de_cliente "$cliente_svc")"
  id_api="$(id_de_cliente "$cliente_api")"
  if [[ -z "$id_svc" || -z "$id_api" ]]; then
    echo "   no se encuentra $cliente_svc o $cliente_api en el realm; se omite" >&2
    return 0
  fi

  # Sin el '|| true' la respuesta de error se comeria el pipefail y el mensaje moriria con ella.
  # Lo que se busca aqui es que un fallo se lea, no que se adivine: antes, un 400 en esta llamada
  # salia como un KeyError de Python que no nombraba ni el cliente ni el motivo.
  local respuesta
  respuesta="$(curl -sS --fail-with-body "$KC_URL/admin/realms/$KC_REALM/clients/$id_svc/service-account-user" \
    -H "Authorization: Bearer $TOKEN" || true)"
  usuario_svc="$(printf '%s' "$respuesta" \
    | python3 -c 'import json,sys
try:
    print(json.load(sys.stdin).get("id", ""), end="")
except Exception:
    print("", end="")')"
  if [[ -z "$usuario_svc" ]]; then
    echo "   no se ha podido obtener la cuenta de servicio de $cliente_svc." >&2
    echo "   Keycloak respondio: $respuesta" >&2
    echo "   Suele significar que el cliente no tiene la cuenta de servicio activa. Compruebalo con:" >&2
    echo "     kcadm.sh get clients -r $KC_REALM -q clientId=$cliente_svc --fields serviceAccountsEnabled" >&2
    return 1
  fi

  local cuerpo
  cuerpo="$(curl -sS --fail-with-body "$KC_URL/admin/realms/$KC_REALM/clients/$id_api/roles" \
    -H "Authorization: Bearer $TOKEN" | python3 -c '
import json, sys
pedidos = set(sys.argv[1:])
roles = [{"id": r["id"], "name": r["name"]} for r in json.load(sys.stdin) if r["name"] in pedidos]
faltan = pedidos - {r["name"] for r in roles}
if faltan:
    sys.exit("roles inexistentes en el cliente: " + ", ".join(sorted(faltan)))
json.dump(roles, sys.stdout)
' "${roles[@]}")"

  curl -sS --fail-with-body -X POST \
    "$KC_URL/admin/realms/$KC_REALM/users/$usuario_svc/role-mappings/clients/$id_api" \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    --data-binary "$cuerpo"
  echo "    hecho"
}

conceder_roles_de_servicio mto-maintenance-svc mto-stock-api stock-read stock-write

# mto-field lee los turnos de una posesion y cuenta el inicio y el fin de cada tarea a mto-maintenance
# con su propia cuenta de servicio: lectura y escritura ordinaria, nada de maintenance-delete ni de
# maintenance-supervise.
conceder_roles_de_servicio mto-field-svc mto-maintenance-api maintenance-read maintenance-write

# mto-users administra usuarios, roles y perfiles del realm por la Admin API con SU PROPIA cuenta de
# servicio (nada del realm master). realm-management es un cliente mas del realm, asi que la misma
# funcion sirve. Son los seis roles minimos: ver y buscar usuarios, gestionarlos (incluidos sus
# role-mappings), ver y buscar clientes y leer los roles de realm (los perfiles). Ni manage-realm ni
# manage-clients ni realm-admin: la API asigna roles, no los crea.
conceder_roles_de_servicio mto-users-svc realm-management view-users query-users manage-users view-clients query-clients view-realm

# mto-notification lee los eventos de acceso y de administracion del realm por la Admin API y
# resuelve las direcciones de correo de una audiencia: view-events y los cinco roles de solo
# lectura del directorio. Nunca manage-events (ni reconfigura ni borra eventos) ni manage-users:
# es un lector.
conceder_roles_de_servicio mto-notification-svc realm-management view-events view-users query-users view-clients query-clients view-realm

# mto-resources lee de la Admin API quien tiene cada perfil de puesto (mto-position-*), para su informe de
# discrepancias entre el perfil y la categoria de cada persona: ver y buscar usuarios, y view-realm, que es
# lo que pide leer los miembros de un rol de realm. Nada que escriba: ni manage-users ni manage-realm.
conceder_roles_de_servicio mto-resources-svc realm-management view-users query-users view-realm

# La pasarela de los dispositivos GPS manda sus posiciones a mto-resources con su propia cuenta de servicio:
# solo resources-telematics-write, que no abre nada mas.
conceder_roles_de_servicio mto-telematics-svc mto-resources-api resources-telematics-write

# mto-production registra en mto-stock la salida del material gastado en un parte: stock-read y
# stock-write de mto-stock-api, como mto-maintenance-svc.
conceder_roles_de_servicio mto-production-svc mto-stock-api stock-read stock-write

# Las metricas de cada servicio (/actuator/prometheus; en mto-files, que es Quarkus, /q/metrics) piden
# ops-metrics de SU API. La cuenta con la que las raspa Prometheus lleva ese rol en todos y nada mas: ni ops-write ni un permiso de negocio, que
# es la diferencia con el perfil mto-ops de una persona.
for api in mto-configuration-api mto-stock-api mto-gateway-api mto-maintenance-api mto-users-api \
           mto-notification-api mto-field-api mto-resources-api mto-production-api mto-files-api; do
  conceder_roles_de_servicio mto-metrics-svc "$api" ops-metrics
done

# Los eventos del realm no los trae ninguna parcial: son ajustes del realm, no de un cliente, y
# viven en mto-realm.json (el local los lleva iguales; scripts/check_realm_consistency.py lo
# exige). El --import-realm del contenedor ya los aplica al crear el realm, pero solo entonces: un
# Keycloak que ya tenia el realm de antes de que existieran los eventos, o un entorno desplegado
# donde el realm se importo una vez, se quedaria sin ellos y mto-notification leeria una lista
# vacia sin que nada fallara. Por la API es reejecutable: un PUT con los mismos valores no cambia
# nada.
configurar_eventos_del_realm() {
  local base="$AQUI/mto-realm.json" local_="$AQUI/mto-realm-local.json"
  echo "Configurando los eventos del realm desde $(basename "$base")"

  local eventos
  eventos="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
claves = ("eventsEnabled", "eventsExpiration", "eventsListeners", "enabledEventTypes",
          "adminEventsEnabled", "adminEventsDetailsEnabled")
faltan = [c for c in claves if c not in d]
if faltan:
    sys.exit("mto-realm.json no declara " + ", ".join(faltan))
json.dump({c: d[c] for c in claves}, sys.stdout)
' "$(ruta_nativa "$base")")"

  curl -sS --fail-with-body -X PUT \
    "$KC_URL/admin/realms/$KC_REALM/events/config" \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    --data-binary "$eventos"

  # La caducidad de los eventos de administracion no esta en events/config: es el atributo de
  # realm adminEventsExpiration. Y el SMTP, que solo el realm local declara (Mailpit), va en el
  # mismo PUT cuando se aplican los usuarios de desarrollo; con --no-dev-users no se toca, porque
  # en un entorno desplegado el correo se configura en la consola. Se lee el realm entero y se
  # devuelve con lo cambiado, como con los secretos: un PUT parcial funciona por casualidad.
  local smtp=sin-smtp
  if [[ $CON_USUARIOS -eq 1 ]]; then
    smtp=con-smtp
  fi
  local representacion
  representacion="$(curl -sS --fail-with-body "$KC_URL/admin/realms/$KC_REALM" \
    -H "Authorization: Bearer $TOKEN" \
    | python3 -c '
import json, sys
realm = json.load(sys.stdin)
base = json.load(open(sys.argv[1], encoding="utf-8"))
atributos = realm.get("attributes") or {}
atributos.update(base.get("attributes") or {})
realm["attributes"] = atributos
if sys.argv[2] == "con-smtp":
    smtp = json.load(open(sys.argv[3], encoding="utf-8")).get("smtpServer")
    if smtp:
        realm["smtpServer"] = smtp
json.dump(realm, sys.stdout)
' "$(ruta_nativa "$base")" "$smtp" "$(ruta_nativa "$local_")")"

  curl -sS --fail-with-body -X PUT \
    "$KC_URL/admin/realms/$KC_REALM" \
    -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
    --data-binary "$representacion"
  echo "    hecho"
}

configurar_eventos_del_realm

echo
echo "Realm '$KC_REALM' ensamblado."
