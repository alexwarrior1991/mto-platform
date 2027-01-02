# Desplegar MTO en OpenShift

Un entorno (`staging` o `prod`) en OpenShift, con varias replicas de cada servicio. Sin cluster todavia hay
otros dos, en tu maquina: `crc`, este mismo camino (Ansible y Argo CD) sobre OpenShift Local, el OpenShift de
un nodo, con una replica de cada cosa (`crc/README.md`, una guia paso a paso para quien no conoce OpenShift);
y `local`, los mismos charts sobre kind, sin OpenShift ni Argo CD (`local/README.md`). Dos piezas:

- **Ansible** (`ansible/`) prepara el cluster y el proyecto una vez y cada vez que cambia un secreto: los
  operadores, el proyecto con su cuota, los secretos del vault y la Application raiz de Argo CD.
- **Argo CD** (OpenShift GitOps, `gitops/`) despliega todo lo demas desde Git y lo mantiene igual que Git: la
  infraestructura, el realm y los servicios.

```
deploy/
├── ansible/                       el playbook (site.yml), sus roles y un inventario por entorno
├── gitops/
│   ├── apps/                      la App of Apps: una Application por pieza, en ondas
│   ├── charts/mto-service/        el chart de cada servicio (Deployment, Service, Route, HPA, PDB, ServiceMonitor)
│   ├── charts/mto-infra/          PostgreSQL (CloudNativePG), RabbitMQ, Redis y Keycloak (RHBK)
│   ├── charts/mto-realm/          el realm: un Job con keycloak-config-cli y otro que lo comprueba
│   ├── values/{base,staging,prod} los values de cada Application
│   ├── values/crc                 los de OpenShift Local (crc/)
│   ├── values/local               los del entorno local sobre kind (local/)
│   ├── schemas/                   el esquema de la Route para kubeconform
│   └── scripts/render.sh          renderiza un entorno como Argo CD
├── keycloak/                      build_realm_import.py y un ejemplo de overrides
├── crc/                           OpenShift Local: la guia y un script que crea un usuario del realm
└── local/                         el entorno local: un cluster de kind, los operadores de upstream y los charts por ondas
```

## Requisitos

- OpenShift 4.16 o posterior, con los catalogos `redhat-operators` y `community-operators`.
- Un StorageClass `ReadWriteMany` para el PVC de `mto-configuration` (CephFS de ODF, por ejemplo) y uno por
  defecto `ReadWriteOnce` para PostgreSQL y RabbitMQ.
- Salida a `ghcr.io` (las imagenes), `docker.io` (keycloak-config-cli), `registry.redhat.io` y
  `registry.access.redhat.com` (Redis, Python del Job del realm) y `github.com` (el Job del realm clona los
  repositorios).
- En la maquina que ejecuta Ansible: Python 3.11+, `pip install -r ansible/requirements.txt` y
  `ansible-galaxy collection install -r ansible/requirements.yml -p ansible/collections`. `redhat.openshift`
  4 viene de Automation Hub, que pide el token de console.redhat.com; Galaxy no la tiene como estable. Con el
  token en el entorno basta con declarar el servidor en `ansible.cfg` (o en `~/.ansible.cfg`):

  ```ini
  [galaxy]
  server_list = automation_hub, galaxy

  [galaxy_server.automation_hub]
  url = https://console.redhat.com/api/automation-hub/content/published/
  auth_url = https://sso.redhat.com/auth/realms/redhat-external/protocol/openid-connect/token
  # el token, en ANSIBLE_GALAXY_SERVER_AUTOMATION_HUB_TOKEN

  [galaxy_server.galaxy]
  url = https://galaxy.ansible.com/
  ```

## Paso a paso

