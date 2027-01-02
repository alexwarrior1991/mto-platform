# MTO en OpenShift Local (crc)

Un cuarto entorno, `crc`: MTO en [OpenShift Local](https://developers.redhat.com/products/openshift-local),
el OpenShift de un solo nodo que corre en una maquina virtual en tu ordenador. Se despliega **por el mismo
camino que staging**: el playbook de Ansible prepara el cluster y Argo CD (OpenShift GitOps) despliega desde
Git, por ondas. Sirve para aprender OpenShift con algo de verdad delante, y para que la primera vez que el
playbook toque un cluster no sea en uno que importe.

Frente al entorno `local` (kind, `../local/README.md`): aquello es Kubernetes a secas y arranca en minutos;
esto es OpenShift (Routes, SCC, OLM, RHBK, Argo CD), pesa mucho mas y es lo que se parece a staging.

> **Nada de esto se ha ejecutado contra un OpenShift.** Se escribio sin cluster: los charts y el playbook
> estan validados sin el (render, esquemas, lint, y los roles que no dependen de OpenShift, contra un
> Kubernetes de pruebas), no desplegados. La seccion *Lo que queda por probar* dice que puede fallar la
> primera vez, de mas a menos probable. Si algo de esta guia no coincide con lo que ves, manda lo que ves.

## Que necesitas

- **Una maquina donde corra crc.** Linux (lo soportado: RHEL, CentOS Stream y Fedora recientes; en Ubuntu y
  Debian funciona, sin soporte), Windows 11 **Pro** o superior (no Home: hace falta Hyper-V) o macOS 15. Con
  virtualizacion activada en la BIOS. No vale una maquina virtual dentro de otra.
- **CPU**: 4 nucleos fisicos es el minimo de crc, y con MTO **probablemente no basta**: cuenta con 6 hilos
  para el subconjunto y 8 para todo (*CPU*, abajo). **Disco**: 35 GB libres como minimo; con MTO, mejor 60.
- **Memoria**: crc pide 10,5 GB solo para el cluster vacio. MTO cabe de dos maneras (*Memoria*, abajo): en
  una maquina de **16 GB**, un subconjunto; en una de **32 GB**, entero.
- **Una cuenta de Red Hat** (gratuita, la de desarrollador vale), para descargar crc y su *pull secret*: la
  credencial con la que el cluster baja las imagenes de Red Hat y ve los catalogos de operadores. Las dos
  cosas, en <https://console.redhat.com/openshift/create/local>.
- **Salida a Internet** desde la maquina: las imagenes (`ghcr.io`, `docker.io`, `quay.io`,
  `registry.redhat.io`, `registry.access.redhat.com`) y `github.com` (Argo CD lee este repositorio, y el Job
  del realm clona los diez).
- Para lanzar el playbook, en la misma maquina o en otra que llegue a la API: Python 3.11 o posterior.

## Memoria: dos tamanos

Lo medido es lo que ocupa cada pieza de MTO recien arrancada, en el entorno `local` (kind, con las mismas
imagenes y la misma configuracion). Lo que ocupan OpenShift y Argo CD **es una estimacion**, no una medida.

| | 16 GB (mini) | 32 GB (entero) |
|---|---|---|
| PostgreSQL, RabbitMQ, Redis y Keycloak (medido) | 1,0 GiB | 1,0 GiB |
| Los operadores de PostgreSQL, RabbitMQ y Keycloak (medido en kind; aqui los instala OLM) | 0,25 GiB | 0,25 GiB |
| Servicios (medido; `mto-backoffice`, estimado en 0,45) | 0,9 GiB: users, configuration, gateway y frontend | 3,5 GiB: los diez |
| **MTO** | **2,2 GiB** | **4,8 GiB** |
| OpenShift GitOps: Argo CD y su operador (estimado) | 1,2 GiB | 1,2 GiB |
| OpenShift Local vacio (estimado: lo que usa de sus 10,5 GB) | 8 GiB | 8 GiB |
| **Total dentro de la maquina virtual** | **11,4 GiB** | **14 GiB** |
| Memoria que darle a crc | 13 GiB (`13312`) | 20 GiB (`20480`) o mas |
| Lo que le queda a la maquina | unos 3 GB | 12 GB |

Por servicio (MiB, medido): configuration 457, notification 466, resources 462, maintenance 440, field 395,
stock 390, users 257, gateway 210, frontend 5; Keycloak 764, PostgreSQL 159, RabbitMQ 109, Redis 4.

- **Con 16 GB** la maquina se queda con unos 3 GB para si misma: que sea un Linux sin apenas nada mas, y el
  navegador, en otro ordenador (*Entrar desde otro ordenador*). El margen dentro del cluster es de un
  gigabyte y medio: si OpenShift ocupa mas de lo estimado, lo primero que se nota son pods que no arrancan
  (`Pending`, `Insufficient memory`) o que el nodo los echa (`Evicted`).
- Que se despliega lo dice `argocd_value_files` del inventario (`ansible/inventories/crc/group_vars/all/main.yml`):
  con `values-crc-mini.yaml` detras de `values-crc.yaml`, el subconjunto; sin esa linea, todo. El fichero
  `gitops/apps/values-crc-mini.yaml` es una lista (`disabledApplications`): se puede quitar de ella un
  servicio mas si sobra memoria (`stock` es el siguiente que tiene sentido).
- En el subconjunto, lo que falta se nota: el gateway responde 503 por esos servicios y sus pantallas de la
  SPA avisan. Lo que hay funciona entero: entrar, Usuarios, Catalogos, Infraestructura y Trabajos.

## CPU

En un nodo lo que limita no es la CPU que se usa sino la que se **pide** (`requests`): el planificador no pone
un pod si la suma de lo pedido pasa de lo que tiene el nodo, aunque este ocioso. `crc config set cpus` cuenta
hilos de la maquina (vCPU), y parte de cada uno se la reserva el sistema.

| CPU pedida | mini | entero | |
|---|---|---|---|
| MTO (`values/crc`) | 0,28 | 0,40 | exacto: sale del render |
| El operador de Keycloak y los Jobs del realm, mientras corren | 0,2 | 0,2 | el `LimitRange` del proyecto, si no dicen otra cosa |
| OpenShift GitOps: Argo CD con sus valores de fabrica y su operador | 1,5 | 1,5 | estimado |
| Los operadores de PostgreSQL y RabbitMQ | 0,2 | 0,2 | estimado |
| OpenShift Local vacio | 2,5 a 3 | 2,5 a 3 | estimado |
| **Total** | **4,7 a 5,2** | **4,8 a 5,3** | |

MTO pide muy poco a proposito; lo que no cabe es lo de alrededor. **Con `cpus 4` lo mas probable es que no
quepa**: se quedarian pods en `Pending` con `Insufficient cpu` (de Argo CD, lo primero). Por eso:

- `crc config set cpus 6` para cualquiera de los dos tamanos, si la maquina tiene 6 hilos o mas (un procesador
  de 4 nucleos con 8 hilos vale); `8` con el entero, para que ademas arranque en un tiempo razonable.
- Si la maquina solo tiene 4 hilos, no hay forma limpia: se puede intentar y, si Argo CD no cabe, bajarle lo
  que pide en su recurso `ArgoCD` (`oc -n openshift-gitops edit argocd openshift-gitops`, los `resources` de
  cada componente). No esta probado ni automatizado.

Las tres cifras estimadas no estan medidas: `oc describe node | grep -A8 'Allocated resources'` dice la suma
de verdad en cuanto arranque crc, antes de lanzar nada.

## 1. Instalar y arrancar OpenShift Local

En la maquina que lo va a correr (los ejemplos, en Linux):

```bash
# descargado de console.redhat.com/openshift/create/local, junto con el pull secret (pull-secret.txt)
tar xvf crc-linux-amd64.tar.xz && mkdir -p ~/bin && cp crc-linux-*-amd64/crc ~/bin/ && export PATH=$PATH:$HOME/bin

crc config set memory 13312      # en MiB. Con 32 GB: 20480
crc config set cpus 6            # hilos de la maquina; con 4, el minimo, lo mas probable es que no quepa (CPU, arriba)
crc config set disk-size 60      # en GiB (por defecto, 31)
crc config set pull-secret-file ~/pull-secret.txt

crc setup                        # prepara la maquina (libvirt, red): pide sudo, y baja unos GB la primera vez
crc start                        # crea la maquina virtual y arranca el cluster: 10 a 20 minutos
```

`crc start` termina diciendo la URL de la consola y dos usuarios: `developer` y **`kubeadmin`**, el
administrador, que es con el que trabaja todo lo que sigue. Su contrasena se vuelve a ver con:

```bash
crc console --credentials
```

`oc` es el cliente de OpenShift (un `kubectl` con mas cosas); crc trae el suyo:

```bash
eval "$(crc oc-env)"                                           # pone oc en el PATH de esta terminal
oc login -u kubeadmin https://api.crc.testing:6443             # pide la contrasena
oc get clusteroperators                                        # todo AVAILABLE True antes de seguir
oc get nodes
```

La consola web: <https://console-openshift-console.apps-crc.testing> (el navegador avisa del certificado: es
el de fabrica de crc; *El certificado*, abajo).

