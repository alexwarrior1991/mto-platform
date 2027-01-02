#!/usr/bin/env python3
"""Comprueba que las piezas del realm 'mto' repartidas por los once repositorios encajan.

Los ficheros de keycloak/ no los compila nadie: un error en ellos no se descubre hasta que alguien
levanta el stack o, peor, hasta que se importa en un entorno. Y desde que el realm se ensambla a
partir de un fichero base mas una importacion parcial por servicio, hay una forma nueva de
romperlo: que una parcial nombre algo que todavia no existe cuando le toca aplicarse.

Sustituye a RealmDefinitionsTest, que vivia en mto-configuration y solo veia los ficheros de ese
repositorio. Solo libreria estandar: este es un repositorio de composes y no se le mete Maven.

Uso:
    python3 scripts/check_realm_consistency.py [--repos DIR]

DIR es el directorio que contiene los once repositorios como hermanos (por defecto, el padre de
este repositorio).
"""

import argparse
import json
import sys
from pathlib import Path

# Los clientes de API del dominio. mto-frontend tiene que poder emitir tokens dirigidos a todos.
CLIENTES_API = (
    "mto-configuration-api",
    "mto-stock-api",
    "mto-gateway-api",
    "mto-maintenance-api",
    "mto-users-api",
    "mto-notification-api",
    "mto-field-api",
    "mto-resources-api",
    "mto-production-api",
    "mto-files-api",
)

# Los eventos de acceso que mto-notification necesita leer del realm. Sin LOGIN y LOGIN_ERROR no
# hay registro de accesos ni deteccion de rachas de fallos; sin LOGOUT, la mitad de la sesion.
TIPOS_DE_EVENTO_IMPRESCINDIBLES = {"LOGIN", "LOGIN_ERROR", "LOGOUT"}

# Ruido de maquina que no se activa: cada client_credentials de una cuenta de servicio, cada
# refresco y cada introspeccion generarian un evento que el lector tendria que descartar, y
# llenarian la tabla de eventos de Keycloak antes de que caducasen los que importan.
TIPOS_DE_EVENTO_RUIDOSOS = {"CLIENT_LOGIN", "CODE_TO_TOKEN", "REFRESH_TOKEN", "INTROSPECT_TOKEN", "USER_INFO_REQUEST"}

# El SMTP del realm local: Mailpit, el buzon del compose. Solo en local: en lo que se despliega el
# correo se configura en la consola, con sus credenciales, y el fichero base no lleva ninguna.
SMTP_LOCAL = {
    "host": "mailpit",
    "port": "1025",
    "from": "keycloak@mto.local",
    "fromDisplayName": "MTO (local)",
    "auth": "false",
    "ssl": "false",
    "starttls": "false",
}

# Lo unico en lo que el realm local puede apartarse del base. Cualquier otra diferencia significa
# que alguien toco uno y no el otro, y el stack local estaria probando algo distinto de lo que se
# despliega.
DELTAS_LOCALES_PERMITIDOS = {
    # En local no hay TLS delante y auth.mto.local no es loopback, asi que 'external' cerraria el
    # acceso.
    "sslRequired": ("external", "none"),
    "displayName": ("MTO", "MTO (local)"),
    # El correo de acciones de Keycloak (contrasena temporal, verificar email) y los avisos
    # urgentes de mto-notification acaban en Mailpit; nada sale del entorno local.
    "smtpServer": (None, SMTP_LOCAL),
}

# Lo mismo, pero DENTRO de un cliente: {(clientId, campo): (valor en el base, valor en el local)}.
DELTAS_DE_CLIENTE_PERMITIDOS = {
    # El realm esta pensado para Authorization Code con PKCE y un frontal en localhost:4200. En
    # local ese frontal no siempre existe, y probar la API a mano o cargar un maestro con curl
    # necesita pedir un token con usuario y contrasena. Sin esto, Keycloak responde
    # 'unauthorized_client' y no hay forma de conseguir un token sin levantar el navegador.
    #
    # Se abre SOLO aqui, y a proposito: el password grant manda la contrasena del usuario al
    # cliente, que es justo lo que Authorization Code existe para evitar. En un entorno desplegado
    # se queda cerrado.
    ("mto-frontend", "directAccessGrantsEnabled"): (False, True),
}


class Problemas:
    """Acumula los fallos para poder informarlos todos de una vez."""

    def __init__(self):
        self.mensajes = []

    def error(self, comprobacion, detalle):
        self.mensajes.append((comprobacion, detalle))

    def informe(self):
        for comprobacion, detalle in self.mensajes:
            print(f"\n[FALLO] {comprobacion}\n{detalle}", file=sys.stderr)
        return 1 if self.mensajes else 0