```bash
cd deploy/ansible
cp vault.example.yml inventories/staging/group_vars/all/vault.yml   # rellenar
ansible-vault encrypt inventories/staging/group_vars/all/vault.yml
# revisar inventories/staging/group_vars/all/main.yml: la API, el dominio, la cuota...
# y deploy/gitops/values/staging/common.yaml: las URLs publicas, el correo
ansible-playbook -i inventories/staging site.yml --ask-vault-pass
```

Lo primero que hace el playbook, antes de entrar en el cluster, es negarse a seguir con los valores de ejemplo:
una API o unos values de `example.com`, o un inventario con algo obligatorio vacio (la revision de produccion
llega vacia, *Promover a produccion*). Los values que mira son los de este checkout: Argo CD leera los de la
revision que siga el entorno, asi que hay que subirlos.

A partir de ahi Argo CD sincroniza solo. Las etiquetas del playbook (`operators`, `projects`, `secrets`,
`argocd`) ejecutan una parte: cambiar un secreto es `--tags secrets`.

Produccion es lo mismo con `inventories/prod` y `values/prod`, en su cluster (o en el mismo, en otro
proyecto: los nombres de host lo dicen).

## Lo que hace Ansible

| role | que hace |
|---|---|
| `openshift_auth` | pide un token de la API con el usuario del vault (`redhat.openshift.openshift_auth`) y lo revoca al terminar, falle lo que falle |
| `operators` | OpenShift GitOps, CloudNativePG, RabbitMQ Cluster Operator, cert-manager (`operators_cert_manager_enabled: false` si ningun servicio pide un `Certificate`) y ODF (solo la suscripcion: el `StorageCluster` es del cluster; `operators_odf_enabled: false` si ya hay RWX). Espera a que cada CSV este `Succeeded` |
| `projects` | el proyecto (`argocd.argoproj.io/managed-by: openshift-gitops`), su `ResourceQuota` y su `LimitRange`, un `ClusterRole` con los recursos de los operadores que el controlador de Argo CD necesita y su `RoleBinding` en el proyecto, el pull secret de `ghcr.io` (si el vault trae token) anadido a la cuenta `default`, la CA del router en un ConfigMap del proyecto (si `projects_ingress_ca_configmap` lo nombra: *El certificado del router*), la monitorizacion de proyectos de usuario (`enableUserWorkload`, conservando el resto de `cluster-monitoring-config`) y RHBK, que solo se instala por namespace |
| `secrets` | los Secret del vault, con `no_log` (abajo) |
| `argocd` | la comprobacion de salud de `Application` en la instancia de Argo CD (sin ella las ondas no esperan), las credenciales con las que Argo CD lee este repositorio si es privado (`vault_git_token`) y la Application raiz `mto-<entorno>` |

## Lo que despliega Argo CD

La Application raiz renderiza `gitops/apps` con `values-<entorno>.yaml` (`argocd_value_files` del inventario:
detras puede ir otro que apague Applications con `disabledApplications`, como `values-crc-mini.yaml`), y
Ansible le pasa el repositorio y la
revision del inventario (`argocd_repo_url`, `argocd_target_revision`): la raiz y sus hijas siguen la misma, y
promover un entorno es cambiar la de su inventario. Staging sigue `master`; la de produccion llega vacia y el
playbook no sigue sin una etiqueta o un commit (*Promover a produccion*). Cada hija espera a que la onda anterior este sana:

| onda | Application | por que ahi |
|---|---|---|
| 0 | `infra` | PostgreSQL con una base y un rol por servicio (y la de Keycloak), RabbitMQ de tres nodos, Redis y Keycloak |
| 1 | `realm` | el realm, cuando Keycloak responde |
| 2 | `notification`, `configuration`, `stock`, `users` | no dependen de otro servicio para arrancar |
| 3 | `maintenance` | su cola de `mto.resources.exchange` tiene que existir antes de que `mto-resources` publique (`mandatory=true`) |
| 4 | `resources` | la cola de las posiciones de `mto-field` es suya |
| 5 | `field` | |
| 6 | `gateway` | con los servicios ya arriba |
| 7 | `backoffice`, `frontend` | |