## 2. Preparar Ansible

En la maquina desde la que lances el playbook (lo mas simple: la misma), con este repositorio clonado:

```bash
cd deploy/ansible
python3 -m venv ~/.venv/mto && . ~/.venv/mto/bin/activate
pip install -r requirements.txt
```

Las colecciones. `kubernetes.core` esta en Galaxy; `redhat.openshift`, que es la que pide el token de la API,
es de Automation Hub y pide su propio token de console.redhat.com (`../README.md`, *Requisitos*). Para
aprender, vale su gemela de Galaxy, `community.okd`, instalada con el nombre de la otra, que es como lo hace
el CI de este repositorio:

```bash
ansible-galaxy collection install kubernetes.core community.okd -p collections
mkdir -p collections/ansible_collections/redhat
ln -s ../community/okd collections/ansible_collections/redhat/openshift
```

## 3. El vault: los secretos

El playbook no lleva ningun secreto: los lee de un fichero cifrado que no se sube a Git.

```bash
cp vault.example.yml inventories/crc/group_vars/all/vault.yml
```

Rellena `inventories/crc/group_vars/all/vault.yml`:

- `vault_openshift_username: kubeadmin` y `vault_openshift_password`: la de `crc console --credentials`.
- Todo lo demas **te lo inventas**: aqui no hay nada que proteger, pero tienen que tener su longitud (16
  caracteres; la firma de los mensajes, 32). Uno distinto cada vez:
  `openssl rand -base64 32 | tr -d '/+=' | cut -c1-32`.