def leer(ruta):
    if not ruta.is_file():
        raise SystemExit(
            f"No se encuentra {ruta}.\n"
            "Los once repositorios tienen que estar como hermanos en el mismo directorio; "
            "usese --repos para indicar otro."
        )
    with ruta.open(encoding="utf-8") as f:
        return json.load(f)


def clientes_de(doc):
    return {c["clientId"]: c for c in doc.get("clients", [])}


def roles_de_cliente(doc):
    """{clientId: {nombre de rol}} a partir de roles.client."""
    return {
        cliente: {r["name"] for r in roles}
        for cliente, roles in doc.get("roles", {}).get("client", {}).items()
    }


def perfiles_de(doc):
    """{nombre de perfil: {cliente: [roles]}} a partir de roles.realm."""
    return {
        p["name"]: p.get("composites", {}).get("client", {})
        for p in doc.get("roles", {}).get("realm", [])
    }


def audiencias_de(cliente):
    """Los clientes a los que un cliente emite audiencia mediante audience mapper."""
    return {
        m.get("config", {}).get("included.client.audience")
        for m in cliente.get("protocolMappers", [])
        if m.get("protocolMapper") == "oidc-audience-mapper"
    }


# --- Las comprobaciones -------------------------------------------------------------------------


def ningun_compuesto_nombra_un_cliente_que_aun_no_existe(orden, problemas):
    """Un compuesto solo puede nombrar roles de clientes que YA esten en el realm.

    Keycloak resuelve los roles de cliente de un compuesto contra el realm que esta importando; si
    el cliente no esta, aborta con "App doesn't exist in role definitions" y no aplica nada. Como
    el realm se ensambla en varios pasos, lo que vale no es "definido en este fichero" sino
    "definido en este fichero o en uno anterior": es exactamente el orden de apply-partials.sh, y
    es la razon por la que mto-ops-cross-service.json va detras de las tres parciales de servicio.

    Lo mismo vale para los ROLES que nombra: un compuesto que agrupe 'mto-stock-api.stock-read'
    necesita que ese rol exista, no solo el cliente.

    Los audience mapper quedan fuera a proposito: su destino se resuelve al emitir el token, no al
    importar, asi que si pueden nombrar un cliente que aun no existe.
    """
    disponibles = {}
    for nombre, doc in orden:
        propios = roles_de_cliente(doc)
        for cliente in clientes_de(doc):
            propios.setdefault(cliente, set())

        for perfil, por_cliente in perfiles_de(doc).items():
            for cliente, roles in por_cliente.items():
                conocidos = disponibles.get(cliente)
                if conocidos is None and cliente not in propios:
                    problemas.error(
                        "un compuesto nombra un cliente que todavia no existe",
                        f"  {nombre}: el perfil '{perfil}' agrupa roles de '{cliente}', que ni\n"
                        f"  define ese fichero ni ha creado ningun paso anterior.\n"
                        f"  Keycloak aborta con \"App doesn't exist in role definitions\" y no aplica\n"
                        f"  nada. Lo que cruza servicios va en una parcial aplicada DESPUES de las que\n"
                        f"  crean los clientes; vease el orden en keycloak/apply-partials.sh.",
                    )
                    continue

                declarados = (conocidos or set()) | propios.get(cliente, set())
                huerfanos = [r for r in roles if r not in declarados]
                if huerfanos:
                    problemas.error(
                        "un compuesto nombra un rol que no existe",
                        f"  {nombre}: el perfil '{perfil}' agrupa {huerfanos} de '{cliente}', que\n"
                        f"  ningun fichero declara hasta este punto. El rol no llega a asignarse y\n"
                        f"  quien tenga ese perfil se queda sin ese permiso.",
                    )

        for cliente, roles in propios.items():
            disponibles.setdefault(cliente, set()).update(roles)