Los values de cada Application se leen en capas, del general al particular, y uno que no existe se salta:
`values/base/<fichero>` (lo que no cambia de un entorno a otro: variables, secretos que lee, puertos), luego
`values/<entorno>/common.yaml` (las URLs publicas en `global`, el HPA y, en staging, la etiqueta de las
imagenes) y luego `values/<entorno>/<fichero>` (en produccion, la etiqueta de la imagen de cada servicio). Las variables de entorno son un mapa, asi que las capas se mezclan, y cada valor
pasa por `tpl`: `"{{ .Values.global.keycloakUrl }}/realms/mto"`. Una variable que queda vacia no se pone.
`gitops/scripts/render.sh <entorno> <dir>` hace lo mismo que Argo CD, sin cluster.

## Los secretos

Nada secreto esta en Git: los charts nombran un Secret y una clave, y Ansible los crea desde el vault del
entorno (`ansible/vault.example.yml` dice que lleva; el real se cifra con `ansible-vault` y esta en
`.gitignore`).

| Secret | claves | lo leen |
|---|---|---|
| `mto-db-<servicio>` (configuration, stock, maintenance, notification, field, resources, production, files, keycloak) | `username`, `password` (basic-auth) | CloudNativePG (el rol de la base) y el servicio |
| `mto-rabbitmq-default-user` | `username`, `password` | lo genera el operador de RabbitMQ; los servicios |
| `mto-redis` | `password` | Redis, `mto-configuration` y `mto-stock` |
| `mto-messaging` | `signature-secret` | todos los que publican o consumen (la misma firma para todos) |
| `mto-keycloak-admin` | `username`, `password` | Keycloak (administrador de arranque) y los Jobs del realm |
| `mto-keycloak-client-secrets` | `KC_CLIENT_SECRET_<CLIENTID>` (los nueve clientes confidenciales) y `KC_SMTP_PASSWORD` | el Job del realm (los pone en Keycloak) y cada servicio el suyo |
| `mto-smtp` | `username`, `password` | `mto-notification` |
| `mto-files-s3` | `access-key-id`, `secret-access-key` | `mto-files`: el token de R2 del bucket de ese entorno (`vault_files_s3`). El endpoint y el bucket no son secretos: `S3_ENDPOINT` y `MTO_FILES_BUCKET` de `values/<entorno>/files.yaml` |
| `ghcr-pull` | `.dockerconfigjson` | la cuenta `default` del proyecto, si las imagenes son privadas (`vault_ghcr_token`; vacio, no se crea) |
| `mto-git` | `token` | el Job del realm, si los repositorios son privados (`vault_git_token`; vacio, no se crea, o se quita). El chart lo nombra siempre (`git.tokenSecret`) como opcional: si existe clona con el, si no, sin credenciales |

Una contrasena de PostgreSQL cambiada la vuelve a poner CloudNativePG (etiqueta `cnpg.io/reload`); el
servicio la lee al reiniciarse. Un secreto de cliente cambiado lo pone el Job del realm en la siguiente
sincronizacion de `realm`.

## El realm

Lo aplica el chart `mto-realm` en cada sincronizacion, con los mismos ficheros y en el mismo orden que
`keycloak/apply-partials.sh` en local, **sin ningun `-dev.json`**: ni usuarios con contrasena `local` ni
secretos fijos.

1. Un initContainer clona los repositorios hermanos (`git.revision`, la misma para todos) y otro ejecuta
   `deploy/keycloak/build_realm_import.py`: `mto-realm.json` (el base), encima las doce parciales con la
   semantica del `partialImport` con `OVERWRITE`, lo que el entorno cambia (`overrides`, en
   `values/base/realm.yaml`: las URLs de `mto-frontend` y `mto-backoffice` y el SMTP), los secretos de los
   clientes y, como usuarios `service-account-*`, los roles de cada cuenta de servicio
   (`ROLES_DE_SERVICIO` de `scripts/check_applied_realm.py`, los mismos que concede `apply-partials.sh`).