- `vault_files_s3`: el token de un bucket de pruebas de Cloudflare R2 si quieres guardar fotos (y su endpoint
  y su bucket en `gitops/values/crc/files.yaml` de tu rama: `env.S3_ENDPOINT` y `env.MTO_FILES_BUCKET`); si
  no, dos valores inventados: `mto-files` arranca igual y subir una foto falla. En el tamano mini no se
  despliega.
- `vault_smtp_*`, vacios (no hay correo). `vault_ghcr_*` y `vault_git_token`, vacios si las imagenes y los
  repositorios son publicos; si no, un token de GitHub con `read:packages` y otro con lectura de los
  repositorios (con el segundo, Argo CD y el Job del realm leen de GitHub).

Y cifralo, que es como se hace en un entorno de verdad (te pide una contrasena, la del vault):

```bash
ansible-vault encrypt inventories/crc/group_vars/all/vault.yml
```

## 4. Lanzar el playbook

Antes, mira `inventories/crc/group_vars/all/main.yml`: el tamano (`argocd_value_files`) y la rama que va a
seguir Argo CD (`argocd_target_revision`, `master`).

```bash
ansible-playbook -i inventories/crc site.yml --ask-vault-pass
```

Tarda entre 10 y 30 minutos, casi todo esperando a que OLM instale cada operador. Lo que hace, en orden
(`../README.md`, *Lo que hace Ansible*):

