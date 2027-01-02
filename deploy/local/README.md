# El entorno local sobre kind

Un tercer entorno, `local`, al lado de `staging` y `prod`: la plataforma entera en un cluster de
[kind](https://kind.sigs.k8s.io) en tu maquina, de usar y tirar. Sirve para probar **antes de tener un
cluster** lo que el entorno de compose (`README.md` de la raiz) no prueba: los charts de `deploy/gitops`, sus
values, el orden de arranque por ondas, los operadores (CloudNativePG con una base y un rol por servicio,
RabbitMQ con colas quorum, Keycloak), los Secret con los nombres y las claves que crea Ansible, el realm
aplicado por su Job y cada servicio con sus sondas.

No sustituye a compose para el dia a dia (tarda mas en arrancar y no trae usuarios de desarrollo, ni Mailpit,
ni trazas), ni a un cluster de OpenShift (*Lo que no prueba*).

```
deploy/local/
├── up.sh          todo: cluster.sh, operators.sh, secrets.sh y deploy.sh
├── cluster.sh     el cluster de kind (kind.yaml) y el DNS que lleva auth.mto.local a Keycloak
├── operators.sh   CloudNativePG, RabbitMQ Cluster Operator y Keycloak, de upstream y con version fijada
├── secrets.sh     los Secret que en OpenShift crea el role secrets, con valores generados
├── deploy.sh      renderiza values/local como Argo CD y lo aplica por ondas, esperando entre ellas
├── user.sh        un usuario del realm con todos los perfiles
├── down.sh        borra el cluster
├── common.sh      nombres y versiones (lo cargan los demas)
└── kind.yaml      un nodo y los puertos de localhost
```

Los values del entorno estan con los demas: `deploy/gitops/values/local/` y `deploy/gitops/apps/values-local.yaml`.

## Requisitos

- Docker (Docker Desktop, o Docker Engine en Linux), [kind](https://kind.sigs.k8s.io/docs/user/quick-start/)
  0.30 o posterior, `kubectl` y `helm` 3. Nada mas: ni Ansible, ni `oc`, ni OLM.
- **Memoria y CPU.** Medido en una maquina de 4 CPU, con la infraestructura (PostgreSQL, RabbitMQ, Redis,
  Keycloak y los tres operadores) y nueve de las diez aplicaciones arriba (todas menos `mto-backoffice`): el
  nodo de kind ocupa **entre 6 y 6,5 GiB**. Con el backoffice, que es otra JVM, cuenta con unos 7 GiB: dale
  **8 GB y 4 CPU a Docker** (en Docker Desktop, Settings > Resources). Con menos CPU arranca igual, mas
  despacio: cada servicio tiene hasta 5 minutos para pasar su sonda de arranque.
- **Tiempo.** Con las imagenes ya en el nodo, `deploy.sh` tarda unos 6 minutos: unos 3 la infraestructura
  (lo que mas, PostgreSQL y Keycloak), medio el realm y 2 y medio las aplicaciones, onda a onda. La primera
  vez hay que sumar la descarga de las imagenes, que depende de tu linea.
- **Disco**: unos 8 GB para las imagenes (el nodo de kind, las de los operadores y las diez de los
  servicios). Es una estimacion: donde se probo, con nueve aplicaciones, el cluster ocupaba unos 6 GB.
- Los puertos **4200, 8082, 8085, 8090 y 9094** de `localhost` libres. Son los del entorno de compose, a
  proposito (las mismas URLs y el mismo `/etc/hosts`), asi que **no pueden estar arriba los dos a la vez**:
  antes, `docker compose --profile all down`.
- La entrada de siempre en el fichero de hosts (`/etc/hosts`; en Windows,
  `C:\Windows\System32\drivers\etc\hosts`):

  ```
  127.0.0.1  auth.mto.local
  ```

- Salida a `ghcr.io` (los servicios, CloudNativePG y PostgreSQL), `docker.io` (RabbitMQ y su operador, Redis,
  keycloak-config-cli), `quay.io` (Keycloak y su operador), `registry.access.redhat.com` (Python del Job del
  realm), `registry.k8s.io` y `github.com` (los manifiestos de los operadores, y el Job del realm clona de ahi
  los diez repositorios).

## Arriba y abajo

```bash
deploy/local/up.sh       # de cero, o sobre lo que ya haya
deploy/local/user.sh     # un usuario para entrar: dice su contrasena
deploy/local/down.sh     # lo borra todo
```

`up.sh` se puede repetir: no vuelve a crear el cluster ni cambia los secretos, y vuelve a aplicar los charts
(lo que hayas cambiado en `deploy/gitops`). Cuando termina:

| | |
|---|---|
| SPA (`mto-frontend`) | http://localhost:4200 |
| Backoffice | http://localhost:8085 |
| API (`mto-gateway`) | http://localhost:8090 |
| Keycloak | http://auth.mto.local:8082 (la consola: usuario `admin`, y su contrasena, `kubectl --context kind-mto -n mto-local get secret mto-keycloak-admin -o jsonpath='{.data.password}' \| base64 -d`) |
| gRPC de `mto-field` | `localhost:9094`, en claro (`grpcurl -plaintext localhost:9094 list`) |

**El realm no trae usuarios.** Se monta como en OpenShift, sin los ficheros `-dev.json`: aqui no existen
`config.responsable` ni los demas de compose, ni la contrasena `local`. `user.sh` crea uno (`local.admin`, o
el que le digas) con todos los perfiles `mto-*` y una contrasena que genera y dice al terminar. Tampoco hay
*password grant*: para un token a mano, entra en la SPA y copialo de la peticion, o pidelo con una cuenta
de servicio (su secreto, en el Secret `mto-keycloak-client-secrets`).

Todo esta en el namespace `mto-local` del contexto `kind-mto`:

```bash
kubectl --context kind-mto -n mto-local get pods
kubectl --context kind-mto -n mto-local logs deploy/mto-stock -f
```

## Por pasos

Cada script hace una cosa y se puede repetir solo:

```bash
deploy/local/cluster.sh               # el cluster
deploy/local/operators.sh             # los operadores
deploy/local/secrets.sh               # los secretos
deploy/local/deploy.sh                # todas las Applications, por ondas
deploy/local/deploy.sh infra realm    # solo esas (en su orden)
deploy/local/deploy.sh users          # tras cambiar un chart o un value: vuelve a aplicar ese servicio
```

`up.sh infra realm users gateway` levanta solo eso: sirve para una maquina con poca memoria, o para probar
un cambio sin esperar a los diez. Un servicio sin los que necesita arranca igual (ninguno espera a otro
para estar sano), pero sus llamadas fallan.

Variables de entorno: `MTO_CLUSTER` (el nombre del cluster, `mto`), `MTO_TIMEOUT` (lo que se espera a cada
recurso, `900s`), `MTO_KIND_CONFIG` (otro `kind.yaml`) y `MTO_LOCAL_OVERRIDES` (abajo).

## Las imagenes

- Los servicios usan `latest`, la ultima imagen de `master` de cada uno en `ghcr.io/alexwarrior1991`, como
  staging. Con `pullPolicy: IfNotPresent`: la que ya esta en el nodo no se vuelve a pedir, asi que un cluster
  que lleva dias arriba no se entera de una `latest` nueva: para traerla, `down.sh` y `up.sh`.
- **Si los paquetes de GHCR son privados**, los pods se quedan en `ImagePullBackOff` con un 401 o un
  `denied`. Entonces, antes de `up.sh` (o de `secrets.sh`), un token de GitHub con `read:packages` en el
  entorno, nunca en un fichero:

  ```bash
  export GHCR_USERNAME=<tu usuario de GitHub> GHCR_TOKEN=<el token>
  deploy/local/secrets.sh
  ```

  Crea el pull secret `ghcr-pull` y lo enlaza a la cuenta `default`, como el role `projects` de Ansible. Lo
  mismo con los repositorios: si son privados, `MTO_GIT_TOKEN` crea el Secret `mto-git`, con el que clona el
  Job del realm.
- **Una imagen tuya.** Construyela con el nombre que espera el chart y cargala en el nodo; como no se vuelve
  a pedir, es la que corre:

  ```bash
  docker build -t ghcr.io/alexwarrior1991/mto-users:latest ../mto-users
  kind load docker-image --name mto ghcr.io/alexwarrior1991/mto-users:latest
  kubectl --context kind-mto -n mto-local rollout restart deploy/mto-users
  ```

- **Otros values, sin tocar Git.** `deploy.sh` anade al final de los values de cada Application el fichero
  `deploy/local/overrides/<release>.yaml`, si existe (el directorio esta en `.gitignore`):
  `overrides/mto-users.yaml` con `image: {tag: sha-1a2b3c4}`, u `overrides/mto-realm.yaml` con
  `git: {revision: mi-rama}` para probar las parciales de una rama que este en todos los repositorios.
- **Las fotos de `mto-files`.** En el cluster no hay S3: `mto-files` arranca y contesta (su sonda no lo mira),
  pero subir o ver una foto falla. Para guardarlas de verdad, un bucket de pruebas de Cloudflare R2
  (`mto-files/docs/cloudflare-r2.md`): su token en `MTO_FILES_S3_ACCESS_KEY_ID` y
  `MTO_FILES_S3_SECRET_ACCESS_KEY` antes de `secrets.sh` (si el Secret `mto-files-s3` ya existe, borralo antes),
  y su endpoint y su nombre en `overrides/mto-files.yaml`:
  `env: {S3_ENDPOINT: "https://<cuenta>.r2.cloudflarestorage.com", MTO_FILES_BUCKET: mto-files-dev}`. El
  entorno de compose si trae su S3 (SeaweedFS): para probar las fotos sin R2, ese.

## Como despliega: por ondas, sin Argo CD

`deploy.sh` no instala Argo CD. Renderiza cada Application de `deploy/gitops/apps` con sus values de `local`
usando `deploy/gitops/scripts/render.sh`, que hace lo mismo que Argo CD y es el render que valida el CI, y
aplica el resultado **en el orden de las ondas**, leyendo las mismas anotaciones:

- No empieza una onda hasta que todo lo de la anterior esta sano: `infra`, `realm`, los cuatro servicios
  que no dependen de otro, `maintenance`, `resources`, `field`, `gateway` y los dos frontales.
- Dentro de una Application respeta la onda de cada recurso (el cluster de PostgreSQL, sus bases, Keycloak)
  y los hooks del realm: el Job que aplica se borra y se vuelve a crear en cada pasada, y el que comprueba va
  al final. Si el realm aplicado no es el declarado, `deploy.sh` falla ahi y no sigue.
- «Sano» es lo que miraria Argo CD: un Deployment desplegado, un Job terminado, y los recursos de los
  operadores en su condicion de listo.

Por que asi y no con Argo CD, que es lo que hay en OpenShift:

- **Despliega lo que tienes en el disco.** Argo CD lee de Git: para probar un cambio en un chart habria que
  subirlo a una rama antes de saber si funciona. Esto es justo lo contrario de para que sirve este entorno.
- Es mas ligero (Argo CD son varios pods mas, con su Redis y su servidor de repositorios) y falla en la terminal, con el recurso que no
  quedo sano, sus pods y sus eventos.

Lo que se pierde es probar Argo CD mismo: que la comprobacion de salud de `Application` hace esperar a las
ondas, el `prune`, el `selfHeal` y los reintentos. `deploy.sh` no borra lo que se quita de un chart.

Con Argo CD, si hace falta (**no esta probado**: aqui queda solo como camino). `apps/values-local.yaml` ya
pone su namespace (`argocd`). Con este repositorio subido a una rama que tenga `values/local`:

```bash
deploy/local/cluster.sh && deploy/local/operators.sh && deploy/local/secrets.sh
kubectl --context kind-mto create namespace argocd
kubectl --context kind-mto -n argocd apply --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/<version>/manifests/install.yaml
# la comprobacion de salud de Application (la del role argocd de deploy/ansible), en el ConfigMap argocd-cm,
# clave resource.customizations.health.argoproj.io_Application; y una Application raiz como la de ese role, con
# path deploy/gitops/apps, valueFiles [values-local.yaml] y los parametros repoURL y targetRevision de tu rama
```

## Lo que prueba

- Que los tres charts renderizan y **se aplican** en un Kubernetes de verdad con los values de un entorno, y
  que cada pieza queda sana en el orden de las ondas.
- CloudNativePG: el `Cluster`, un rol por servicio con la contrasena de su Secret y una `Database` por
  servicio; que cada servicio entra en la suya y Flyway la migra.
- RabbitMQ por su operador, con el usuario que genera (`mto-rabbitmq-default-user`) y las colas de los
  consumidores declaradas `quorum` con su `x-delivery-limit` (con un solo nodo).
- Redis con su contrasena; Keycloak por el mismo recurso `Keycloak` que en OpenShift, sobre su base de
  CloudNativePG.
- El realm de un entorno desplegado: los Jobs del chart `mto-realm` (clonar, montar, keycloak-config-cli y
  `check_applied_realm.py`), los secretos de los clientes y las URLs del entorno.
- Los Secret: nombres y claves son los del role `secrets` de Ansible, asi que un servicio que arranca aqui
  encuentra las suyas.
- Las variables de cada servicio (`values/base`), sus sondas, el `iss` de los tokens igual dentro y fuera del
  cluster, el gateway hacia cada servicio por su Service, el frontal hacia el gateway y el login de los dos
  frontales contra Keycloak.

## Lo que no prueba

Nada de lo que solo existe en OpenShift, ni lo que depende de tener varios nodos o varias replicas:

| En OpenShift | Aqui | Queda sin probar |
|---|---|---|
| Routes (edge; `passthrough` en `mto-field`) | un `NodePort` por lo que se abre desde fuera, en http | las Routes, su TLS, la cookie de afinidad del backoffice, los timeouts de HAProxy y el gRPC por `passthrough` |
| SCC `restricted-v2`: UID aleatorio y grupo 0 | cada imagen con su propio UID; Redis y RabbitMQ con uno fijo | que todas las imagenes arrancan con un UID cualquiera |
| OLM y los operadores de los catalogos (RHBK, los certificados de Red Hat) | los operadores de upstream por manifiestos | las suscripciones, los canales y las versiones que da OLM; RHBK frente a Keycloak de upstream |
| El serving cert de `mto-field` (`grpc-tls`) y cert-manager | gRPC en claro | el perfil `grpc-tls` y sus certificados |
| ODF: el PVC `ReadWriteMany` de `mto-configuration` | `ReadWriteOnce` (local-path) | que varias replicas compartan `/data` |
| Varias replicas, HPA y PDB, tres nodos de RabbitMQ, dos o tres instancias de PostgreSQL | una de cada, sin HPA ni PDB | el reparto entre nodos, la caida de un nodo, las colas quorum con varios miembros, el bus de replicas de `mto-field` entre pods, las sesiones del backoffice entre replicas, el failover de PostgreSQL |
| ServiceMonitor y la monitorizacion de usuario | nada | que Prometheus raspa con el token de `mto-metrics-svc` |
| Argo CD (ondas, salud, prune, selfHeal) | `deploy.sh` | Argo CD mismo |
| Ansible (`deploy/ansible`) | los scripts de este directorio | el playbook: no se ejecuta aqui |
| El router delante del gateway | nadie | `global.gatewayTrustedProxies` y las cabeceras `X-Forwarded-*` |
| `registry.redhat.io/rhel9/redis-7` | `docker.io/library/redis:7.4-alpine` | la imagen de Redis de Red Hat (pide credenciales que kind no tiene) |
| La cuota y el `LimitRange` del proyecto | sin cuota | que todo cabe en la cuota del inventario |

Tampoco hay correo (un envio de `mto-notification` falla y se reintenta; Keycloak no puede mandar el suyo)
ni trazas.

## Si algo falla

- `deploy.sh` se para en el recurso que no quedo sano y ensena los pods y los ultimos eventos del namespace.
  Arreglado, se vuelve a lanzar: retoma desde el principio, y lo que ya estaba queda como estaba.
- **`ImagePullBackOff` en los servicios**: las imagenes de GHCR son privadas (*Las imagenes*), o es el limite
  de descargas anonimas de Docker Hub (`429 Too Many Requests`): esperar, o `docker login` y cargar la imagen
  con `kind load docker-image`.
- **El Job `mto-realm-import` falla al clonar**: los repositorios son privados (`MTO_GIT_TOKEN`) o el cluster
  no tiene salida a `github.com`.
- **Los pods no arrancan y kubelet dice `failed to update /proc/self/oom_score_adj`**: Docker corre sin
  `CAP_SYS_RESOURCE` (un contenedor dentro de otro, o un entorno de CI muy restringido). Con una copia de
  `kind.yaml` que anada esto, y `MTO_KIND_CONFIG` apuntando a ella:

  ```yaml
  containerdConfigPatches:
    - |-
      [plugins."io.containerd.grpc.v1.cri"]
        restrict_oom_score_adj = true
  ```

- **Un puerto ocupado** al crear el cluster: compose sigue arriba, o `npm run dev` en el 4200.
- **`operators.sh` o el Job del realm no bajan nada**: los manifiestos de los operadores salen de
  `raw.githubusercontent.com` y de `github.com`, y sus imagenes, de `ghcr.io`, `docker.io` y `quay.io`. Detras
  de un proxy que no deje pasar alguno, no hay forma: el nodo de kind descarga por su cuenta.