2. keycloak-config-cli lo aplica con `IMPORT_MANAGED_*=no-delete`: crea y actualiza, nunca borra (lo creado a
   mano en el realm se queda, como con `apply-partials.sh`).
3. Otro Job, al final de la sincronizacion, ejecuta `check_applied_realm.py --no-dev-users --overrides`: si el
   realm no es lo que declaran los ficheros, la sincronizacion de `realm` falla y las ondas siguientes esperan.

Argo CD solo sincroniza cuando lo renderizado cambia, y el chart no cambia porque cambie una parcial en
otro repositorio: el realm se vuelve a aplicar al cambiar `git.revision` o los `overrides`, o con un Sync de
`mto-<entorno>-realm` a mano. Staging clona `master`. En produccion, `git.revision`
(`values/prod/realm.yaml`) es una etiqueta comun a los repositorios, para que el realm cambie solo cuando se
promueve: llega vacia, y sin ella, o con una rama, el chart no renderiza (*Promover a produccion*).

`mto-metrics-svc` (`keycloak/mto-metrics-cross-service.json`) es la cuenta con la que Prometheus raspa
`/actuator/prometheus` (y `/q/metrics` de `mto-files`): `ops-metrics` de cada API y su audiencia.

## El tema de login

El realm pide el tema de login `mto` (`keycloak/themes/mto`, el estilo de las dos aplicaciones; README de la
raiz, *La pagina de login*), y el chart `mto-infra` se lo lleva a Keycloak: un ConfigMap
(`templates/keycloak-login-theme.yaml`, los ficheros de texto en `data` y las letras y el favicon en
`binaryData`) que el recurso `Keycloak` monta en `/opt/keycloak/themes/mto`. El chart lee el tema por un enlace
simbolico, `charts/mto-infra/files/keycloak-theme-mto`, que apunta a `keycloak/themes/mto`: Helm lo sigue (y
avisa, `found symbolic link`) y Argo CD lo admite porque no sale del repositorio. El tema es uno solo, el que
monta el compose.

El operador no tiene un campo para los temas: el montaje va en `spec.unsupported.podTemplate`, que el operador
mezcla con el StatefulSet que genera. En RHBK ese campo no tiene soporte de Red Hat; la alternativa soportada
es una imagen propia de Keycloak con el tema dentro (`keycloak.image`), que este repositorio no construye. El
podTemplate lleva una anotacion con la huella del ConfigMap, para que un tema nuevo reinicie Keycloak (en
produccion Keycloak guarda los temas en cache); si el operador no la pasara al StatefulSet, basta con reiniciar
los pods de Keycloak tras sincronizar.

`keycloak.loginTheme.enabled: false` lo quita (ni ConfigMap ni montaje). El realm sigue pidiendo el tema y
Keycloak entra con el suyo de siempre, con un ERROR en el log por cada pagina de login.

## Varias replicas

Lo que cada servicio necesita para correr con mas de una, y donde esta:

- **Colas quorum.** `APP_RABBITMQ_QUEUES_TYPE=quorum` y `x-delivery-limit` 5 (`values/base/rabbitmq.yaml`)
  en las colas de `mto-stock`, `mto-maintenance`, `mto-notification` y `mto-resources`, sobre un RabbitMQ
  de tres nodos. En local siguen clasicas. La firma de los mensajes es `REQUIRED`: todos firman con el mismo
  secreto.
- **`mto-configuration`** escribe los ficheros de sus trabajos en un PVC `ReadWriteMany` en `/data`
  (`persistence`), que comparten las replicas (`README_ASYNC_JOBS.md` §10 de `mto-configuration`).