1. Comprueba el inventario y pide un token de la API con `kubeadmin`.
2. `operators`: se suscribe a OpenShift GitOps, CloudNativePG y RabbitMQ Cluster Operator (sin ODF ni
   cert-manager: aqui no hacen falta) y espera a cada uno.
3. `projects`: crea el proyecto `mto-crc` con su cuota, deja en el la CA del router (`mto-ingress-ca`) e
   instala en el el operador de Keycloak (RHBK).
4. `secrets`: crea los Secret del vault.
5. `argocd`: crea la Application raiz `mto-crc`. Desde aqui, todo lo hace Argo CD.

Se puede repetir entero cuantas veces haga falta, o por partes: `--tags secrets`, `--tags argocd`...

## 5. Ver a Argo CD desplegar

Argo CD despliega una Application por pieza, por ondas: no empieza una hasta que la anterior esta sana
(`../README.md`, *Lo que despliega Argo CD*). La primera vez, entre 15 y 40 minutos: hay que bajar todas las
imagenes.

```bash
oc -n openshift-gitops get applications -w            # SYNC STATUS y HEALTH STATUS de cada una
oc -n mto-crc get pods -w                             # los pods, segun llegan
oc -n mto-crc get clusters,databases,rabbitmqclusters,keycloaks    # lo que crean los operadores
oc -n mto-crc get routes                              # las URLs
oc -n mto-crc get events --sort-by=.lastTimestamp | tail -20       # cuando algo no arranca
oc -n mto-crc logs job/mto-realm-import --all-containers           # el realm
```

La consola de Argo CD esta en `oc -n openshift-gitops get route openshift-gitops-server -o jsonpath='{.spec.host}'`:
se entra con «Log in via OpenShift» como `kubeadmin` o, si no te deja ver nada, con el usuario `admin` y la
contrasena de `oc -n openshift-gitops extract secret/openshift-gitops-cluster --to=-`. Ahi se ve el arbol de
cada Application, que le falta y por que.

Tambien en la consola de OpenShift, como `kubeadmin`: *Operators > Installed Operators* (lo que instalo OLM),
*Workloads > Pods* y *Networking > Routes* en el proyecto `mto-crc`.

Si una Application se queda en `Degraded` o `OutOfSync`, su mensaje dice que recurso y por que:
`oc -n openshift-gitops get application mto-crc-infra -o jsonpath='{.status.conditions}'`.

## 6. Entrar

Cuando `mto-crc-frontend` (y, en el tamano entero, `mto-crc-backoffice`) esta `Healthy`:

| | |
|---|---|
| SPA | <https://mto.apps-crc.testing> |
| Backoffice (tamano entero) | <https://mto-backoffice.apps-crc.testing> |
| API (`mto-gateway`) | <https://mto-api.apps-crc.testing> |
| Keycloak | <https://mto-auth.apps-crc.testing> |
| gRPC de `mto-field` (tamano entero) | `mto-field.apps-crc.testing:443`, con TLS (`../README.md`, *Varias replicas*) |

**El realm no trae usuarios** (se monta sin los de desarrollo, como en staging). Crea uno con todos los
perfiles:

```bash
deploy/crc/user.sh                  # local.admin, con una contrasena que genera y dice
deploy/crc/user.sh ana secreto123   # o el que quieras
```

