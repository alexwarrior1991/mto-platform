# mto-platform

Entorno de **desarrollo local** del dominio MTO: una sola infraestructura compartida por
`mto-configuration`, `mto-stock`, `mto-maintenance`, `mto-users`, `mto-notification`, `mto-field`,
`mto-resources`, `mto-production`, `mto-files`, `mto-gateway`, `mto-backoffice` y `mto-frontend`, y el realm de
Keycloak que los doce usan.

Los entornos desplegados no salen de aqui sino de `deploy/`: OpenShift con varias replicas, preparado con
Ansible y desplegado con Argo CD a partir de los mismos ficheros del realm (abajo, «Desplegar en
OpenShift», y `deploy/README.md`).

## Por que existe

Cada repositorio traia su propio stack completo, y eso provocaba tres problemas que no daban error:

- **El realm no tenia dueño.** Estaba repartido en cinco ficheros de tres repositorios, y los dos
  `mto-realm-local.json` habian divergido hasta ser realms distintos con el mismo nombre. Cada uno
  se montaba con `--import-realm` en el Keycloak de su propio stack, asi que ganaba el que
  arrancases primero y el otro servicio se quedaba sin su cliente. `mto-gateway-api` no estaba en
  ninguno de los dos.
- **Cada repositorio levantaba su propio RabbitMQ.** `mto-configuration` publicaba los eventos de
  datos maestros en un broker y `mto-stock` escuchaba en otro. Los mensajes no llegaban y **nada
  fallaba**: ni un error, ni un aviso.
- **Los stacks chocaban de puertos** en 5432, 5672, 15672, 8082, 9000, 16686 y 4318.

Aqui hay un solo Postgres con las ocho bases (las de `mto-configuration`, `mto-stock`,
`mto-maintenance`, `mto-notification`, `mto-field`, `mto-resources`, `mto-production` y `mto-files`), un solo Redis, **un solo broker**, un solo Keycloak,
un solo colector de trazas y un solo buzon de correo (Mailpit) al que va todo lo que se manda en
local.

## Requisitos

Docker y Docker Compose. Y una entrada en el fichero de hosts de tu maquina, porque el `iss` de los
tokens es esa URL y tiene que resolverse igual desde dentro de compose y desde el IDE:

```
127.0.0.1  auth.mto.local  otel.mto.local
```

Los doce repositorios tienen que estar como hermanos en el mismo directorio: el script de
ensamblado del realm lee la importacion parcial de cada servicio desde su propio repositorio, y
compose construye desde el checkout hermano las imagenes que aun no estan en GHCR.

```
mto/
├── mto-platform/
├── mto-configuration/
├── mto-stock/
├── mto-maintenance/
├── mto-users/
├── mto-notification/
├── mto-field/
├── mto-resources/
├── mto-production/
├── mto-files/
├── mto-gateway/
├── mto-backoffice/
└── mto-frontend/
```

## Arrancar

```bash
cp .env.example .env    # editese si hace falta
docker compose --profile all up -d
./keycloak/apply-partials.sh
```

La infraestructura no tiene perfil, asi que arranca siempre. Cada aplicacion lleva el suyo:

```bash
docker compose --profile all up -d                              # todo
docker compose up -d                                            # solo infraestructura
docker compose --profile stock up -d                            # infraestructura + mto-stock
docker compose --profile stock --profile maintenance up -d      # mto-maintenance y el stock al que llama
docker compose --profile configuration --profile gateway up -d  # dos de las doce aplicaciones
docker compose --profile users --profile gateway up -d          # administracion de usuarios detras del gateway
docker compose --profile backoffice --profile gateway up -d     # el backoffice y el gateway al que llama
docker compose --profile frontend --profile gateway up -d       # la SPA y el gateway al que llama
docker compose --profile notification up -d                     # el registro de actividad y las notificaciones
docker compose --profile maintenance --profile field up -d     # la consola en directo del bloqueo de via (gRPC) y el mantenimiento al que llama
docker compose --profile maintenance --profile field --profile field-cluster up -d   # lo mismo con dos replicas de mto-field
docker compose --profile resources --profile maintenance up -d # personal, organizacion y flota, y el mantenimiento que los usa
```

`mto-users` no tiene base de datos ni broker: administra usuarios, roles y perfiles del realm por
la Admin API de Keycloak con su cuenta de servicio `mto-users-svc`, cuyos roles de
`realm-management` concede `apply-partials.sh` (paso 8).

El dominio tiene **dos aplicaciones web que se usan indistintamente**, `mto-backoffice` (Vaadin)
y `mto-frontend` (React): las mismas pantallas, las mismas rutas y las mismas reglas, cada una con
su cliente de login en el realm. Las dos entran en `all`, cada una en su puerto, y en la barra de
cada una 'Abrir en ...' lleva a la misma pantalla en la otra (`MTO_BACKOFFICE_PUBLIC_URL` y
`MTO_FRONTEND_PUBLIC_URL` en `.env`). Los enlaces de los correos de `mto-notification` van al
backoffice (`APP_NOTIFICATION_LINK_BASE_URL`); como las rutas son las mismas, valdrian igual hacia la
SPA.

Las dos tienen un mapa cartografico de la catenaria (Infraestructura > Mapa). Su fondo son teselas
que pide el navegador de cada persona a `MTO_MAP_TILES_URL` (en `.env`; por defecto, OpenStreetMap,
que vale con uso moderado), con la atribucion de `MTO_MAP_TILES_ATTRIBUTION`. Con la URL vacia el
mapa se dibuja sin fondo. La SPA solo admite ese host en la CSP de sus imagenes.

### El servidor de teselas propio