- **`mto-backoffice`** guarda la sesion de Vaadin en memoria de un pod, a proposito (sin Spring Session ni
  sesiones en Redis): su Route vuelve al mismo pod con la cookie `mto-backoffice`, TLS `edge` (el chart
  rechaza `passthrough` con cookie, porque el router no la veria), `haproxy.router.openshift.io/timeout` de
  una hora por `@Push`, y un PDB. Detras del router construye su redirect URI con
  `SERVER_FORWARDHEADERSSTRATEGY=native`.
- **`mto-field`** habla gRPC por su propia Route, `passthrough` (el gateway no hace de proxy gRPC y el router
  no habla HTTP/2 en claro con el pod), con el perfil `grpc-tls` y el certificado del serving cert de
  OpenShift (`mto-field-tls`, firmado por la CA del servicio y para `mto-field.<proyecto>.svc`: un cliente de
  fuera la nombra con `--authority` y confia en esa CA, como el simulador con `--tls --ca --authority`). Con
  un certificado del host publico, `certificate.enabled` de cert-manager y sin la anotacion del serving cert.
  `terminationGracePeriodSeconds: 85` y un timeout de la Route de una noche. Cada pod es una replica del bus
  (su id, el nombre del pod).
- **`mto-gateway`** confia en las cabeceras del router (`SERVER_FORWARD_HEADERS_STRATEGY=framework`) y llama a
  cada servicio por su Service. La IP del cliente que apuntan los servicios no sale de ahi, sino de
  `global.gatewayTrustedProxies` (*La IP del cliente*). **`mto-frontend`** llega al gateway por el FQDN de su Service (el resolver de
  nginx no usa los dominios de busqueda).
- Ningun pod recibe las variables de enlace de los Services (`enableServiceLinks: false`): `MTO_STOCK_PORT`
  y las demas se leerian como propiedades.
- Las conexiones a PostgreSQL: ocho servicios con su pool de 10 y el HPA al maximo, mas Keycloak con 20 por
  instancia; `max_connections` de `mto-infra` lleva la cuenta.
- **`mto-files` es Quarkus, no Spring**: su Application no lee `values/base/spring.yaml` ni `rabbitmq.yaml`, y
  `values/base/files.yaml` trae todo lo suyo: sus variables, sus sondas (`/q/health/live` y `/q/health/ready`) y
  sus metricas (`/q/metrics`). Guarda los bytes **fuera del cluster**, en un bucket de Cloudflare R2 por S3
  (`mto-files/docs/cloudflare-r2.md`): cada entorno, su bucket y su token (`mto-files-s3`), y el endpoint de
  `files.yaml`, que llega **de ejemplo**, como los hosts. Su sonda de disponibilidad no mira el S3: con R2 caido
  (o sin bucket todavia) los pods siguen en servicio, y subir o ver una foto dice que no puede. PostgreSQL y el
  bucket se copian juntos: uno sin el otro no sirve. Va detras de `mto-maintenance`, al que pregunta por cada
  defecto al subir su foto, y el gateway lo publica en `/api/files`.
- **Un pod que se va no corta peticiones.** Al borrarlo (un despliegue, un escalado a la baja, un nodo que se
  vacia), Kubernetes lo saca de los endpoints del Service y le manda el SIGTERM a la vez, pero el router y
  los demas pods tardan unos segundos en enterarse y le siguen llamando. El chart le pone un `preStop` que
  duerme `preStop.sleepSeconds` (10 s; 0 lo quita) antes del SIGTERM: mientras, atiende como siempre, y el
  apagado ordenado de Spring (`server.shutdown: graceful`, 30 s por fase) empieza sin nadie llamando. Esa
  espera se descuenta de `terminationGracePeriodSeconds`, asi que la gracia la cuenta: 55 s por defecto
  (10 + 30 y 15 de margen), 85 en `mto-field` (10, 30 de gRPC, 30 de Spring y su adios al bus) y 30 en el
  frontal (10 y 20 para nginx). Un `preStop` que no cabe en la gracia no renderiza. Es un `sleep` del propio
  contenedor (`exec`), no la accion `sleep` de Kubernetes, que en el 1.29 de OpenShift 4.16 aun no esta
  activa; las imagenes de los servicios y la de nginx lo traen. Para que sirva, el SIGTERM tiene que llegar a
  la JVM: tiene que ser el PID 1 del contenedor (`exec java` en el `ENTRYPOINT` de cada imagen).