La consola de administracion de Keycloak: usuario `admin` y la contrasena que pusiste en el vault
(`vault_keycloak_admin_password`).

### El certificado

Las Routes van por https con el certificado de fabrica del router de crc, que firma una CA que solo existe en
tu cluster. El navegador no la conoce, y **la SPA llama a Keycloak por detras**: si solo aceptas el aviso en
`mto.apps-crc.testing`, el login se queda en blanco. Dos maneras:

- Abrir una vez cada host y aceptar el aviso: primero <https://mto-auth.apps-crc.testing>, luego la SPA (y el
  backoffice y la API, si los usas).
- O confiar en la CA en el navegador o en el sistema, que es lo limpio:

  ```bash
  oc -n openshift-config-managed get configmap default-ingress-cert -o jsonpath='{.data.ca-bundle\.crt}' > crc-ingress-ca.crt
  ```

  e importar `crc-ingress-ca.crt` como autoridad de confianza. Cambia si borras el cluster (`crc delete`).

Los servicios tienen el mismo problema (validan cada token contra Keycloak por su URL publica) y lo resuelven
solos: montan esa CA (`trustedCa` en `gitops/values/crc/common.yaml`).

### Entrar desde otro ordenador

crc publica los puertos 80 y 443 de la maquina en todas sus interfaces, asi que desde otro ordenador de tu
red (un Windows Home, por ejemplo) basta con que los nombres apunten a ella. En su fichero de hosts
(`C:\Windows\System32\drivers\etc\hosts`, como administrador), con la IP de la maquina de crc:

```
192.168.1.50  mto.apps-crc.testing mto-auth.apps-crc.testing mto-backoffice.apps-crc.testing mto-api.apps-crc.testing
192.168.1.50  console-openshift-console.apps-crc.testing oauth-openshift.apps-crc.testing openshift-gitops-server-openshift-gitops.apps-crc.testing
```

Si la maquina de crc tiene cortafuegos, hay que abrirle `http` y `https`. La API (6443) solo escucha en la
propia maquina: `oc` y el playbook, desde ella (o con el reenvio que explica la documentacion de crc,
*Setting up CRC on a remote server*). Solo en tu red local: es un cluster con contrasenas inventadas.

## Parar, arrancar y borrar

```bash
crc stop       # apaga la maquina virtual; lo desplegado y sus datos se quedan
crc start      # vuelve a arrancar: todo sube solo, en unos minutos
crc status
crc delete     # borra el cluster entero. Despues: crc start y otra vez desde el paso 1
crc cleanup    # deshace lo que hizo crc setup en la maquina
```

Para quitar solo MTO y volver a empezar sin borrar el cluster, en este orden:

```bash
# 1. La Application raiz. En crc lleva el finalizer de Argo CD (argocd_root_cascade_delete del inventario), asi
#    que Argo CD borra antes sus hijas, y cada hija, lo que desplego. Tarda: espera a que no quede ninguna.
oc -n openshift-gitops delete application mto-crc
oc -n openshift-gitops get applications -l mto.alejandro.com/environment=crc     # hasta que no salga nada

# 2. Lo que Argo CD no borra a proposito (las bases, el broker y el PVC llevan Delete=false), el operador de
#    Keycloak, los secretos y la cuota: el proyecto entero, con sus PVC.
oc delete project mto-crc

# 3. Los volumenes, si se han quedado (abajo).
oc get pv | grep mto-crc
```

- Si en el paso 1 quedan hijas (una raiz creada antes de tener el finalizer, o que alguien borro con
  `--cascade=orphan`), se borran por su etiqueta, siempre **despues** de la raiz, que si no las vuelve a crear:
  `oc -n openshift-gitops delete applications -l mto.alejandro.com/environment=crc`.