def base_y_local_no_se_separan(base, local, problemas):
    """mto-realm-local.json es mto-realm.json con los ajustes propios del entorno local.

    Quien anada algo tocando solo uno deja el stack local probando una autorizacion distinta de la
    que se despliega, y eso no da error en ninguna parte.

    Se comparan los clientes CAMPO A CAMPO y no solo por su nombre. La version anterior miraba
    'clientes_de(base).keys() != clientes_de(local).keys()', de modo que abrir un flujo en un
    fichero y no en el otro -exactamente lo que hace el delta de mto-frontend que hay declarado-
    pasaba sin decir nada. El nombre del cliente es lo que menos se equivoca; lo que se desajusta
    son sus flags.
    """
    if clientes_de(base).keys() != clientes_de(local).keys():
        problemas.error(
            "el realm base y el local no declaran los mismos clientes",
            f"  base:  {sorted(clientes_de(base))}\n  local: {sorted(clientes_de(local))}",
        )

    for client_id, cliente_base in clientes_de(base).items():
        cliente_local = clientes_de(local).get(client_id)
        if cliente_local is None:
            continue  # ya lo dice la comprobacion de arriba
        for campo in set(cliente_base) | set(cliente_local):
            if cliente_base.get(campo) == cliente_local.get(campo):
                continue
            permitido = DELTAS_DE_CLIENTE_PERMITIDOS.get((client_id, campo))
            if permitido and (cliente_base.get(campo), cliente_local.get(campo)) == permitido:
                continue
            problemas.error(
                "un cliente del realm local se aparta del base en algo que no esta justificado",
                f"  '{client_id}.{campo}': base={cliente_base.get(campo)!r}, "
                f"local={cliente_local.get(campo)!r}\n"
                f"  Comparar los clientes solo por su nombre dejaba pasar justo esto: un flujo\n"
                f"  abierto en local y cerrado en lo que se despliega, o al reves, y el stack\n"
                f"  local probando una autorizacion distinta de la real.\n"
                f"  Si la diferencia es deliberada, anadase a DELTAS_DE_CLIENTE_PERMITIDOS con el motivo.",
            )

    if roles_de_cliente(base) != roles_de_cliente(local):
        problemas.error(
            "el realm base y el local no declaran los mismos permisos",
            f"  base:  {roles_de_cliente(base)}\n  local: {roles_de_cliente(local)}",
        )

    if perfiles_de(base) != perfiles_de(local):
        problemas.error(
            "el realm base y el local no declaran los mismos perfiles",
            f"  base:  {perfiles_de(base)}\n  local: {perfiles_de(local)}",
        )

    for clave in set(base) | set(local):
        if clave in ("clients", "roles", "users"):
            continue
        if base.get(clave) == local.get(clave):
            continue
        permitido = DELTAS_LOCALES_PERMITIDOS.get(clave)
        if permitido and (base.get(clave), local.get(clave)) == permitido:
            continue
        problemas.error(
            "el realm local se aparta del base en algo que no esta justificado",
            f"  '{clave}': base={base.get(clave)!r}, local={local.get(clave)!r}\n"
            f"  Si la diferencia es deliberada, anadase a DELTAS_LOCALES_PERMITIDOS con el motivo.",
        )


def el_base_no_trae_usuarios_ni_secretos(base, problemas):
    """mto-realm.json es la definicion que se lleva a un entorno desplegado."""
    if "users" in base:
        problemas.error(
            "el realm base ha ganado usuarios",
            "  mto-realm.json es lo que se lleva a un entorno desplegado y no debe traer ninguno.\n"
            "  Los de desarrollo los aporta cada servicio en su mto-<servicio>-dev.json.",
        )

    for cliente in base.get("clients", []):
        if "secret" in cliente:
            problemas.error(
                "el realm base trae un secreto de cliente",
                f"  El cliente '{cliente['clientId']}' de mto-realm.json trae un secreto. Los de un\n"
                f"  entorno desplegado los genera Keycloak al importar y se leen de su consola;\n"
                f"  versionar uno lo publica en el repositorio.",
            )


