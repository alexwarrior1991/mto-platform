#!/usr/bin/env python3
"""Comprueba que el tema de login 'mto' (keycloak/themes/mto) llega entero a donde se usa.

El realm pide el tema (loginTheme de keycloak/mto-realm*.json), y un Keycloak que no lo tiene no falla: entra con
el suyo de siempre y deja un ERROR en el log por cada pagina de login. Nada lo veria, asi que se comprueban los dos
caminos por los que el tema llega a Keycloak:

- --kc-url URL: el Keycloak del compose, que lo monta. Pide la pagina de login del realm (el cliente mto-frontend,
  con PKCE, como la SPA) y comprueba que enlaza la hoja del tema, y que Keycloak sirve esa hoja y todo lo que pide
  (las letras, las imagenes) byte a byte como esta en el repositorio. La redireccion es la primera de mto-frontend
  en el realm local; en un realm desplegado, la de --overrides FICHERO, el mismo que lee check_applied_realm.py.
- --rendered FICHERO: el chart mto-infra renderizado (deploy/gitops/scripts/render.sh). Comprueba que el ConfigMap
  del tema trae cada fichero byte a byte (el chart los lee por un enlace simbolico, files/keycloak-theme-mto), y que
  el recurso Keycloak monta cada clave en su ruta.

Solo libreria estandar, como check_realm_consistency.py.

Uso:
    python3 scripts/check_login_theme.py --kc-url http://localhost:8082
    python3 scripts/check_login_theme.py --kc-url http://localhost:18082 --overrides deploy/keycloak/overrides.example.json
    python3 scripts/check_login_theme.py --rendered /tmp/render/staging/mto-infra.yaml
"""

import argparse
import base64
import hashlib
import json
import re
import secrets
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
TEMA = RAIZ / "keycloak" / "themes" / "mto"
HOJA = "login/resources/css/mto.css"


def ficheros_del_tema():
    """{ruta dentro del tema: bytes} de keycloak/themes/mto."""
    return {p.relative_to(TEMA).as_posix(): p.read_bytes() for p in sorted(TEMA.rglob("*")) if p.is_file()}


def pedir(url):
    with urllib.request.urlopen(url, timeout=20) as respuesta:
        return respuesta.read()


def redireccion(overrides):
    """La redireccion de mto-frontend: la primera de sus redirectUris (/* pasa a /auth/callback, la de la SPA), del
    realm local o, en un realm desplegado, de lo que cambia el entorno."""
    realm = json.loads((RAIZ / "keycloak" / "mto-realm-local.json").read_text())
    uris = next(c for c in realm["clients"] if c["clientId"] == "mto-frontend")["redirectUris"]
    if overrides:
        uris = json.loads(Path(overrides).read_text()).get("clients", {}).get("mto-frontend", {}).get("redirectUris", uris)
    uri = uris[0]
    return uri[:-1] + "auth/callback" if uri.endswith("/*") else uri


def comprobar_keycloak(kc_url, realm, overrides):
    errores = []
    verificador = secrets.token_urlsafe(48)
    reto = base64.urlsafe_b64encode(hashlib.sha256(verificador.encode()).digest()).rstrip(b"=").decode()
    consulta = urllib.parse.urlencode({
        "client_id": "mto-frontend",
        "redirect_uri": redireccion(overrides),
        "response_type": "code",
        "scope": "openid",
        "code_challenge": reto,
        "code_challenge_method": "S256",
    })
    try:
        pagina = pedir(f"{kc_url}/realms/{realm}/protocol/openid-connect/auth?{consulta}").decode()
    except urllib.error.HTTPError as error:
        return [f"Keycloak responde {error.code} a la pagina de login de mto-frontend con la redireccion "
                f"{redireccion(overrides)} (en un realm desplegado, --overrides con la del entorno)"]
    # La URL publica del compose (auth.mto.local) puede no resolver aqui: se pide la ruta al mismo Keycloak.
    enlace = re.search(r'href="[^"]*?(/resources/[^"]+/login/mto/css/mto\.css)"', pagina)
    if not enlace:
        return ["la pagina de login no enlaza la hoja del tema mto (/resources/.../login/mto/css/mto.css): "
                "Keycloak no tiene el tema o el realm no lo pide"]
    hoja_url = kc_url + enlace.group(1)
    del_tema = ficheros_del_tema()
    hoja = pedir(hoja_url)
    if hoja != del_tema[HOJA]:
        errores.append(f"Keycloak sirve otra {HOJA} que la de keycloak/themes/mto")
    for recurso in sorted(set(re.findall(r"url\((\.\./[^)]+)\)", hoja.decode()))):
        ruta = _normalizar(f"{Path(HOJA).parent.as_posix()}/{recurso}")
        if ruta not in del_tema:
            errores.append(f"{HOJA} pide {recurso}, que no esta en el tema")
            continue
        servido = pedir(urllib.parse.urljoin(hoja_url, recurso))
        if servido != del_tema[ruta]:
            errores.append(f"Keycloak sirve otro {ruta} que el de keycloak/themes/mto")
    return errores