- No borres el proyecto antes de que terminen las Applications: se quedarian esperando a borrar recursos de un
  proyecto que ya no existe. Si pasa, `oc -n openshift-gitops patch application <nombre> --type merge -p '{"metadata":{"finalizers":null}}'`.
- El StorageClass de crc esta definido con `reclaimPolicy: Retain` en el repositorio con el que se construye
  crc (`crc-org/snc`); aqui no se ha visto en un cluster. Compruebalo con `oc get storageclass`: si dice `Retain`,
  tras borrar el proyecto quedan sus `PersistentVolume` en `Released`, con los datos, y se borran a mano
  (`oc delete pv <nombre>`); si dice `Delete`, se van con sus PVC.
- En staging y prod la raiz **no** lleva ese finalizer: borrarla por descuido no se lleva nada.

## Probar un cambio

Argo CD lee de GitHub, no de tu disco. Para probar un cambio en un chart o en un value:

1. Subelo a una rama.
2. `argocd_target_revision: <tu-rama>` en el inventario y `ansible-playbook ... --tags argocd`.
3. Argo CD lo ve en unos minutos, o al momento con *Refresh* en su consola.

**El realm va aparte.** El Job del realm no clona la rama de Argo CD sino `git.revision` del chart `mto-realm`
(`master`, la misma para los diez repositorios): un cambio de realm en tu rama (una parcial, un script de
`mto-platform`) no se aplica aunque Argo CD siga esa rama. Para probarlo, `git: {revision: <tu-rama>}` en un
`gitops/values/crc/realm.yaml` de esa rama, y la rama tiene que existir **en los diez repositorios**.

Antes de subirlo, lo mismo que el CI: `deploy/gitops/scripts/render.sh crc /tmp/render-crc` renderiza lo que
va a aplicar Argo CD (`../README.md`, *Comprobar sin cluster*).

## Que aprendes aqui

- **Proyectos, cuotas y `LimitRange`**: que es un proyecto frente a un namespace, y que pasa cuando un pod no
  cabe en la cuota (`oc describe quota -n mto-crc`).
- **SCC**: los pods corren con un UID al azar del rango del proyecto y sin privilegios (`restricted-v2`);
  `oc get pod <pod> -o yaml | grep -A3 'openshift.io/scc'` y `oc exec <pod> -- id`.
- **OLM**: `Subscription`, `InstallPlan`, `ClusterServiceVersion` y `OperatorGroup`, que es como llega un
  operador (`oc get subscriptions,csv -A`), y la diferencia entre uno para todo el cluster y uno de un
  proyecto (RHBK).
- **Operadores**: un recurso (`Cluster`, `RabbitmqCluster`, `Keycloak`) del que salen StatefulSets, Services y
  Secrets que nadie escribio.
- **Routes**: `edge` (el router termina el TLS) y `passthrough` (el de `mto-field`), y el certificado del
  router.
- **Certificados de servicio**: la anotacion que le da a `mto-field` su certificado
  (`oc -n mto-crc get secret mto-field-tls`).
- **Argo CD**: la App of Apps, las ondas, la salud de cada recurso, que hace `selfHeal` (borra un Deployment
  y mira) y que significa `OutOfSync`.
- **Ansible contra la API**: un playbook idempotente, el vault y las etiquetas.
- El pull secret global, los catalogos (`oc get catalogsources -n openshift-marketplace`) y la consola.

## Que no prueba

- **Varias replicas y varios nodos**: aqui hay una de cada cosa en un nodo. Ni reparto, ni caida de un nodo,
  ni colas quorum con tres miembros, ni failover de PostgreSQL, ni HPA, ni PDB, ni la afinidad por cookie del
  backoffice entre replicas, ni el bus de replicas de `mto-field` entre pods.