def los_eventos_del_realm_estan_activados(base, problemas):
    """mto-notification lee los accesos y las mutaciones del realm por la Admin API de Keycloak.

    Los eventos vienen apagados de fabrica y, apagados, la API responde una lista vacia: el
    registro de accesos se quedaria sin nada y ninguna pieza fallaria. Se exige lo que el lector
    necesita (eventos de acceso y de administracion activados, con caducidad, con los tipos
    imprescindibles y sin los ruidosos) en mto-realm.json; el local lo lleva igual porque la
    comparacion de arriba no admite diferencias en estas claves.

    'adminEventsDetailsEnabled' va a true a proposito: la representacion de un evento de
    administracion es lo que dice QUE cambio (los nombres de los roles de un role-mapping, por
    ejemplo), y Keycloak la pasa por StripSecretsUtils antes de guardarla, asi que nunca lleva
    una credencial. La caducidad de esos eventos no esta en events/config sino en el atributo de
    realm adminEventsExpiration.
    """
    for clave in ("eventsEnabled", "adminEventsEnabled", "adminEventsDetailsEnabled"):
        if base.get(clave) is not True:
            problemas.error(
                "los eventos del realm no estan activados",
                f"  mto-realm.json tiene '{clave}': {base.get(clave)!r}. Sin el, mto-notification lee\n"
                f"  una lista vacia y nada avisa.",
            )

    caducidad = base.get("eventsExpiration")
    if not isinstance(caducidad, int) or caducidad <= 0:
        problemas.error(
            "los eventos de acceso no caducan",
            f"  mto-realm.json tiene 'eventsExpiration': {caducidad!r}. Sin caducidad la tabla de\n"
            f"  eventos de Keycloak crece sin limite; mto-notification es el archivo, no Keycloak.",
        )
    caducidad_admin = (base.get("attributes") or {}).get("adminEventsExpiration")
    if not (isinstance(caducidad_admin, str) and caducidad_admin.isdigit() and int(caducidad_admin) > 0):
        problemas.error(
            "los eventos de administracion no caducan",
            f"  mto-realm.json tiene 'attributes.adminEventsExpiration': {caducidad_admin!r}.\n"
            f"  Es un atributo de realm (texto con segundos), no una clave de events/config.",
        )

    tipos = base.get("enabledEventTypes")
    if not isinstance(tipos, list) or not tipos:
        problemas.error(
            "el realm no declara que eventos de acceso registra",
            "  Sin 'enabledEventTypes' Keycloak registra TODOS los tipos, incluidos los de maquina\n"
            "  (CLIENT_LOGIN, REFRESH_TOKEN...), que son la mayoria y no dicen nada de una persona.",
        )
        return
    faltan = sorted(TIPOS_DE_EVENTO_IMPRESCINDIBLES - set(tipos))
    if faltan:
        problemas.error(
            "faltan tipos de evento que mto-notification necesita",
            f"  'enabledEventTypes' no incluye {faltan}.",
        )
    ruidosos = sorted(TIPOS_DE_EVENTO_RUIDOSOS & set(tipos))
    if ruidosos:
        problemas.error(
            "el realm registra eventos de maquina",
            f"  'enabledEventTypes' incluye {ruidosos}: un evento por cada token de una cuenta de\n"
            f"  servicio o cada refresco, que el lector descarta y que llenan la tabla de Keycloak.",
        )


def el_base_no_abre_el_password_grant(base, problemas):
    """En lo que se despliega, ningun cliente pide la contrasena del usuario.

    El realm local SI lo abre para mto-frontend, y esta declarado en DELTAS_DE_CLIENTE_PERMITIDOS.
    Pero ese delta se cumple comparando los dos ficheros, y dos ficheros coinciden igual de bien
    con el flujo abierto en LOS DOS: la comparacion de arriba se quedaria muda justo en el caso
    peor. De ahi esta comprobacion aparte, que mira el base y no lo compara con nada.

    Con el password grant, la contrasena del usuario viaja hasta el cliente, que es exactamente lo
    que Authorization Code con PKCE existe para evitar.
    """
    for cliente in base.get("clients", []):
        if cliente.get("directAccessGrantsEnabled"):
            problemas.error(
                "el realm base abre el password grant",
                f"  El cliente '{cliente['clientId']}' de mto-realm.json trae\n"
                f"  directAccessGrantsEnabled: true. Ese flujo manda la contrasena del usuario al\n"
                f"  cliente y solo esta justificado en local, donde no hay frontal para el flujo\n"
                f"  de codigo. mto-realm.json es lo que se lleva a un entorno desplegado.",
            )


def todo_cliente_de_login_emite_audiencia_para_los_api(base, orden, problemas):
    """Sin el mapper, un token de una aplicacion puede llegar a un servicio sin su clientId en 'aud'.

    No es lo unico que pone la audiencia -el mapper 'audience resolve' del scope 'roles' ya anade
    todo cliente en el que el usuario tenga algun rol-, pero el explicito es la garantia: el
    resolutor se cae si se acota el scope del token o el full scope del cliente.

    Vale para todo cliente con el que entra una persona (standardFlowEnabled): mto-frontend y
    mto-mobile, que viven en el base, y los que declare una parcial, como mto-backoffice. Los resource server y las
    cuentas de servicio no entran aqui: no inician el flujo de codigo.
    """
    frontal = clientes_de(base).get("mto-frontend")
    if frontal is None:
        problemas.error(
            "el realm base no define mto-frontend",
            "  Es el cliente del navegador y lo unico comun a los servicios que vive en el base.",
        )
        return

    # mto-frontend y, con el, cualquier otro cliente de login del base (mto-mobile, la app Android).
    de_login = [("mto-realm.json", frontal)]
    for cliente in clientes_de(base).values():
        if cliente.get("standardFlowEnabled") and cliente["clientId"] != "mto-frontend":
            de_login.append(("mto-realm.json", cliente))
    for nombre, doc in orden:
        for cliente in clientes_de(doc).values():
            if cliente.get("standardFlowEnabled") and cliente["clientId"] != "mto-frontend":
                de_login.append((nombre, cliente))

    for nombre, cliente in de_login:
        faltan = [c for c in CLIENTES_API if c not in audiencias_de(cliente)]
        if faltan:
            problemas.error(
                f"{cliente['clientId']} no emite audiencia para todos los API",
                f"  En {nombre} faltan los audience mapper hacia: {faltan}\n"
                f"  Un token de esa aplicacion llegaria a ese servicio sin su clientId en 'aud', y la\n"
                f"  falta de permisos se veria como un 401 'invalid token' en vez de un 403.",
            )


