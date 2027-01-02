#!/usr/bin/env bash
# Crea en el namespace del entorno local los Secret que en OpenShift crea el role secrets de deploy/ansible
# desde el vault, con los mismos nombres y claves (deploy/README.md, Los secretos), y valores generados aqui:
# nada sale de un fichero ni queda en Git. Un Secret que ya existe no se toca, asi que volver a ejecutarlo no
# cambia ninguna contrasena; para estrenarlas, deploy/local/down.sh y otra vez arriba.
#
#   deploy/local/secrets.sh
#
# Opcionales, por variables de entorno (nunca en un fichero del repositorio):
#   GHCR_USERNAME, GHCR_TOKEN   si las imagenes de ghcr.io son privadas: el pull secret ghcr-pull, enlazado a la
#                               cuenta default, como el role projects (un token con read:packages)
#   MTO_GIT_TOKEN               si los repositorios son privados: el Secret mto-git, con el que clona el Job del realm
#   MTO_FILES_S3_ACCESS_KEY_ID, MTO_FILES_S3_SECRET_ACCESS_KEY
#                               el token de R2 de un bucket de pruebas, para que mto-files guarde fotos de verdad
#                               (y su endpoint, en deploy/local/overrides/mto-files.yaml). Sin ellas, unas de
#                               relleno: mto-files arranca y contesta, y subir o ver una foto falla
set -euo pipefail
# shellcheck source=deploy/local/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
necesita kubectl

# 48 caracteres hexadecimales: de sobra para lo que piden el role secrets (16) y la firma de los mensajes (32).
generar() {
  od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
}

existe() {
  k -n "$MTO_NAMESPACE" get secret "$1" >/dev/null 2>&1
}

# crear <nombre> <tipo> [--etiqueta clave=valor] clave=valor...
crear() {
  local nombre=$1 tipo=$2 etiqueta=""
  shift 2
  if [ "${1:-}" = "--etiqueta" ]; then
    etiqueta=$2
    shift 2
  fi
  if existe "$nombre"; then
    echo "$nombre: ya existe, se queda como esta"
    return
  fi
  local argumentos=()
  local par
  for par in "$@"; do
    argumentos+=("--from-literal=$par")
  done
  k -n "$MTO_NAMESPACE" create secret generic "$nombre" --type="$tipo" "${argumentos[@]}" >/dev/null
  k -n "$MTO_NAMESPACE" label secret "$nombre" app.kubernetes.io/part-of=mto ${etiqueta:+"$etiqueta"} >/dev/null
  echo "$nombre: creado"
}

k get namespace "$MTO_NAMESPACE" >/dev/null 2>&1 || k create namespace "$MTO_NAMESPACE"

paso "El usuario de cada base de datos"
# Los de secrets_db_users del role secrets (y de postgres.databases del chart mto-infra).
while read -r servicio usuario; do
  crear "mto-db-$servicio" kubernetes.io/basic-auth --etiqueta cnpg.io/reload=true \
    "username=$usuario" "password=$(generar)"
done <<'USUARIOS'
configuration mto_configuration_user
stock mto_stock_user
maintenance mto_maintenance_user
notification mto_notification_user
field mto_field_user
resources mto_resources_user
production mto_production_user
files mto_files_user
keycloak keycloak
USUARIOS

paso "Redis, la firma de los mensajes y el administrador de Keycloak"
crear mto-redis Opaque "password=$(generar)"
crear mto-messaging Opaque "signature-secret=$(generar)"
crear mto-keycloak-admin Opaque username=admin "password=$(generar)"

paso "Los secretos de los clientes de Keycloak"
# Los de secrets_keycloak_clients del role secrets: build_realm_import.py falla si falta uno.
clientes=()
for cliente in MTO_CONFIGURATION_SVC MTO_MAINTENANCE_SVC MTO_USERS_SVC MTO_NOTIFICATION_SVC MTO_RESOURCES_SVC MTO_PRODUCTION_SVC \
               MTO_TELEMATICS_SVC MTO_FIELD_SVC MTO_METRICS_SVC MTO_BACKOFFICE; do
  clientes+=("KC_CLIENT_SECRET_$cliente=$(generar)")
done
crear mto-keycloak-client-secrets Opaque "${clientes[@]}" KC_SMTP_PASSWORD=

paso "El S3 de mto-files"
# No hay S3 en el cluster: el token de un bucket de R2 si se da, o uno de relleno con el que mto-files arranca
# igual (su sonda no mira el S3).
crear mto-files-s3 Opaque "access-key-id=${MTO_FILES_S3_ACCESS_KEY_ID:-sin-s3}" \
  "secret-access-key=${MTO_FILES_S3_SECRET_ACCESS_KEY:-sin-s3}"

paso "El correo (no hay servidor: vacio)"
crear mto-smtp Opaque username= password=

if [ -n "${MTO_GIT_TOKEN:-}" ]; then
  paso "El token de Git del Job del realm"
  crear mto-git Opaque "token=$MTO_GIT_TOKEN"
fi

if [ -n "${GHCR_TOKEN:-}" ]; then
  paso "El pull secret de ghcr.io"
  : "${GHCR_USERNAME:?Con GHCR_TOKEN hace falta GHCR_USERNAME, el usuario de GitHub del token}"
  # Este si se renueva cada vez: un token caduca.
  k -n "$MTO_NAMESPACE" create secret docker-registry ghcr-pull --docker-server=ghcr.io \
    --docker-username="$GHCR_USERNAME" --docker-password="$GHCR_TOKEN" --dry-run=client -o yaml \
    | k -n "$MTO_NAMESPACE" apply -f - >/dev/null
  k -n "$MTO_NAMESPACE" patch serviceaccount default --type merge -p '{"imagePullSecrets":[{"name":"ghcr-pull"}]}' >/dev/null
  echo "ghcr-pull: creado y enlazado a la cuenta default"
fi
