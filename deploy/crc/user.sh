#!/usr/bin/env bash
# Crea en el realm de un entorno desplegado un usuario con todos los perfiles (los roles de realm mto-*), para
# entrar en los dos frontales. El realm que aplica el chart mto-realm no trae ninguno: se monta sin los
# ficheros -dev.json, asi que no existen config.responsable y los demas de compose. Pensado para OpenShift
# Local; vale para cualquier proyecto de pruebas, nunca para produccion (un usuario con todo y contrasena fija).
#
#   deploy/crc/user.sh                    # local.admin en mto-crc, con una contrasena generada que se dice al final
#   deploy/crc/user.sh ana secreto123     # ese usuario con esa contrasena
#   MTO_NAMESPACE=mto-staging deploy/crc/user.sh
#
# Usa la sesion de oc que haya (oc login, o eval "$(crc oc-env)" y oc login -u kubeadmin). Si el usuario ya
# existe, le pone la contrasena y los perfiles otra vez.
set -euo pipefail

command -v oc >/dev/null || { echo "Hace falta oc en el PATH (con crc: eval \"\$(crc oc-env)\")." >&2; exit 1; }

namespace=${MTO_NAMESPACE:-mto-crc}
usuario=${1:-local.admin}
contrasena=${2:-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')}

# kcadm dentro del pod de Keycloak, con el administrador de arranque que el operador le deja en el entorno. Las
# comillas simples son a proposito: lo expande el shell del pod.
# shellcheck disable=SC2016
oc -n "$namespace" exec -i mto-keycloak-0 -- env "USUARIO=$usuario" "CONTRASENA=$contrasena" bash -euc '
  kcadm() { /opt/keycloak/bin/kcadm.sh "$@" --config /tmp/kcadm-mto.config; }
  kcadm config credentials --server http://localhost:8080 --realm master \
    --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null
  if [ -z "$(kcadm get users -r mto -q "username=$USUARIO" -q exact=true --fields id --format csv --noquotes)" ]; then
    kcadm create users -r mto -s "username=$USUARIO" -s enabled=true -s emailVerified=true \
      -s "email=$USUARIO@mto.invalid" -s firstName=Local -s lastName=CRC
  fi
  kcadm set-password -r mto --username "$USUARIO" --new-password "$CONTRASENA"
  perfiles=""
  for perfil in $(kcadm get roles -r mto --fields name --format csv --noquotes | grep "^mto-"); do
    perfiles="$perfiles --rolename $perfil"
  done
  # shellcheck disable=SC2086
  kcadm add-roles -r mto --uusername "$USUARIO" $perfiles
  rm -f /tmp/kcadm-mto.config
'

echo
echo "Usuario del realm mto en $namespace: $usuario / $contrasena (con todos los perfiles mto-*)."