def ningun_cliente_se_declara_dos_veces_distinto(orden, problemas):
    """El mismo clientId en dos ficheros con contenido distinto: gana el ultimo, en silencio."""
    vistos = {}
    for nombre, doc in orden:
        for client_id, cliente in clientes_de(doc).items():
            # Un fichero de desarrollo puede reabrir un cliente solo para ponerle el secreto local.
            if set(cliente) <= {"clientId", "secret"}:
                continue
            anterior = vistos.get(client_id)
            if anterior and anterior[1] != cliente:
                problemas.error(
                    "un cliente se declara dos veces con contenido distinto",
                    f"  '{client_id}' esta en {anterior[0]} y en {nombre}, y no coinciden.\n"
                    f"  Al aplicarse con OVERWRITE gana el ultimo y el otro deja de valer, sin aviso.",
                )
            vistos.setdefault(client_id, (nombre, cliente))


def el_perfil_de_explotacion_cubre_los_tres(orden, cruzado, problemas):
    """mto-ops solo lo define mto-ops-cross-service.json, y tiene que cubrir a todos los servicios.

    Los permisos son roles de CLIENTE y cada aplicacion lee los del suyo: 'ops-metrics' existe una
    vez por servicio. Un mto-ops al que le falte uno recibe un 403 en el Actuator de ese
    servicio. Ademas una parcial reescribe el rol entero, asi que este fichero tiene que repetir
    todo lo que el perfil debe tener: lo que no este aqui, no esta.
    """
    perfil = perfiles_de(cruzado).get("mto-ops")
    if perfil is None:
        problemas.error(
            "mto-ops-cross-service.json no define mto-ops",
            "  Es el unico sitio donde se define el perfil de explotacion.",
        )
        return

    for nombre, doc in orden:
        for cliente, roles in roles_de_cliente(doc).items():
            for rol in ("ops-metrics", "ops-write"):
                if rol in roles and rol not in perfil.get(cliente, []):
                    problemas.error(
                        "el perfil de explotacion no cubre un servicio",
                        f"  {nombre} declara '{cliente}.{rol}', pero mto-ops no lo agrupa.\n"
                        f"  Quien tenga el perfil mto-ops recibiria un 403 en el Actuator de ese\n"
                        f"  servicio. Anadase a mto-ops-cross-service.json.",
                    )

    otros = [p for nombre, doc in orden for p in perfiles_de(doc) if p == "mto-ops"]
    if otros:
        problemas.error(
            "mto-ops se define en mas de un sitio",
            "  Una parcial reescribe el rol entero, asi que dos definiciones significan que la\n"
            "  ultima en aplicarse borra a la otra. mto-ops vive solo en mto-ops-cross-service.json.",
        )