- **La monitorizacion**: crc la trae apagada y los values de crc no ponen ServiceMonitor. Encenderla
  (`crc config set enable-cluster-monitoring true` antes de `crc start`; pide 14 GiB para el cluster y no se
  puede volver a apagar sin borrarlo) y poner `projects_enable_user_workload_monitoring: true` y
  `serviceMonitor.enabled` es otro ejercicio, para la maquina de 32 GB.
- **ODF y un StorageClass de verdad**: el de crc es un directorio del nodo; admite `ReadWriteMany` porque
  solo hay un nodo.
- **Certificados de verdad**: ni un comodin de una CA publica en el router ni cert-manager.
- **El correo** (no hay servidor) y **las trazas**.
- **Promover**: las guardas de produccion (etiquetas de imagen, revisiones fijadas) no se ejercitan.
- `redhat.openshift` de Automation Hub, si usas `community.okd` en su lugar.

## Lo que queda por probar

Nada de esto ha corrido contra un OpenShift. Por orden de probabilidad de que falle la primera vez:

1. **Memoria en 16 GB.** Las cifras de OpenShift y de Argo CD son estimaciones. Sintomas: pods `Pending` o
   `Evicted`, la API lenta, `crc status` degradado. Salida: quitar un servicio mas, o darle mas memoria.
2. **CPU con 4 hilos** (*CPU*, arriba): lo que piden OpenShift y Argo CD esta estimado. Sintoma: pods
   `Pending` con `Insufficient cpu`. Salida: `crc config set cpus 6` (o mas) y `crc stop && crc start`.
3. **Los nombres de los paquetes y los canales de OLM** (`roles/operators/defaults/main.yml` y
   `projects_rhbk_channel`): `cloudnative-pg`/`stable-v1` y `rabbitmq-cluster-operator`/`stable` en
   `community-operators`, `openshift-gitops-operator`/`latest` y `rhbk-operator`/`stable-v26` en
   `redhat-operators`. Si uno no existe en el catalogo de tu version, su tarea «Esperar a que OLM resuelva»
   agota los reintentos: `oc get packagemanifests -n openshift-marketplace | grep -i <nombre>` y
   `oc describe packagemanifest <nombre> -n openshift-marketplace` dicen el canal bueno.
4. **El login del playbook con `kubeadmin`** a traves de `community.okd` (el modulo `openshift_auth`) con el
   certificado de crc.
5. **Que los pods lleguen a Keycloak por su Route** (`https://mto-auth.apps-crc.testing` desde dentro del
   cluster) y confien en su CA: el almacen de confianza esta probado con una CA de pruebas, no con la de crc.
   Sintoma: un servicio que no arranca o responde 401 a todo, con `PKIX path building failed` o
   `UnknownHostException` en su log.
6. **RHBK frente al Keycloak de upstream**: el recurso `Keycloak` del chart se probo con el operador de
   upstream 26.1 (`hostname`, `bootstrapAdmin`, `proxy`, `db`). Y `deploy/crc/user.sh`, que usa `kcadm` y
   `bash` dentro de su pod.
7. **RabbitMQ en OpenShift**: el `override` que le quita al pod su UID fijo solo se ha renderizado; y que
   Argo CD no lo vea siempre `OutOfSync`.
8. **La salud que Argo CD da a los recursos de los operadores** (que espere a `Cluster`, `RabbitmqCluster` y
   `Keycloak` antes de pasar de onda) y que los permisos del `ClusterRole` `mto-argocd-resources` le basten.
9. **El Job del realm en OpenShift** (UID al azar, `git clone`, la imagen `ubi9/python-312`): corrio en kind
   con otra imagen.
10. **La cuota** (`projects_quota` del inventario): si se queda corta, los pods no se crean y el evento lo dice
   (`exceeded quota`).
11. **El serving cert y la Route `passthrough` de `mto-field`**, y gRPC a traves del router.
12. **Redis de Red Hat** (`registry.redhat.io/rhel9/redis-7`): arranca con `redis-server` por linea de
    comandos; en kind se probo la imagen de Docker Hub.