- Las tres sondas esperan la respuesta `probes.timeoutSeconds` (3 s; Kubernetes da 1 s si no se dice, y una
  pausa de la JVM bastaba para sacar un pod sano del Service o reiniciarlo).

## El certificado del router

Los servicios validan cada token contra la URL publica de Keycloak (`global.keycloakUrl`), que es una Route:
al arrancar, o con el primer token, le piden sus claves por https. Si el certificado con el que el router
sirve las Routes no lo firma una CA publica, la JVM no se fia y el servicio no arranca o responde 401 a todo
(`PKIX path building failed` en su log). **Es lo que pasa en un OpenShift recien instalado**: su certificado
de fabrica lo firma una CA del propio cluster. Dos salidas:

- Dar al router un certificado comodin de una CA publica (o de la CA de la casa, si las imagenes ya confian en
  ella). Es cosa del cluster, y es lo que suponen los values de staging y prod tal como estan.
- O que los servicios confien en la CA del router: `projects_ingress_ca_configmap: mto-ingress-ca` en el
  inventario (el role `projects` copia al proyecto la que publica el operador de ingress, `default-ingress-cert`
  de `openshift-config-managed`) y `trustedCa.configMap: mto-ingress-ca` en `values/<entorno>/common.yaml`,
  con `trustedCa.configMap: ""` en `frontend.yaml` (es nginx: ni llama a Keycloak ni tiene JVM). Cada
  servicio arranca entonces con un contenedor de inicio que anade esa CA al almacen de confianza de su JVM.
  Es lo que hace el entorno `crc`. Vale para cualquier otra CA: un ConfigMap del proyecto con sus certificados
  en PEM.

Lo segundo no llega a quien no es un servicio: el navegador de cada persona, y el Prometheus de la
monitorizacion de usuario, que pide su token a esa misma URL (los ServiceMonitor no llevan `tlsConfig`: con
una CA privada no raspan).

## La IP del cliente

Los servicios apuntan en su auditoria la IP de quien hace un cambio, y la leen del `X-Forwarded-For` que les
escribe `mto-gateway`. El gateway solo se cree el que le llega de los proxies de
`global.gatewayTrustedProxies` (`values/<entorno>/common.yaml`, que llega al gateway como
`GATEWAY_TRUSTED_PROXIES`: IP o CIDR separados por comas; README de `mto-gateway`, *De donde viene la
llamada*). **Llega vacio y hay que ponerlo en cada cluster**: sin el, lo que queda en la auditoria es la IP
del router, o la del pod de `mto-frontend` o de `mto-backoffice` que llamo.

- Que rangos: los de quienes abren la conexion con el gateway. El router: si corre en la red del host
  (`oc -n openshift-ingress get pods -o wide`: sus IP son las de los nodos), los nodos donde corre; si no, la
  red de pods. Y la red de pods (`oc get network.config cluster -o jsonpath='{.spec.clusterNetwork}'`), porque
  el nginx de `mto-frontend` (que deja pasar el `X-Forwarded-For` del router) y `mto-backoffice` llaman por
  el Service.
- Solo rangos de proxies. Quien esta en uno escribe la IP que se apunta, y con la red de pods entera eso es
  cualquier pod del cluster que alcance el Service del gateway: lo que la acota es una NetworkPolicy, que este
  directorio todavia no trae.