def la_cuenta_de_metricas_llega_a_todo_api_con_metricas(orden, metricas, problemas):
    """mto-metrics-svc emite audiencia hacia todo API que declara ops-metrics, y no hace nada mas.

    Prometheus raspa las metricas de cada servicio (/actuator/prometheus; /q/metrics en mto-files) con un
    token de esa cuenta, y casi todos validan que su clientId este en 'aud': un API nuevo con metricas y sin su audience
    mapper aqui se quedaria sin raspar, con un 401 en el ServiceMonitor que nadie mira. Y es una cuenta
    de servicio, no un cliente de login: si abriera el flujo de codigo, cualquiera podria entrar con ella.
    """
    cuenta = clientes_de(metricas).get("mto-metrics-svc")
    if cuenta is None:
        problemas.error(
            "mto-metrics-cross-service.json no define mto-metrics-svc",
            "  Es la cuenta con la que los ServiceMonitor piden el token de las metricas.",
        )
        return
    con_metricas = sorted({cliente for _, doc in orden for cliente, roles in roles_de_cliente(doc).items()
                           if "ops-metrics" in roles})
    faltan = [api for api in con_metricas if api not in audiencias_de(cuenta)]
    if faltan:
        problemas.error(
            "la cuenta de las metricas no emite audiencia para todos los API con metricas",
            f"  Faltan los audience mapper hacia: {faltan}\n"
            f"  El ServiceMonitor de ese servicio recibiria un 401: anadase a mto-metrics-cross-service.json\n"
            f"  y su ops-metrics a apply-partials.sh y a ROLES_DE_SERVICIO de check_applied_realm.py.",
        )
    abiertos = [c for c in ("standardFlowEnabled", "implicitFlowEnabled", "directAccessGrantsEnabled") if cuenta.get(c)]
    if not cuenta.get("serviceAccountsEnabled") or abiertos or cuenta.get("publicClient"):
        problemas.error(
            "mto-metrics-svc no es solo una cuenta de servicio confidencial",
            f"  Tiene que ser confidencial, con serviceAccountsEnabled y sin flujos de persona; abre: {abiertos}.",
        )


# Los roles de realm que Keycloak crea con el realm: un usuario puede llevarlos sin que ningun
# fichero los declare.
ROLES_DE_REALM_DE_FABRICA = {"offline_access", "uma_authorization", "default-roles-mto"}


def los_perfiles_de_puesto_son_planos(puestos, problemas):
    """mto-positions-cross-service.json solo trae perfiles de puesto, y cada uno nombra sus permisos.

    Un puesto (operario, jefe de equipo, supervisor...) dice que puede hacer una persona en cada
    servicio, y se revisa aqui, en un solo fichero. Si anidara el perfil de un servicio
    (mto-maintenance-technician, por ejemplo), cualquier permiso que ese perfil ganara manana lo
    ganaria tambien el puesto sin que nadie lo viera en este fichero. Por eso cada puesto lista los
    roles de cliente uno a uno y no lleva compuestos de realm, y todos se llaman mto-position-*.
    """
    for perfil in puestos.get("roles", {}).get("realm", []):
        nombre = perfil.get("name", "")
        if not nombre.startswith("mto-position-"):
            problemas.error(
                "un perfil del fichero de puestos no es de puesto",
                f"  mto-positions-cross-service.json define '{nombre}'. Ahi solo van los mto-position-*;\n"
                f"  un perfil de un servicio vive en la parcial de ese servicio.",
            )
        anidados = (perfil.get("composites") or {}).get("realm")
        if anidados:
            problemas.error(
                "un perfil de puesto anida otros perfiles",
                f"  '{nombre}' agrupa los roles de realm {anidados}. Lo que esos perfiles ganen despues\n"
                f"  lo ganaria tambien el puesto sin pasar por este fichero: listense sus roles de cliente.",
            )
        if not perfil.get("description"):
            problemas.error(
                "un perfil de puesto no dice que es",
                f"  '{nombre}' no lleva descripcion. Es lo que se lee en la consola al asignarlo.",
            )


def ningun_usuario_lleva_un_perfil_que_aun_no_existe(orden, problemas):
    """Un usuario solo puede llevar perfiles que YA esten en el realm cuando se importa.

    Keycloak no lo resuelve despues: al importar un usuario con un rol de realm que no existe, crea
    un rol vacio con ese nombre en vez de fallar, y la persona entra sin ningun permiso sin que nada
    lo diga. Los usuarios de puesto de mto-resources-dev.json llevan perfiles de
    mto-positions-cross-service.json, que por eso va antes que los ficheros de desarrollo.
    """
    disponibles = set(ROLES_DE_REALM_DE_FABRICA)
    for nombre, doc in orden:
        disponibles.update(perfiles_de(doc))
        for usuario in doc.get("users", []) or []:
            faltan = [r for r in usuario.get("realmRoles", []) or [] if r not in disponibles]
            if faltan:
                problemas.error(
                    "un usuario lleva un perfil que todavia no existe",
                    f"  {nombre}: '{usuario.get('username')}' lleva {faltan}, que ningun fichero\n"
                    f"  anterior define. Keycloak crearia un rol vacio con ese nombre y la persona\n"
                    f"  entraria sin permisos. El fichero que lo define va antes; vease el orden en\n"
                    f"  keycloak/apply-partials.sh.",
                )