Los servidores publicos de OpenStreetMap valen para probar: su politica no admite un uso intenso y
bloquean sin avisar. Para no depender de ellos ni de un proveedor de pago, el compose trae un servidor
de teselas propio, el servicio `tiles` (perfil `map`): [tileserver-gl](https://github.com/maptiler/tileserver-gl),
que sirve como imagenes un mapa guardado en un fichero local, `tiles/data/mto.mbtiles`. Sin clave, sin
tope de uso y sin Internet una vez generado.

El fichero no viene en el repositorio: se genera una vez (y cuando se quiera el mapa al dia) con los datos
de OpenStreetMap de las zonas de la obra, que baja de [Geofabrik](https://download.geofabrik.de/):

```bash
scripts/map-tiles.sh europe/portugal asia/israel-and-palestine
docker compose --profile map up -d tiles
```

y en `.env`:

```bash
MTO_MAP_TILES_URL=http://localhost:8092/styles/basic-preview/{z}/{x}/{y}.png
MTO_MAP_TILES_ATTRIBUTION="© OpenMapTiles © OpenStreetMap contributors"
```

Despues, `docker compose --profile all up -d` para que las dos aplicaciones lean la URL nueva. El mapa
se ve tambien solo en `http://localhost:8092`.

- Cada zona es la ruta de su extracto en Geofabrik, sin `-latest.osm.pbf`. Con varias, el script las
  funde en un solo fichero (el servidor sirve un mapa) y limita el mapa al recuadro que las contiene.
- Lo genera [planetiler](https://github.com/onthegomap/planetiler) dentro de Docker: no hace falta Java.
  La primera vez baja ademas las costas y los datos de poco zoom (cerca de 1 GB), que se quedan en
  `tiles/data/sources`. Portugal e Israel juntos son minutos y unos GB de disco; `tiles/data` esta fuera
  de git.
- `--refresh` vuelve a bajar los extractos. El servidor lee el fichero al arrancar: tras regenerarlo,
  `docker compose --profile map restart tiles`.
- La atribucion es obligatoria: los datos son de OpenStreetMap (ODbL) y el esquema, de OpenMapTiles.
- El puerto es `MTO_TILES_PORT` (8092). La URL es la que ve el navegador, no la de la red de compose.

El job `tiles` del CI lo prueba de punta a punta con dos zonas pequenas (genera el mapa, levanta el
servicio y pide una tesela de cada una), cuando cambia algo de esto y en la pasada semanal. En OpenShift
todavia no esta: `global.mapTiles.url` sigue apuntando a donde se le diga.

`mto-backoffice` tiene el perfil `backoffice` y necesita el gateway
(`--profile backoffice --profile gateway`, o `all`). Su servicio lleva `build` ademas de `image`:
hasta que la imagen exista en GHCR —la publica su CI al fusionar en `master`— compose la
construye desde el checkout hermano `../mto-backoffice`, asi que `--profile all` funciona igual;
cuando exista, `docker compose pull backoffice` la trae. En desarrollo lo habitual sigue siendo
arrancarlo desde su repositorio (`./mvnw spring-boot:run`, puerto 8085) contra esta
infraestructura. Entra por `http://localhost:8085` con `config.responsable` / `local`.

`mto-frontend` tiene el perfil `frontend` y necesita el gateway (`--profile frontend --profile
gateway`, o `all`). Como el backoffice, lleva `build` ademas de `image`. El 4200 es el redirect URI
de su cliente en el realm, y lo usan tanto el contenedor como `npm run dev`: para desarrollar la SPA
desde su repositorio con todo levantado, parese antes el contenedor (`docker compose stop
frontend`). Su nginx reenvia `/api` al gateway por
el mismo origen y sin `Origin`, asi que la SPA no usa los origenes CORS del gateway (los servicios
no tienen CORS propio). Entra por `http://localhost:4200` con cualquier usuario de desarrollo; su
README cuenta como probarla desde WebStorm y que comprueba `npm run doctor`.

`mto-maintenance` llama a `mto-stock` para reservar y consumir material: sin el, arranca igual,
pero cada reserva queda en `FAILED` hasta reintentarla. Sus activos (perfiles, seccionadores,
aisladores de seccion) llegan por los eventos de `mto-configuration`, asi que para verlos hace
falta que ese servicio haya publicado algo.

`mto-notification` (el registro de actividad y las notificaciones del dominio) tiene el perfil
`notification` y su propia base en el mismo Postgres. Lo alimentan los eventos de los demas
servicios por el broker (desde su fase 5, tambien lo que `mto-field` cuenta de una posesion de via)
y los eventos del propio realm, que lee por la Admin API de Keycloak con su
cuenta de servicio `mto-notification-svc` (`view-events`, paso 8); el correo urgente lo manda a
Mailpit (abajo). Su imagen lleva `build` ademas de `image`, como el backoffice: hasta que su CI la
publique en GHCR, compose la construye desde `../mto-notification`. Que fuentes escucha y que
avisos manda en cada fase lo dice su propio README; `scripts/smoke_notification.sh` comprueba de
punta a punta lo que ya esta en el stack.

`mto-field` (la consola en directo del bloqueo de via) tiene el perfil `field` y su propia base en el
mismo Postgres. Es un servidor **gRPC**: los dispositivos de los equipos y el responsable llegan
directamente a su puerto (9094 en el host), porque el gateway es HTTP y no hace de proxy gRPC;
Actuator sigue por HTTP (8087). Llama a `mto-maintenance` para leer los turnos de una posesion y
contarle el inicio y el fin de cada tarea con su cuenta de servicio `mto-field-svc`
(`maintenance-read` y `maintenance-write`, paso 8), asi que se levanta junto con el perfil
`maintenance`. Con `MTO_FIELD_MAINTENANCE_ENABLED=false` el cliente va apagado: cualquier id de
turno abre una posesion, el servicio inventa el equipo y las tareas quedan pendientes, que es como
se prueba el canal sin mantenimiento. Su imagen lleva `build` ademas de `image`, como el backoffice, hasta
que su CI la publique en GHCR. La reflexion gRPC (`grpcurl -plaintext localhost:9094 list`) se deja
encendida en local. Un tecnico solo se une a un turno de su equipo: su parcial declara los grupos
`A` y `B` (un grupo se llama como el `code` del equipo en `mto-maintenance`), `campo.tecnico1` y
`campo.tecnico2` estan en uno cada uno, y el mapper `grupos` de `mto-frontend`
los pone en el access token; `campo.responsable` (`field-supervise`) actua por cualquier equipo.
Desde la fase 4 de `mto-resources`, un turno con la dotacion de `mto-resources` liga por la persona
(su usuario tiene que estar en la dotacion; un suplente entra sin tocar el realm) y el grupo solo
decide en uno sin dotacion. El dispositivo dice en el `Join` el vehiculo del turno en el que va, y el
kp de sus latidos llega a `mto-resources` como su posicion por `mto.field.telemetry.exchange`, cuya cola
(`mto.resources.field.queue`) declara `mto-resources`; `MTO_FIELD_POSITIONS_ENABLED=false` lo apaga.
Desde su fase 4 puede correr en varias replicas: `--profile field-cluster` levanta una segunda
(`mto-field-2`, 8088 y gRPC 9095) sobre la misma base, y las dos se cuentan por el RabbitMQ de la
plataforma lo que no esta en la base (quien esta conectado a cual, los latidos, hasta donde se ha
escrito) en el exchange fanout `mto.field.replicas.exchange`, con una cola exclusiva por replica.
La base sigue siendo la verdad: con `MTO_FIELD_RABBITMQ_ENABLED=false` las replicas se enteran igual,
por su tic de puesta al dia. Desde su fase 5 publica ademas lo que pasa en una posesion (abierta y
cerrada, el desalojo con sus acuses, el equipo que no acusa a tiempo, la via libre) por
`mto.field.exchange` hacia `mto-notification`, firmado con el mismo `MESSAGING_SIGNATURE_SECRET`
que los demas productores (otro secreto seria una firma mala y la DLQ), asi que `campo.responsable`
tiene campana y registro en los dos frontales: su perfil lleva `notification-inbox` y
`notification-activity-read`. El simulador reparte los dispositivos entre las dos con
`--target localhost:9094,localhost:9095` y el tablero se mira desde cualquiera.

`mto-resources` (el personal, la organizacion y la flota: las personas y su jerarquia, los equipos
—un jefe y de 2 a 6 linemen en un vehiculo— y los vehiculos de via, biviales y de carretera con
donde esta cada uno) tiene el perfil `resources` y su propia base en el mismo Postgres; escucha en el
8089 y el gateway lo publica en `/api/resources`. No llama a nadie, asi que no tiene cuenta de
servicio ni nada en el paso 8: lo que necesita de `mto-maintenance` (donde se dejo cada vehiculo de
un turno) le llega por el broker, en su cola `mto.resources.maintenance.queue` atada a
`mto.maintenance.shift.*`, y lo que `mto-maintenance` necesita de el (equipos, dotaciones, vehiculos)
sale por `mto.resources.exchange` hacia la cola `mto.maintenance.resources.queue` de mantenimiento,
firmado con el mismo `MESSAGING_SIGNATURE_SECRET` que los demas productores. Por eso se levanta con
el perfil `maintenance`. Un consumidor nuevo (o mantenimiento, la primera vez que declara su cola) se
pone al dia con `POST /actuator/republish`, con `ops-write` de `mto-resources-api`, que lleva
`mto-ops`. Su imagen la publica su CI en GHCR al fusionar en `master` y `docker compose pull resources`
la trae; lleva `build` ademas de `image`, como el backoffice, para construirla desde el checkout
hermano cuando no existe (una rama de trabajo). Su parcial trae los perfiles `mto-resources-*`; los perfiles de puesto, que cruzan
servicios, viven aqui (abajo).

`mto-production` (el control de produccion de la obra: los partes diarios de los equipos de construccion
y el avance por actividad, via y paquete de ejecucion) tiene el perfil `production` y su propia base en
el mismo Postgres; escucha en el 8091 y el gateway lo publica en `/api/production`. Lo que hay que
construir le llega de `mto-configuration` (su cola `mto.production.master-data.queue`, atada a
`mto.master-data.#`) y quien lo construye, de `mto-resources` (`mto.production.resources.queue`, atada
a `mto.resources.team.*` y, para la flota de sus partes, a `mto.resources.vehicle.*`); lo suyo sale por `mto.production.exchange`. Por eso se levanta con los
perfiles `configuration` y `resources`. Lo que ya existia en ellos se trae republicandolo alli (los
perfiles, seccionadores y aisladores en Trabajos > Republicar; los equipos con
`POST /actuator/republish` de `mto-resources`). Su cuenta de servicio, `mto-production-svc`, recibe
`stock-read` y `stock-write` en el paso 8, para la salida del material de un parte. Lleva `build`
ademas de `image`, como `mto-resources`.

`mto-files` (los ficheros de los modulos; hoy, las fotos de los defectos de mantenimiento) tiene el perfil
`files` y su propia base en el mismo Postgres; escucha en el 8093 y el gateway lo publica en `/api/files`.
Es el unico servicio en **Quarkus**: no tiene Actuator (su salud es `http://localhost:8093/q/health/ready`
y sus metricas, `/q/metrics`, con `ops-metrics` de `mto-files-api`), ni RabbitMQ, ni cuenta de servicio, ni
perfiles propios: quien ve, anade o quita los ficheros de un elemento lo dicen los roles del modulo de ese
elemento (`maintenance-read`, `maintenance-write`, `maintenance-delete`), y que el elemento existe se lo
pregunta a `mto-maintenance` con el token de la persona, solo al subir. Por eso se levanta con el perfil
`maintenance`; sin el, lo subido se sigue viendo y subir dice que no puede.

Los bytes no van a la base sino a un almacenamiento S3. En lo desplegado es Cloudflare R2; aqui, un
**SeaweedFS** (Apache-2.0) del mismo perfil, `files-s3`, con su volumen (`files_s3_data`: lo subido
sobrevive a un reinicio) y sin puertos publicados: solo le habla `mto-files`, por la red de compose
(`http://files-s3:8333`). Sus credenciales son las de `.env` (`MTO_FILES_S3_ACCESS_KEY_ID` y
`MTO_FILES_S3_SECRET_ACCESS_KEY`), y un servicio de una sola vez, `files-s3-bucket`, crea el bucket
`mto-files` si no existe antes de que arranque `mto-files`. Si `mto-files` se arranca desde el IDE, su S3 es
el de su modo de desarrollo (su README): este no se publica en el host. `docker compose down -v` borra
tambien las fotos. Lleva `build` ademas de `image`, como `mto-production`. En un volumen de PostgreSQL que
ya existia, su base hay que crearla a mano (abajo, «Una base nueva en un stack ya levantado»).

### Trabajar sobre un servicio

Levanta todo, para el que vayas a tocar y arrancalo desde el IDE contra esta misma
infraestructura:

```bash
docker compose --profile all up -d
docker compose stop stock
```

Funciona porque Keycloak y el colector se alcanzan **por el host con un nombre estable**
(`auth.mto.local`, `otel.mto.local`) y no por el nombre del servicio de compose: la URL es la misma
dentro y fuera. Postgres, Redis y RabbitMQ estan publicados en el host, asi que desde el IDE se
llega a ellos por `localhost`.

Si ademas quieres que el gateway enrute al servicio que corre en tu IDE:

```bash
# en .env
MTO_STOCK_URL=http://host.docker.internal:8080
```

## Puertos

| | |
|---|---|
| `mto-frontend` | 4200 (el redirect URI de su cliente; o `npm run dev`, o el contenedor) |
| `mto-stock` | 8080 |
| `mto-configuration` | 8081 |
| `mto-maintenance` | 8083 |
| `mto-users` | 8084 |
| `mto-backoffice` | 8085 |
| `mto-notification` | 8086 |
| `mto-field` | 8087 (Actuator; gRPC en 9094, sin pasar por el gateway) |
| `mto-field` (segunda replica, perfil `field-cluster`) | 8088 (Actuator; gRPC en 9095) |
| `mto-resources` | 8089 |
| `mto-production` | 8091 |
| `mto-files` | 8093 (Quarkus: salud en `/q/health/ready`; su S3 local, SeaweedFS, no publica puerto) |
| `mto-gateway` | 8090 |
| Keycloak | 8082 (management 9000) |
| Jaeger | 16686 (OTLP HTTP 4318, gRPC 4317) |
| PostgreSQL | 5432 |
| Redis | 6379 |
| RabbitMQ | 5672 (consola 15672) |
| Mailpit | 1025 (SMTP), 8025 (buzon web) |

Todos son parametrizables desde `.env`.

El gateway enruta `/api/configuration/**` a `/api/v1/configuration/**`, `/api/stock/**` a
`/api/v1/inventory/**`, `/api/maintenance/**` a `/api/v1/maintenance/**`, `/api/users/**` a
`/api/v1/users/**`, `/api/notifications/**` a `/api/v1/notifications/**` y `/api/resources/**` a
`/api/v1/resources/**`. `mto-field` no esta detras del gateway: su API es gRPC y se llama
directamente al 9094.

## El correo

Nada sale del entorno local: `mailpit` recibe todo lo que se manda por SMTP y lo ensena en
`http://localhost:8025`. Lo usan dos cosas:

- **Keycloak**, cuyo `smtpServer` apunta a Mailpit **solo en `mto-realm-local.json`** (es un delta
  declarado en `check_realm_consistency.py`; en lo que se despliega el correo se configura en la
  consola, con sus credenciales). Con el, el correo de acciones de `mto-users` (contrasena temporal,
  verificar email) llega en vez de fallar con un 502 `KC-502`, que era lo que pasaba sin SMTP.
- **`mto-notification`**, que manda a Mailpit los avisos urgentes (`SPRING_MAIL_HOST=mailpit`).

Mailpit no tiene perfil: es infraestructura, como el broker, y entra en la lista `infra` del CI.

## Las imagenes

Se descargan de GHCR, publicadas por el CI de cada repositorio al entrar en `master`. Si el
paquete no es publico hace falta autenticarse una vez:

```bash
echo "$GITHUB_TOKEN" | docker login ghcr.io -u TU_USUARIO --password-stdin
```

Para probar un cambio sin publicar, construye la imagen en el repositorio del servicio y pon su
etiqueta en `MTO_<SERVICIO>_TAG`. Es lo que hace `scripts/e2e.sh` (abajo) con cada commit que no
tiene imagen publicada.

## El realm

Esta es la parte que antes no tenia dueño. Ahora se ensambla en un orden fijo:

| paso | fichero | repositorio | que aporta |
|---|---|---|---|
| 1 | `keycloak/mto-realm-local.json` | platform | crea el realm: ajustes, los eventos (abajo), `mto-frontend` (el cliente publico de la SPA: PKCE, con redirect, web origin y post-logout en `localhost:4200`, y el mapper `grupos`, que pone los grupos de la persona en el access token como `groups`, sin ruta: con el liga `mto-field` a cada tecnico con su equipo), `mto-mobile` (el cliente publico de la app Android: PKCE, redireccion por esquema propio, `com.alejandro.mtomobile:/oauth2redirect`, que no cambia con el entorno, los mismos mappers, y `offline_access` para trabajar sin cobertura) y el perfil de usuario |
| 1b | `mto-notification-partial-import.json` | notification | `mto-notification-api`, `mto-notification-svc`, sus permisos y los perfiles `mto-notification-*`. **La primera de las parciales**: los perfiles de los demas servicios nombraran `notification-inbox` (cada persona tiene su bandeja), y un compuesto solo puede nombrar roles de un cliente que ya exista |
| 2 | `mto-configuration-partial-import.json` | configuration | `mto-configuration-api`, `mto-configuration-svc`, sus permisos y sus perfiles |
| 3 | `mto-stock-partial-import.json` | stock | `mto-stock-api`, sus permisos y los perfiles `mto-warehouse-*` |
| 4 | `mto-gateway-partial-import.json` | gateway | `mto-gateway-api` y sus roles de operacion |
| 4b | `mto-resources-partial-import.json` | resources | `mto-resources-api`, sus permisos y los perfiles `mto-resources-*`, y dos cuentas de servicio: `mto-resources-svc` (lee de la Admin API quien tiene cada perfil de puesto, para su informe de discrepancias) y `mto-telematics-svc` (la pasarela de los GPS, con la audiencia `mto-resources-api`). Sus perfiles nombran `config-read` de `mto-configuration-api` y la bandeja de `mto-notification-api`, que ya existen. Va antes que mantenimiento porque los perfiles `mto-maintenance-*` nombran `resources-read` |
| 5 | `mto-maintenance-partial-import.json` | maintenance | `mto-maintenance-api`, `mto-maintenance-svc`, sus permisos y los perfiles `mto-maintenance-*` |
| 5b | `mto-users-partial-import.json` | users | `mto-users-api`, `mto-users-svc`, sus permisos y los perfiles `mto-users-*` |
| 5c | `mto-field-partial-import.json` | field | `mto-field-api`, `mto-field-svc`, sus permisos y los perfiles `mto-field-*`. Su cuenta de servicio nombra `mto-maintenance-api`, que ya existe, y el responsable `notification-inbox` y `notification-activity-read` de `mto-notification-api`, que va la primera |
| 5d | `mto-production-partial-import.json` | production | `mto-production-api`, sus permisos, los perfiles `mto-production-*` y la cuenta de servicio `mto-production-svc`. Detras de las de configuracion, almacen, recursos y notificaciones, cuyos roles nombran sus perfiles |
| 5e | `mto-files-partial-import.json` | files | `mto-files-api` y su unico rol, `ops-metrics`. Ni perfiles ni cuenta de servicio: los permisos sobre los ficheros de un modulo son los roles de ese modulo. No nombra nada de nadie |
| 5f | `mto-backoffice-partial-import.json` | backoffice | `mto-backoffice`, el cliente de login del backoffice web (confidencial, Authorization Code) con los audience mapper hacia todos los API; no declara roles |
| 6 | `keycloak/mto-ops-cross-service.json` | platform | `mto-ops`, que agrupa el Actuator de **todos** y las metricas de `mto-files` (y la bandeja, el registro y la administracion de `mto-notification`) |
| 6b | `keycloak/mto-positions-cross-service.json` | platform | los perfiles de puesto `mto-position-*` (abajo), que nombran roles de seis API: detras de todas las parciales y delante de los usuarios de desarrollo, que los llevan |
| 6c | `keycloak/mto-metrics-cross-service.json` | platform | `mto-metrics-svc`, la cuenta de servicio con la que Prometheus raspa `/actuator/prometheus` de cada API (`/q/metrics` en `mto-files`) en OpenShift (los ServiceMonitor de `deploy/`): confidencial, solo `client_credentials`, con un audience mapper por API; sus roles, en el paso 8 |
| 7 | `mto-notification-dev.json` / `mto-configuration-dev.json` / `mto-stock-dev.json` / `mto-maintenance-dev.json` / `mto-users-dev.json` / `mto-field-dev.json` / `mto-resources-dev.json` / `mto-production-dev.json` / `mto-backoffice-dev.json` | cada servicio | usuarios de desarrollo (por `partialImport`; los de puesto, en `mto-resources-dev.json`) y secretos locales de las cuentas de servicio y del cliente `mto-backoffice` (por la API de administracion, sobre el cliente ya importado) |
| 8 | *(API de administracion)* | platform | `stock-read` y `stock-write` para las cuentas de servicio `mto-maintenance-svc` y `mto-production-svc`; `view-users`, `query-users`, `manage-users`, `view-clients`, `query-clients` y `view-realm` de `realm-management` para `mto-users-svc`; `view-events`, `view-users`, `query-users`, `view-clients`, `query-clients` y `view-realm` para `mto-notification-svc`; `maintenance-read` y `maintenance-write` de `mto-maintenance-api` para `mto-field-svc`; `view-users`, `query-users` y `view-realm` para `mto-resources-svc`; `resources-telematics-write` de `mto-resources-api` para `mto-telematics-svc`; `ops-metrics` de los ocho API para `mto-metrics-svc` |
| 9 | *(API de administracion)* | platform | los eventos del realm tal como los declara `mto-realm.json` (`events/config` y el atributo `adminEventsExpiration`) y, si se aplican los usuarios de desarrollo, el `smtpServer` hacia Mailpit de `mto-realm-local.json` |

El paso 1 lo hace el contenedor al arrancar (`--import-realm`); del 1b al 9, `apply-partials.sh`.

El paso 1 solo actua al **crear** el realm, y el contenedor de Keycloak no tiene volumen: un cambio
en `mto-realm*.json` (como el post-logout de `mto-frontend`) se aplica recreando Keycloak y
volviendo a ensamblar el realm, a costa de lo que se hubiera creado a mano en el:

```bash
docker compose up -d --force-recreate keycloak
./keycloak/apply-partials.sh
```

Los secretos del paso 7 no se importan con el resto del fichero, y el motivo cuesta caro si no se
sabe: **una importacion parcial con `OVERWRITE` sustituye el cliente ENTERO** por lo que trae el
fichero, y los ficheros de desarrollo reabren cada cliente confidencial solo con `{clientId, secret}`.
Medido sobre Keycloak 26.1.5 con un realm recien creado, al aplicarlos tal cual:

- `mto-backoffice` se quedaba sin redirect URI, sin post-logout y sin sus cinco audience mapper, asi
  que el login del backoffice no podia funcionar;
- las tres cuentas de servicio perdian su audiencia hacia `mto-stock-api` y la cuenta de servicio, y
  ganaban el flujo de navegador.

Antes se creia que `partialImport` no aplicaba `serviceAccountsEnabled`, y el guion lo reponia con un
paso propio (el antiguo 7b). Si lo aplica: lo que lo borraba era el fichero de desarrollo. Ahora de
esos ficheros se importa todo menos los clientes que solo traen el secreto, y el secreto se pone sobre
el cliente ya importado (se lee entero y se devuelve con el secreto). `scripts/check_applied_realm.py`
lo comprueba en el CI contra un Keycloak de verdad (abajo).

El 8 existe porque una importacion parcial no asigna roles a la cuenta de servicio de un cliente,
y la parcial de un servicio tampoco deberia decidir por si sola que puede tocar en el almacen de
otro —ni, en el caso de `mto-users`, que puede administrar del realm—; en un entorno desplegado se
hace con el Job del realm de `deploy/`, que los pone como usuarios `service-account-*` sacados de la misma lista que
comprueba `check_applied_realm.py` (`ROLES_DE_SERVICIO`). `mto-users-svc` lleva solo esos seis roles de `realm-management`: ni
`manage-realm`, ni `manage-clients`, ni `realm-admin`, y nunca una credencial del realm `master`.
`mto-notification-svc` es un lector: `view-events` para los eventos y los cinco de solo lectura del
directorio para poner nombre y correo a una audiencia; nunca `manage-events` (ni reconfigura ni
borra eventos) ni `manage-users`. `mto-resources-svc` tambien solo lee: los usuarios y los miembros de los
perfiles de puesto (`view-realm` es lo que pide leer los miembros de un rol de realm), para
`GET /api/resources/reports/position-discrepancies`. `mto-telematics-svc` es la pasarela de los GPS: solo
`resources-telematics-write`, que no abre nada mas que `POST /telematics/positions`. `mto-metrics-svc` solo
`ops-metrics` de cada API: lee las metricas y no puede tocar el outbox ni ningun otro endpoint de escritura del
Actuator (`ops-write`).

El 9 existe porque los eventos del realm son un ajuste del realm, no de un cliente, y ninguna
parcial los trae. El `--import-realm` del paso 1 ya los aplica, pero solo al crear el realm: un
Keycloak que ya tenia el realm de antes de que existieran, o un entorno desplegado donde se importo
una vez, se quedaria sin ellos y `mto-notification` leeria una lista vacia sin que nada fallara. Por
la API es reejecutable.

**El orden no es un detalle.** Un compuesto solo puede nombrar roles de clientes que ya existan en
el realm: `mto-ops-cross-service.json` los nombra todos y `mto-positions-cross-service.json` seis, asi
que van detras de las parciales que los crean; y la de `mto-notification` va la primera porque los
perfiles de los demas nombraran sus permisos. Al reves Keycloak responde *App doesn't exist in role
definitions* y no aplica nada. Con un usuario es peor, porque no falla: si lleva un perfil que aun no
existe, Keycloak crea un rol vacio con ese nombre y la persona entra sin permisos. Por eso los
ficheros de desarrollo van al final, detras de los perfiles de puesto que llevan los usuarios de
puesto de `mto-resources-dev.json`.

### La pagina de login

El login del realm tiene el estilo de las dos aplicaciones: verde y blanco, con JetBrains Mono. Es el tema `mto`
de `keycloak/themes/mto`, que los dos realm piden (`loginTheme`) junto con el castellano
(`internationalizationEnabled`, `supportedLocales` y `defaultLocale` en `es`, el unico idioma, asi que no hay
selector). Hereda del de Keycloak 26 (`keycloak.v2`) y solo cambia la hoja de estilo
(`login/resources/css/mto.css`): las plantillas, los textos y los ids del formulario (`#username`, `#password`,
`#kc-login`, los del e2e) son los de Keycloak, asi que una version nueva no obliga a rehacer nada. Lo mismo vale
para todas las paginas del login: entrar, la contrasena temporal que pone `mto-users`, los errores y la
confirmacion de cierre de sesion. La letra (OFL-1.1, con su `OFL.txt`) y las imagenes las sirve el propio
Keycloak. Los colores son los de `src/ui/brand.js` y `src/styles/app.css` de `mto-frontend` y los de
`styles.css` de `mto-backoffice`: un cambio alli se trae aqui.

El compose lo monta en `/opt/keycloak/themes/mto`, y `start-dev` no guarda los temas en cache: un cambio en
`keycloak/themes/mto` se ve al recargar. En un entorno desplegado lo lleva el chart `mto-infra`
(`deploy/README.md`, *El tema de login*). Un Keycloak sin el tema no falla: entra con el suyo de siempre y deja
un ERROR en el log por cada pagina de login. Por eso lo comprueba el CI (`scripts/check_login_theme.py`).

### La proteccion de fuerza bruta

`mto-realm.json` (y el local, igual) la lleva activa (`bruteForceProtected`): a los diez fallos seguidos
de una persona (`failureFactor`) Keycloak la bloquea un rato que crece con cada fallo de mas
(`waitIncrementSeconds`, un minuto, hasta `maxFailureWaitSeconds`, un cuarto de hora), nunca para
siempre (`permanentLockout: false`), y el recuento se olvida a las doce horas sin fallos. Sin ella
Keycloak no emitia nunca `USER_DISABLED_BY_TEMPORARY_LOCKOUT`, y la regla `access-lockout` de
`mto-notification` no avisaba de nada. La racha de tres fallos de `mto-notification` sigue avisando
antes, sin bloquear.

### Los eventos del realm

`mto-realm.json` (y el local, igual) activa los **eventos de acceso** (`eventsEnabled`, 7 dias de
`eventsExpiration`) con una lista explicita de tipos —los que hablan de una persona: `LOGIN`,
`LOGIN_ERROR`, `LOGOUT`, los cambios de contrasena y de credenciales, los bloqueos, `IMPERSONATE`,
`UPDATE_PROFILE`, `UPDATE_EMAIL`— y **no** los de maquina (`CLIENT_LOGIN`, `CODE_TO_TOKEN`,
`REFRESH_TOKEN`, `INTROSPECT_TOKEN`, `USER_INFO_REQUEST`), que serian uno por token de cada cuenta
de servicio y llenarian la tabla sin decir nada. Y los **eventos de administracion**
(`adminEventsEnabled`, `adminEventsDetailsEnabled: true`, 7 dias en el atributo de realm
`adminEventsExpiration`): quien cambio que en el realm, desde que cliente y desde que IP. La
representacion que llevan pasa por `StripSecretsUtils` en Keycloak, asi que nunca contiene una
credencial. Siete dias bastan porque Keycloak no es el archivo: `mto-notification` los lee cada
pocos segundos y se los queda. `check_realm_consistency.py` exige que esten activados con los tipos
imprescindibles y sin los ruidosos, y `check_applied_realm.py` que Keycloak se haya quedado con
ellos.

El realm base trae ademas el **perfil de usuario declarativo** con
`unmanagedAttributePolicy: ADMIN_EDIT`. Sin el, Keycloak 26 descarta en silencio los `attributes`
que `mto-users` manda al crear o modificar un usuario: la llamada responde 200 y el atributo no
existe. Se declara con los cuatro atributos del perfil por defecto (`username`, `email`,
`firstName`, `lastName`) mas la politica; una configuracion que solo lleve la politica deja el
perfil sin atributos y se pierden `firstName` y `lastName`.

Cada servicio sigue siendo dueño de sus clientes, roles y perfiles, en su propio repositorio: asi
un rol se cambia en el mismo commit que el codigo que lo comprueba (`SecurityRoles`). La plataforma
es dueña del realm base, de los perfiles que cruzan servicios (`mto-ops` y los de puesto) y del
orden.

Los usuarios de desarrollo van en un fichero aparte del de clientes y roles para que la parcial se
pueda aplicar en un entorno desplegado sin arrastrarlos:

```bash
./keycloak/apply-partials.sh --no-dev-users
```

### Los perfiles de puesto

Un perfil de servicio (`mto-maintenance-technician`, `mto-warehouse-viewer`...) dice que se puede
hacer en un servicio; un **perfil de puesto** dice que puede hacer en todo el dominio quien ocupa un
puesto de la organizacion de `mto-resources`. Cruzan siete servicios, asi que no son de ninguno: viven
en `keycloak/mto-positions-cross-service.json`, como `mto-ops`, y cada uno lista sus roles de cliente
uno a uno, sin anidar perfiles de servicio, para que lo que uno de ellos gane despues no lo gane un
puesto sin pasar por ese fichero (`check_realm_consistency.py` lo exige).

| perfil | `mto-notification-api` | `mto-field-api` | `mto-maintenance-api` | `mto-configuration-api` | `mto-stock-api` | `mto-resources-api` | `mto-production-api` |
|---|---|---|---|---|---|---|---|
| `mto-position-worker` | `notification-inbox` | `field-team` | `maintenance-read` | — | — | `resources-read` | `production-read` |
| `mto-position-team-leader` | `notification-inbox` | `field-team` | `maintenance-read`, `maintenance-write` | `config-read` | `stock-read` | `resources-read`, `resources-location-write` | `production-read`, `production-write` |
| `mto-position-supervisor` | `notification-inbox`, `notification-activity-read` | `field-team`, `field-supervise` | `maintenance-read`, `maintenance-write` | `config-read` | `stock-read` | `resources-read`, `resources-location-write` | `production-read`, `production-write`, `production-supervise` |
| `mto-position-chief-supervisor` | `notification-inbox`, `notification-activity-read` | `field-team`, `field-supervise` | `maintenance-read`, `maintenance-write`, `maintenance-supervise` | `config-read` | `stock-read` | `resources-read`, `resources-location-write` | `production-read`, `production-write`, `production-supervise` |
| `mto-position-chief-maintenance` | `notification-inbox`, `notification-activity-read` | `field-watch` | `maintenance-read`, `maintenance-write`, `maintenance-supervise`, `maintenance-delete` | `config-read` | `stock-read` | `resources-read`, `resources-write`, `resources-fleet-write`, `resources-location-write` | `production-read` |
| `mto-position-chief-construction` | `notification-inbox`, `notification-activity-read` | — | — | `config-read` | `stock-read` | `resources-read`, `resources-write`, `resources-fleet-write`, `resources-location-write` | `production-read`, `production-write`, `production-supervise`, `production-delete` |
| `mto-position-project-manager` | `notification-inbox`, `notification-activity-read` | `field-watch` | `maintenance-read` | `config-read` | `stock-read` | `resources-read` | `production-read` |

`field-watch` es el tablero de una posesion en solo lectura (`WatchPossessionBoard`, sin abrir, cerrar
ni ordenar nada): el jefe de mantenimiento y el jefe de proyecto siguen la noche desde fuera.

Permiso no es puesto: el perfil dice que puede hacer una persona; a quien dirige y en que EP lo dice
el organigrama de `mto-resources`, que nunca escribe el realm. Se guardan separados a proposito: un
suplente puede necesitar el perfil sin cambiar de puesto.

### Usuarios de desarrollo

Los crea el paso 7. La contraseña de todos es `local`.

Además de los perfiles de su fichero, cada uno lleva el rol por defecto del realm (`default-roles-mto`, con
`offline_access`), como cualquier usuario creado por la consola o por `mto-users`: una importación parcial no
lo añade sola, así que `apply-partials.sh` lo pone al importarlos. Sin él, quien pide el scope
`offline_access` (`mto-mobile`, para trabajar sin cobertura) no entra: `not_allowed`. Las aplicaciones web no
lo piden y no lo notan. `scripts/check_applied_realm.py` entra con cada usuario pidiendo ese scope.

| usuario | perfil |
|---|---|
| `config.lector` / `.editor` / `.responsable` / `.auditor` / `.ops` | `mto-viewer` / `mto-editor` / `mto-admin` / `mto-auditor` / `mto-ops` |
| `almacen.lector` / `.operario` / `.responsable` | `mto-warehouse-viewer` / `mto-warehouse-operator` / `mto-warehouse-admin` |
| `mantenimiento.lector` / `.tecnico` / `.responsable` | `mto-maintenance-viewer` / `mto-maintenance-technician` / `mto-maintenance-manager` |
| `usuarios.lector` / `.gestor` / `.responsable` | `mto-users-viewer` / `mto-users-manager` / `mto-users-admin` |
| `notificacion.lector` / `.auditor` / `.responsable` | `mto-notification-viewer` / `mto-notification-auditor` / `mto-notification-admin` |
| `campo.tecnico1` / `.tecnico2` / `campo.responsable` | `mto-field-technician` / `mto-field-technician` / `mto-field-supervisor` |
| `recursos.lector` / `.gestor` / `.responsable` | `mto-resources-viewer` / `mto-resources-manager` / `mto-resources-admin` |
| `produccion.lector` / `.encargado` / `.responsable` | `mto-production-viewer` / `mto-production-foreman` / `mto-production-manager` |
| `equipo.operario` / `.jefe` / `.supervisor` / `.jefe-supervisores` | `mto-position-worker` / `mto-position-team-leader` / `mto-position-supervisor` / `mto-position-chief-supervisor` |
| `mantenimiento.jefe` / `construccion.jefe` / `proyecto.jefe` | `mto-position-chief-maintenance` / `mto-position-chief-construction` / `mto-position-project-manager` |

Los siete ultimos, uno por puesto, los trae `mto-resources-dev.json`. `equipo.operario` y
`equipo.jefe` estan en el grupo `A` (lo declara la parcial de `mto-field`, aplicada antes que los
ficheros de desarrollo), asi que con `field-team` se unen en `mto-field` a los turnos del equipo `A`;
`equipo.supervisor` y `equipo.jefe-supervisores`, con `field-supervise`, a cualquiera. Hasta que se
llamaron como los equipos de mantenimiento, los grupos eran `EQ-NORTE` y `EQ-SUR`: la importacion
parcial no borra nada, asi que en un realm ya cargado se quedan, vacios (los usuarios de desarrollo se
sobrescriben y pasan a `A` y `B`), y se borran a mano en la consola o con `docker compose down -v`.

### Pedir un token a mano

El realm esta pensado para Authorization Code con PKCE y un frontal en `localhost:4200`. En local
ese frontal no siempre esta levantado, y probar la API con `curl` o cargar un maestro necesita un
token. Por eso `mto-realm-local.json` —y **solo** ese— abre el *password grant* en `mto-frontend`:

```bash
curl -sS -X POST http://auth.mto.local:8082/realms/mto/protocol/openid-connect/token \
  -d grant_type=password -d client_id=mto-frontend \
  -d username=config.responsable -d password=local -o /tmp/tok.json
TOKEN=$(grep -o '"access_token":"[^"]*"' /tmp/tok.json | cut -d'"' -f4)
```

El token dura 5 minutos (`accessTokenLifespan`), así que un **401 con el cuerpo vacío** a mitad de
una carga larga casi siempre es eso y no un problema de permisos.

Dos cosas que conviene tener presentes:

- **En lo que se despliega se queda cerrado.** El *password grant* manda la contraseña del usuario
  al cliente, que es justo lo que Authorization Code existe para evitar. `mto-realm.json` lo tiene
  a `false` y `check_realm_consistency.py` falla si alguien lo abre ahí.
- **Extrae el token sin que se cuele un byte de control.** El `grep -o` corta en la comilla de
  cierre; un `print()` de Python en Windows añade un `\r` que sobrevive a `$(...)`, viaja dentro de
  la cabecera `Authorization` y se traduce en un **400 con el cuerpo vacío y nada en el log de
  Keycloak**, porque la petición no llega a su código. Es el mismo fallo que documenta
  `apply-partials.sh`, y el síntoma no se parece en nada a su causa.

Las posiciones de un GPS, como las manda su pasarela (con la cuenta de servicio y su secreto de
desarrollo; el vehiculo lleva ese dispositivo en `telematicsDeviceId`):

```bash
curl -sS -X POST http://auth.mto.local:8082/realms/mto/protocol/openid-connect/token \
  -u mto-telematics-svc:mto-telematics-svc-secret -d grant_type=client_credentials -o /tmp/gps.json
GPS=$(grep -o '"access_token":"[^"]*"' /tmp/gps.json | cut -d'"' -f4)
curl -sS -X POST http://localhost:8090/api/resources/telematics/positions \
  -H "Authorization: Bearer $GPS" -H 'Content-Type: application/json' \
  -d '{"positions":[{"deviceId":"GPS-4471","observedAt":"2026-10-19T05:42:10Z","latitude":32.794046,"longitude":34.989571}]}'
```

Cada una vuelve con lo que se hizo: `RECORDED` (el vehiculo queda `ON_ROAD`, origen `TELEMATICS`) o
`IGNORED` con su motivo (un dispositivo de ningun vehiculo, uno de solo via, uno en la via por un turno, o
menos de 5 minutos desde la anterior).

## Comprobar que el realm sigue encajando

```bash
python3 scripts/check_realm_consistency.py
```

Sustituye a `RealmDefinitionsTest`, que vivia en `mto-configuration` y solo veia los ficheros de
ese repositorio. Sin dependencias: este repositorio no lleva Maven. Comprueba, recorriendo los
ficheros **en el orden en que se aplican**, que ningun compuesto nombre un cliente o un rol que
todavia no existe, que el realm base y el local no se separen, que el base no gane usuarios ni
secretos **ni abra el password grant**, que los eventos del realm esten activados con los tipos
que `mto-notification` necesita y sin los de maquina, que todo cliente de login (`mto-frontend` y
`mto-backoffice`) emita audiencia para todos los API, que ningun cliente se declare dos veces con
contenido distinto, que ningun texto se pase del ancho de su columna en Keycloak, que `mto-ops`
cubra el Actuator (o las metricas) de todos los servicios, que `mto-metrics-svc` sea solo una cuenta de servicio y emita
audiencia hacia todo API con `ops-metrics`, que los perfiles de puesto sean planos y se llamen
`mto-position-*`, y que ningun usuario de desarrollo lleve un perfil ni entre en un grupo que
todavia no existen cuando se importa.

Los clientes del realm base y el local se comparan **campo a campo**, no solo por su nombre: una
diferencia de flags entre los dos es precisamente lo que deja el stack local probando una
autorizacion distinta de la real. Las diferencias deliberadas se declaran en
`DELTAS_DE_CLIENTE_PERMITIDOS`, con el motivo al lado.

Lo ejecuta el CI de este repositorio, que hace checkout de todos los hermanos.

### Y que Keycloak se queda con lo que dicen

```bash
./keycloak/apply-partials.sh && python3 scripts/check_applied_realm.py
```

Leer los ficheros no basta: lo que Keycloak hace con ellos solo se ve aplicandolos, y el fallo de los
secretos de desarrollo (arriba) no lo veia ninguna comprobacion estatica. `check_applied_realm.py`
lee el realm ya ensamblado por la API de administracion y exige a cada cliente lo que declara su
parcial (flags, URIs, atributos y audience mapper), a cada secreto de desarrollo que sea el que tiene
su cliente, a cada cuenta de servicio los roles que le concede el guion, a cada usuario de desarrollo
que obtenga un token offline, y a los eventos del realm y al SMTP que sean los que declaran los ficheros. El CI lo ejecuta tras levantar el Keycloak del
compose y aplicar las parciales, en el mismo job.

Un entorno desplegado no lleva los ficheros de desarrollo, y sus URLs son otras. Para el:

```bash
python3 scripts/check_applied_realm.py --no-dev-users --overrides deploy/keycloak/overrides.example.json
```

`--no-dev-users` parte de `mto-realm.json` (no del local) y no espera ni usuarios, ni secretos de desarrollo,
ni el SMTP de Mailpit; `--overrides` es lo que el entorno cambia (las URLs de `mto-frontend` y `mto-backoffice`,
el SMTP...), el mismo fichero con el que `deploy/keycloak/build_realm_import.py` monta el realm que aplica
keycloak-config-cli. Es lo que hace el Job de comprobacion del chart `mto-realm` tras cada sincronizacion, y
el CI lo prueba contra un segundo Keycloak limpio: monta el realm, lo aplica dos veces y lo comprueba.

### Y que la pagina de login lleva su tema

```bash
python3 scripts/check_login_theme.py --kc-url http://localhost:8082
```

Pide la pagina de login del realm como la pide la SPA y comprueba que enlaza la hoja del tema `mto` y que
Keycloak la sirve, con sus letras y sus imagenes, tal como esta en `keycloak/themes/mto`. El CI lo hace con
el Keycloak del compose y con el limpio del realm desplegado (con `--overrides deploy/keycloak/overrides.example.json`:
la redireccion de `mto-frontend` es la del entorno), y con `--rendered` sobre el `mto-infra.yaml`
de cada entorno renderizado (`deploy/README.md`, *El tema de login*).

### Y que el stack entero hace lo que se espera

```bash
docker compose --profile all up -d && ./keycloak/apply-partials.sh
scripts/smoke_notification.sh
```

Con el stack levantado, `scripts/smoke_notification.sh` comprueba de punta a punta, con `curl` y
tokens del *password grant* local, lo que `mto-notification` necesita del resto: que responde y que
el gateway le enruta, que el token de una persona lleva su audiencia y sus permisos (y que un permiso
no abre el recurso de otro), que Keycloak registra un login y sus fallos y que `mto-notification-svc`
puede leerlos, y que el correo del realm llega a Mailpit. Con la fase 2a comprueba ademas el
servicio entero: las dos fuentes de Keycloak avanzando (`/admin/sources`), el login y los fallos en
`/access` (y nunca en `/activity`), la racha de tres fallos como **un** `access.login.streak` y **un**
aviso en la bandeja de `config.ops` y en Mailpit (con la entrega expandida por el directorio), que un
cuarto fallo no repite, y que un cambio del realm hecho con `admin-cli` llega como «fuera de la
aplicacion». Y con las fuentes de las fases 2b a 4b: que un cambio hecho desde `mto-users` llega con
la persona y el evento de Keycloak del mismo cambio queda fundido con el, que un trabajo de
`mto-configuration` (una importacion de listas de valores en seco) deja **una** linea y **un** aviso a
quien lo lanzo, que una orden urgente avisa a `mantenimiento.responsable` en su bandeja y por correo, y
que un material que cruza su minimo avisa a `almacen.responsable` una vez aunque vuelva a cruzar.

Toca datos de verdad, con nombres que se reconocen: el tramo `SMOKE-NOTIF` de mantenimiento (via
999999) y el almacen `SMOKE-NOTIF` de stock se crean la primera vez y se reutilizan; cada pasada deja
una orden urgente cancelada, un material `SMOKE-<fecha>` retirado y sus avisos y correos. Con todo bien
termina en `47 comprobaciones bien, 0 mal.`; entre dos pasadas conviene dejar diez minutos, porque el
paso 8 espera exactamente una racha de `config.lector` en ese tiempo.

### Y las dos aplicaciones, de punta a punta, como en el CI

```bash
scripts/e2e.sh
```

Corre las pruebas de navegador de `mto-frontend` (`e2e/`, Playwright) contra la plataforma entera, con
los dos frontales: cada pantalla contra su servicio de verdad, el SSO compartido y el enlace entre las
dos aplicaciones («Abrir en el backoffice» y vuelta, con la misma ruta y sus filtros). Es lo que hace
el job `e2e` del CI de este repositorio (tras el del realm: en cada PR, en `master`, en la pasada
semanal y a mano) y el de los CI de `mto-frontend` y `mto-backoffice`, de modo que un cambio
coordinado (el guion, las pruebas y las aplicaciones en la misma rama) se prueba junto en cualquiera
de los tres.

1. Clona en superficial, al lado de este repositorio, los hermanos que falten: en la misma rama si la
   tienen y si no en `master`, como el job del realm. Los que ya esten se usan tal cual.
2. Usa para cada aplicacion la imagen que su CI publico para ese commit (`sha-<7>` en GHCR) o, si no
   existe (una rama de trabajo, el commit de un PR), la construye desde el checkout con la etiqueta
   `e2e`; `MTO_<APP>_TAG` le dice a compose cual. La salida de cada construccion queda en
   `e2e-output/build-mto-<app>.log`.
3. Copia `.env.example` si no hay `.env`, levanta la infraestructura con `--wait`, ensambla el realm
   con `apply-partials.sh`, levanta las aplicaciones y espera a que todas respondan (seis minutos como
   mucho).
4. Corre Playwright en `mto-frontend` con `CI=true`: mas margen por prueba, sin `test.only` y sin
   reintentos, porque un fallo se diagnostica y no se repite. El informe queda en
   `mto-frontend/playwright-report` y las trazas de lo que falle, en `mto-frontend/test-results`.

Si algo falla, el estado y los logs de compose quedan en `e2e-output/` (el CI los sube en el artefacto
`e2e-report`, junto al informe) y la plataforma se queda levantada para mirarla. El propio log dice
ademas lo que hace falta para entenderlo sin bajarse el artefacto, cada cosa en su grupo: por que no se
ha construido una imagen (las ultimas 80 lineas de su `docker build`: una descarga de Maven o de npm
caida, por ejemplo), la pagina de cada prueba que ha fallado (su `error-context.md`, con el error y lo
que ensenaba la pantalla) y las ultimas 200 lineas de cada aplicacion. En local hace falta Docker,
Node 22 y la plataforma parada: el guion la levanta con las imagenes de cada commit. No hace falta
tocar `/etc/hosts`: el navegador de Playwright resuelve `auth.mto.local` por su cuenta y las pruebas
piden sus tokens a `localhost`.

`scripts/smoke_notification.sh` sigue siendo manual: su peor caso ronda los 25 minutos y pide diez
entre pasadas.

## Desplegar en OpenShift

`deploy/` lleva un entorno (staging o prod) a OpenShift con varias replicas de cada servicio; el detalle,
en `deploy/README.md`.

- **`deploy/ansible/`** prepara el cluster una vez por entorno: entra con `redhat.openshift.openshift_auth`,
  instala los operadores (OpenShift GitOps, CloudNativePG, RabbitMQ Cluster Operator, cert-manager, ODF y,
  en el proyecto, RHBK), crea el proyecto con su cuota, crea los secretos desde Ansible Vault (`no_log`) y
  entrega el entorno a Argo CD con una Application raiz.
- **`deploy/gitops/`** es lo que despliega Argo CD (App of Apps): la infraestructura (PostgreSQL, RabbitMQ,
  Redis y Keycloak, por sus operadores), el realm (un Job con keycloak-config-cli y otro con
  `check_applied_realm.py`) y cada servicio con su Deployment, Service, Route, HPA, PDB y ServiceMonitor.
- **`deploy/keycloak/`** monta el realm de un entorno a partir de los mismos ficheros que
  `apply-partials.sh`, en el mismo orden, sin los de desarrollo.

- **`deploy/crc/`** es la guia para desplegarlo, con ese mismo playbook y Argo CD, en OpenShift Local (el
  OpenShift de un nodo, en tu maquina): el entorno `crc`, con una replica de cada cosa y dos tamanos, para una
  maquina de 16 GB y para una de 32.
- **`deploy/local/`** levanta esos mismos charts, sin OpenShift, en un cluster de kind en tu maquina (el
  entorno `local`): para probar el orden de arranque, los operadores y los values antes de tener un cluster
  (`deploy/local/README.md`, con lo que prueba y lo que no).

Lo comprueba el job `deploy` del CI (`helm lint`, lo que renderizaria Argo CD en los cuatro entornos,
`kubeconform`, `ansible-lint` y `--syntax-check`), y el camino del realm, el job `realm`.

## Parar

```bash
docker compose --profile all down      # conserva los datos
docker compose --profile all down -v   # borra volumenes; el init de Postgres vuelve a aplicarse
```

Los usuarios y las bases los crea `postgres/init/01-databases.sql`, que PostgreSQL ejecuta **solo**
en la primera inicializacion del volumen. Cambiar un nombre o una credencial de base en `.env`
exige `down -v`.

### Una base nueva en un stack ya levantado

Una base que se anade despues (las de `mto-notification`, `mto-field`, `mto-resources`, `mto-production` y `mto-files` lo fueron)
no aparece sola en un volumen que ya existia, porque el init no vuelve a ejecutarse. No hace falta
`down -v` ni perder datos: el guion es reejecutable (crea solo lo que no existe), asi que basta con
recrear `postgres` para que lleve las variables nuevas y pasarselo a `psql` dentro del contenedor:

```bash
docker compose up -d --force-recreate postgres
docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /docker-entrypoint-initdb.d/01-databases.sql'
```