def _normalizar(ruta):
    """login/resources/css/../img/x.svg -> login/resources/img/x.svg"""
    partes = []
    for parte in ruta.split("/"):
        if parte == "..":
            partes.pop()
        elif parte not in ("", "."):
            partes.append(parte)
    return "/".join(partes)


def documentos(texto):
    return [d for d in re.split(r"^---\s*$", texto, flags=re.M) if d.strip()]


def comprobar_render(fichero):
    errores = []
    texto = Path(fichero).read_text()
    mapa = next((d for d in documentos(texto) if re.search(r"^kind: ConfigMap$", d, re.M)
                 and re.search(r"^  name: \S+-login-theme$", d, re.M)), None)
    if mapa is None:
        return [f"{fichero} no trae el ConfigMap del tema de login"]
    claves = {}
    seccion = None
    for linea in mapa.splitlines():
        if linea in ("data:", "binaryData:"):
            seccion = linea[:-1]
            continue
        if not linea.startswith("  "):
            seccion = None
            continue
        if seccion and not linea.startswith("   "):
            clave, valor = linea.strip().split(": ", 1)
            claves[clave] = json.loads(valor).encode() if seccion == "data" else base64.b64decode(valor)
    recurso = next((d for d in documentos(texto) if re.search(r"^kind: Keycloak$", d, re.M)), "")
    montadas = dict(re.findall(r"- key: (\S+)\n\s+path: (\S+)", recurso))
    del_tema = ficheros_del_tema()
    for ruta, contenido in del_tema.items():
        clave = ruta.replace("/", "_")
        if clave not in claves:
            errores.append(f"el ConfigMap no trae {ruta}")
        elif claves[clave] != contenido:
            errores.append(f"el ConfigMap trae otro {ruta} que el de keycloak/themes/mto")
        if montadas.get(clave) != ruta:
            errores.append(f"el recurso Keycloak no monta {clave} en {ruta}")
    for clave in claves.keys() - {r.replace("/", "_") for r in del_tema}:
        errores.append(f"el ConfigMap trae {clave}, que no esta en el tema")
    return errores


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--kc-url", help="el Keycloak que monta el tema (el del compose)")
    parser.add_argument("--realm", default="mto")
    parser.add_argument("--overrides", help="lo que el entorno cambia de los clientes (deploy/keycloak/overrides.*.json)")
    parser.add_argument("--rendered", nargs="*", default=[], help="mto-infra.yaml renderizado por render.sh")
    args = parser.parse_args()
    if not args.kc_url and not args.rendered:
        parser.error("hace falta --kc-url o --rendered")
    errores = []
    if args.kc_url:
        errores += comprobar_keycloak(args.kc_url.rstrip("/"), args.realm, args.overrides)
    for fichero in args.rendered:
        errores += [f"{fichero}: {e}" for e in comprobar_render(fichero)]
    for error in errores:
        print(f"ERROR: {error}", file=sys.stderr)
    if errores:
        return 1
    print(f"Tema de login correcto: {len(ficheros_del_tema())} ficheros"
          + (f", servidos por {args.kc_url}" if args.kc_url else "")
          + (f", en {len(args.rendered)} render(s)" if args.rendered else "") + ".")
    return 0


if __name__ == "__main__":
    sys.exit(main())