def grupos_de(doc):
    """Las rutas de los grupos que declara un fichero, con sus subgrupos ("/A", "/equipos/A")."""
    rutas = set()

    def recorre(grupos, padre):
        for grupo in grupos or []:
            ruta = grupo.get("path") or f"{padre}/{grupo['name']}"
            rutas.add(ruta)
            recorre(grupo.get("subGroups"), ruta)

    recorre(doc.get("groups"), "")
    return rutas


def ningun_usuario_entra_en_un_grupo_que_aun_no_existe(orden, problemas):
    """Un usuario solo puede entrar en grupos que YA esten en el realm cuando se importa.

    El grupo de equipo es lo que lee la liga de equipo de mto-field: un usuario de desarrollo con un
    grupo mal escrito, o declarado en un fichero que se aplica despues, o rompe la importacion o se
    queda sin grupo, y solo se nota cuando intenta unirse a un turno. Los usuarios de puesto de
    mto-resources-dev.json entran en A (el grupo del equipo A de mto-maintenance), que declara
    mto-field-partial-import.json, aplicado antes que los ficheros de desarrollo.
    """
    disponibles = set()
    for nombre, doc in orden:
        disponibles.update(grupos_de(doc))
        for usuario in doc.get("users", []) or []:
            faltan = [g for g in usuario.get("groups", []) or [] if g not in disponibles]
            if faltan:
                problemas.error(
                    "un usuario entra en un grupo que todavia no existe",
                    f"  {nombre}: '{usuario.get('username')}' entra en {faltan}, que ningun fichero\n"
                    f"  anterior declara. El fichero que lo declara va antes; vease el orden en\n"
                    f"  keycloak/apply-partials.sh.",
                )


# Limites de las columnas del esquema de Keycloak sobre las que escribe una importacion. No son
# una convencion nuestra: son el ancho de la columna, y pasarse aborta el arranque entero.
COLUMNAS_KEYCLOAK = {
    "description": 255,
    "name": 255,
}


