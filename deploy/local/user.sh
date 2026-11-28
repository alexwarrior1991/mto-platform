#!/usr/bin/env bash
# Crea en el realm del entorno local un usuario con todos los perfiles (los roles de realm mto-*), para entrar
# en los dos frontales. El realm desplegado no trae ninguno: se monta sin los ficheros -dev.json, como en
# OpenShift (deploy/README.md, El realm), asi que aqui no existen config.responsable y los demas de compose.
#
#   deploy/local/user.sh                    # local.admin, con una contrasena generada que se dice al final
#   deploy/local/user.sh ana secreto123     # ese usuario con esa contrasena
#
# Si el usuario ya existe, le pone la contrasena y los perfiles otra vez.
set -euo pipefail
# shellcheck source=deploy/local/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
necesita kubectl

usuario=${1:-local.admin}
contrasena=${2:-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')}

# kcadm dentro del pod de Keycloak, con el administrador de arranque que el operador le deja en el entorno. Las
# comillas simples son a proposito: lo expande el shell del pod.
# shellcheck disable=SC2016
k -n "$MTO_NAMESPACE" exec -i mto-keycloak-0 -- env "USUARIO=$usuario" "CONTRASENA=$contrasena" bash -euc '
  kcadm() { /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm-local.config; }
  kcadm config credentials --server http://localhost:8080 --realm master \
    --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null
  if [ -z "$(kcadm get users -r mto -q "username=$USUARIO" -q exact=true --fields id --format csv --noquotes)" ]; then
    kcadm create users -r mto -s "username=$USUARIO" -s enabled=true -s emailVerified=true \
      -s "email=$USUARIO@mto.local" -s firstName=Local -s lastName=Kind
  fi
  kcadm set-password -r mto --username "$USUARIO" --new-password "$CONTRASENA"
  perfiles=""
  for perfil in $(kcadm get roles -r mto --fields name --format csv --noquotes | grep "^mto-"); do
    perfiles="$perfiles --rolename $perfil"
  done
  # shellcheck disable=SC2086
  kcadm add-roles -r mto --uusername "$USUARIO" $perfiles
  rm -f /tmp/kcadm-local.config
'

echo
echo "Usuario del realm mto: $usuario / $contrasena (con todos los perfiles mto-*)."