- Por eso el chart no obliga a ponerlo ni en produccion, al reves que con las etiquetas de las imagenes:
  vacio es el valor seguro (la IP apuntada nunca la elige el cliente), el correcto solo se sabe con el
  cluster delante, y un rango de mas es peor que ninguno. Un rango mal escrito impide arrancar al gateway.

## Promover a produccion

Staging sigue `latest`, la ultima imagen de `master` de cada servicio (`values/staging/common.yaml`).
**Produccion no**: con `global.environment: prod` el chart `mto-service` no renderiza una imagen sin etiqueta
o con `latest` (`mto-service.image`, en `_helpers.tpl`), y la Application de ese servicio queda sin
sincronizar, con el motivo, en vez de desplegar lo ultimo que se publico. Cada servicio lleva su etiqueta en
`values/prod/<servicio>.yaml` (`image.tag`), y **llegan vacias**: la primera promocion es rellenarlas.

- **Que etiqueta.** El CI de cada servicio (su job de imagen, en cada push a `master`) publica en
  `ghcr.io/alexwarrior1991/<servicio>` dos etiquetas: `latest` y `sha-<commit>`, el hash corto de ese commit
  de `master` (`sha-1a2b3c4`; `type=sha,format=short` de `docker/metadata-action`). La de produccion es la
  `sha-` de la imagen que staging tiene desplegada y probada:
  `oc -n mto-staging get deploy mto-<servicio> -o jsonpath='{.spec.template.spec.containers[0].image}'` da la
  imagen, y `oc -n mto-staging get pod -l app.kubernetes.io/name=mto-<servicio> -o jsonpath='{.items[0].status.containerStatuses[0].imageID}'`
  su digest, que es el de una de las `sha-` del paquete en GHCR.
- **Donde.** En `values/prod/<servicio>.yaml`, `image.tag: sha-<commit>`, todos: `notification`,
  `configuration`, `stock`, `users`, `maintenance`, `files`, `resources`, `field`, `production`, `gateway`,
  `backoffice` y `frontend`. Cada servicio la suya: no comparten commit.
- **El realm.** Tampoco sigue `master`: `git.revision` de `values/prod/realm.yaml` es una etiqueta puesta en
  `mto-platform` y en los demas repositorios que clona el Job (`git.repositories` del chart `mto-realm`), la
  misma en todos, sobre los commits que staging tiene aplicados. Tiene que ser una etiqueta: el Job clona con
  `git clone --branch`, que no acepta un commit. **Llega vacia**; vacia, o con `master`, `main` o `HEAD`, el
  chart no renderiza y la Application `realm` queda sin sincronizar, con el motivo.
- **Las imagenes de la infraestructura.** Las que eligen los charts llevan version: PostgreSQL
  (`postgres.imageName`, la menor y su digest) y keycloak-config-cli (su version y su digest), iguales en los
  dos entornos. Las dos de Red Hat siguen `latest` en staging, y en produccion el chart las rechaza asi:
  `redis.image` (`values/prod/infra.yaml`) e `images.python` (`values/prod/realm.yaml`) **llegan vacias** y se
  rellenan con el digest de la que staging tiene desplegada (el `imageID` del pod, como arriba, o
  `skopeo inspect --format '{{.Digest}}' docker://registry.redhat.io/rhel9/redis-7:latest`):
  `registry.redhat.io/rhel9/redis-7@sha256:...`. Las de RabbitMQ y Keycloak las elige cada operador, con su
  version.
- **Como llega.** Un commit en este repositorio con esas etiquetas y esa revision, y la revision que sigue
  produccion (`argocd_target_revision` de `inventories/prod`), que es la de la raiz y la de sus hijas: una
  etiqueta o un commit de este repositorio que contenga ese commit. **Llega vacia**, y el role `argocd` se
  niega a crear la Application raiz de produccion sin ella o con una rama (`master`, `main`, `HEAD`): con
  una rama, cada push llegaria a produccion sin que nadie lo promoviera.