def nada_se_pasa_del_ancho_de_su_columna(orden, problemas):
    """Keycloak no trunca: si un texto no cabe en su columna, la importacion revienta.

    Y no revienta suave. El servidor sale con codigo 1 durante el arranque, el 'restart' del
    compose lo relanza y queda en bucle, de modo que lo que se ve es que nadie escucha en el
    8082 —no que un JSON tenga una descripcion cuatro caracteres mas larga de la cuenta—.

    Paso de verdad: la descripcion de 'mto-frontend' llego a 259 caracteres contra una columna
    varchar(255), y con ella el entorno local entero dejo de poder levantarse.
    """
    def recorre(nodo, ruta, fichero):
        if isinstance(nodo, dict):
            for clave, valor in nodo.items():
                limite = COLUMNAS_KEYCLOAK.get(clave)
                if limite and isinstance(valor, str) and len(valor) > limite:
                    problemas.error(
                        "Un texto no cabe en su columna de Keycloak",
                        f"{fichero} -> {ruta}.{clave} tiene {len(valor)} caracteres y la columna "
                        f"admite {limite}.\n  {valor[:80]}...",
                    )
                recorre(valor, f"{ruta}.{clave}", fichero)
        elif isinstance(nodo, list):
            for i, valor in enumerate(nodo):
                recorre(valor, f"{ruta}[{i}]", fichero)

    for fichero, doc in orden:
        recorre(doc, "", fichero)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--repos",
        type=Path,
        default=Path(__file__).resolve().parent.parent.parent,
        help="Directorio que contiene los once repositorios como hermanos.",
    )
    args = parser.parse_args()

    raiz = args.repos.resolve()
    plataforma = raiz / "mto-platform" / "keycloak"

    base = leer(plataforma / "mto-realm.json")
    local = leer(plataforma / "mto-realm-local.json")
    cruzado = leer(plataforma / "mto-ops-cross-service.json")
    puestos = leer(plataforma / "mto-positions-cross-service.json")
    metricas = leer(plataforma / "mto-metrics-cross-service.json")

    # El mismo orden en el que apply-partials.sh los aplica. Si cambia alli, cambia aqui.
    orden = [
        ("mto-realm-local.json (--import-realm)", local),
        # La primera: los perfiles de los demas servicios nombran los permisos de mto-notification-api.
        ("mto-notification-partial-import.json", leer(raiz / "mto-notification" / "keycloak" / "mto-notification-partial-import.json")),
        ("mto-configuration-partial-import.json", leer(raiz / "mto-configuration" / "keycloak" / "mto-configuration-partial-import.json")),
        ("mto-stock-partial-import.json", leer(raiz / "mto-stock" / "keycloak" / "mto-stock-partial-import.json")),
        ("mto-gateway-partial-import.json", leer(raiz / "mto-gateway" / "keycloak" / "mto-gateway-partial-import.json")),
        # Antes que mantenimiento: sus perfiles nombran resources-read.
        ("mto-resources-partial-import.json", leer(raiz / "mto-resources" / "keycloak" / "mto-resources-partial-import.json")),
        ("mto-maintenance-partial-import.json", leer(raiz / "mto-maintenance" / "keycloak" / "mto-maintenance-partial-import.json")),
        ("mto-users-partial-import.json", leer(raiz / "mto-users" / "keycloak" / "mto-users-partial-import.json")),
        ("mto-field-partial-import.json", leer(raiz / "mto-field" / "keycloak" / "mto-field-partial-import.json")),
        # Sus perfiles nombran roles de configuracion, recursos, almacen y notificaciones, que ya existen.
        ("mto-production-partial-import.json", leer(raiz / "mto-production" / "keycloak" / "mto-production-partial-import.json")),
        # El servicio de ficheros: solo su cliente y su ops-metrics; no nombra nada de nadie.
        ("mto-files-partial-import.json", leer(raiz / "mto-files" / "keycloak" / "mto-files-partial-import.json")),
        ("mto-backoffice-partial-import.json", leer(raiz / "mto-backoffice" / "keycloak" / "mto-backoffice-partial-import.json")),
        ("mto-ops-cross-service.json", cruzado),
        # Nombra roles de seis API: detras de todas las parciales. Y delante de los ficheros de
        # desarrollo, porque los usuarios de puesto de mto-resources-dev.json llevan sus perfiles.
        ("mto-positions-cross-service.json", puestos),
        # La cuenta de las metricas: audiencia hacia todos los API, que ya existen.
        ("mto-metrics-cross-service.json", metricas),
        ("mto-notification-dev.json", leer(raiz / "mto-notification" / "keycloak" / "mto-notification-dev.json")),
        ("mto-configuration-dev.json", leer(raiz / "mto-configuration" / "keycloak" / "mto-configuration-dev.json")),
        ("mto-stock-dev.json", leer(raiz / "mto-stock" / "keycloak" / "mto-stock-dev.json")),
        ("mto-maintenance-dev.json", leer(raiz / "mto-maintenance" / "keycloak" / "mto-maintenance-dev.json")),
        ("mto-users-dev.json", leer(raiz / "mto-users" / "keycloak" / "mto-users-dev.json")),
        ("mto-field-dev.json", leer(raiz / "mto-field" / "keycloak" / "mto-field-dev.json")),
        ("mto-resources-dev.json", leer(raiz / "mto-resources" / "keycloak" / "mto-resources-dev.json")),
        ("mto-production-dev.json", leer(raiz / "mto-production" / "keycloak" / "mto-production-dev.json")),
        ("mto-backoffice-dev.json", leer(raiz / "mto-backoffice" / "keycloak" / "mto-backoffice-dev.json")),
    ]
    # Las parciales que crean clientes y permisos: todo lo que va ANTES del perfil cruzado.
    parciales = orden[:[nombre for nombre, _ in orden].index("mto-ops-cross-service.json")]

    problemas = Problemas()
    nada_se_pasa_del_ancho_de_su_columna(orden, problemas)
    ningun_compuesto_nombra_un_cliente_que_aun_no_existe(orden, problemas)
    base_y_local_no_se_separan(base, local, problemas)
    el_base_no_trae_usuarios_ni_secretos(base, problemas)
    el_base_no_abre_el_password_grant(base, problemas)
    los_eventos_del_realm_estan_activados(base, problemas)
    todo_cliente_de_login_emite_audiencia_para_los_api(base, orden, problemas)
    ningun_cliente_se_declara_dos_veces_distinto(orden, problemas)
    el_perfil_de_explotacion_cubre_los_tres(parciales, cruzado, problemas)
    los_perfiles_de_puesto_son_planos(puestos, problemas)
    la_cuenta_de_metricas_llega_a_todo_api_con_metricas(parciales, metricas, problemas)
    ningun_usuario_lleva_un_perfil_que_aun_no_existe(orden, problemas)
    ningun_usuario_entra_en_un_grupo_que_aun_no_existe(orden, problemas)

    codigo = problemas.informe()
    if codigo == 0:
        print(f"Realm consistente: {len(orden)} ficheros comprobados en el orden de aplicacion.")
    return codigo


if __name__ == "__main__":
    sys.exit(main())