- **Comprobarlo.** `deploy/gitops/scripts/render.sh prod /tmp/render/prod` renderiza como Argo CD: falla,
  diciendo que servicio (o el realm, o la infraestructura), mientras falte una. El CI renderiza produccion con
  una etiqueta, una revision y unas imagenes de ejemplo (`RENDER_IMAGE_TAG=sha-0000000`) para comprobar los charts y el resto de los values,
  asi que **no** avisa de una sin poner: eso lo dice el render sin la variable, y Argo CD.

## Metricas

Cada servicio Spring lleva un ServiceMonitor que pide un token a Keycloak con `mto-metrics-svc` (OAuth2
`client_credentials`, su secreto en `mto-keycloak-client-secrets`) y raspa `/actuator/prometheus` con el;
`mto-files`, que es Quarkus, lleva el mismo sobre `/q/metrics` (`serviceMonitor.path`). Lo
lee la monitorizacion de proyectos de usuario de OpenShift, que el role `projects` activa. El backoffice y el
frontal no exponen Prometheus.

## Fuera de OpenShift

Los charts renderizan por defecto lo de OpenShift, y lo que solo existe alli se apaga con un value, que es lo
que hace el entorno `local` (`values/local/`, `local/README.md`); staging y prod no los tocan:

| value | por defecto | fuera de OpenShift |
|---|---|---|
| `route.enabled` (`mto-service`), `keycloak.route.enabled` (`mto-infra`) | la Route | `false`, y `service.type: NodePort` con `service.nodePort` (o `extraPorts[].nodePort`), y `keycloak.nodePort` |
| `serviceMonitor.enabled`, `hpa.enabled`, `pdb.enabled` | lo que diga `values/base` | `false` donde no hay Prometheus Operator ni metrics-server |
| `rabbitmq.openshiftSecurityContext` | `true`: sin el UID fijo del operador, que la SCC no admite | `false`: sin SCC, el pod necesita ese UID |
| `redis.runAsUser` | vacio: el UID lo pone la SCC | el de la imagen, si arranca como root |
| una anotacion del Service a `null` (el serving cert de `mto-field`) | | se quita |

## Lo que no hace

- Copias de PostgreSQL: el `Cluster` de CloudNativePG no lleva `backup` (un `barmanObjectStore` hacia un
  almacen de objetos es lo siguiente).
- Trazas: sin colector, `global.tracing.enabled: false`; con uno (Red Hat build of OpenTelemetry), su URL en
  `global.tracing.endpoint`.
- El `StorageCluster` de ODF, el DNS y los certificados propios de las Routes: son del cluster. Cada host es
  un nivel bajo el dominio de aplicaciones (`mto-auth.<dominio>`), que cubre el comodin del router.

## Comprobar sin cluster

```bash
deploy/gitops/scripts/render.sh staging /tmp/render/staging
kubeconform -strict -summary \
  -schema-location default \
  -schema-location 'deploy/gitops/schemas/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
  /tmp/render/staging/*.yaml
(cd deploy/ansible && ansible-playbook -i inventories/staging site.yml --syntax-check && ansible-lint --offline site.yml roles)
```

Es lo que hace el job `deploy` del CI, con los cuatro entornos (el local y crc, con sus dos tamanos, para que
no se pudran; produccion, con `RENDER_IMAGE_TAG`: sin las
etiquetas de sus imagenes, la revision de su realm y la version de Redis y de Python no renderiza, *Promover a
produccion*). El job `realm` prueba el camino del realm contra
un Keycloak limpio: `build_realm_import.py`, keycloak-config-cli dos veces y `check_applied_realm.py
--no-dev-users --overrides`. Y `scripts/check_login_theme.py --rendered` mira en el `mto-infra.yaml` de cada
entorno que el ConfigMap trae el tema de login entero, byte a byte, y que el recurso `Keycloak` monta cada
fichero en su ruta.
