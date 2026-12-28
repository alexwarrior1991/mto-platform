#!/usr/bin/env bash
# Genera el mapa del servidor de teselas propio (el servicio 'tiles' de compose.yaml, perfil 'map'):
# tiles/data/mto.mbtiles, con los datos de OpenStreetMap de las zonas que se le digan.
#
#   scripts/map-tiles.sh europe/portugal asia/israel-and-palestine
#
# Cada zona es la ruta de un extracto de Geofabrik (https://download.geofabrik.de/: la del fichero, sin
# '-latest.osm.pbf'). Con varias, se funden en un solo fichero antes de generar: el servidor sirve un mapa.
# Lo descargado se queda en tiles/data (fuera de git) y se reutiliza; --refresh lo vuelve a bajar.
# Solo necesita Docker y curl. Tarda minutos y ocupa de cientos de MB a unos GB, segun las zonas.
set -euo pipefail

cd "$(dirname "$0")/.."

PLANETILER_IMAGE=${PLANETILER_IMAGE:-ghcr.io/onthegomap/planetiler:0.12.0}
OSMIUM_IMAGE=${OSMIUM_IMAGE:-debian:stable-slim}
GEOFABRIK_URL=${GEOFABRIK_URL:-https://download.geofabrik.de}
DATA_DIR=tiles/data

refresh=false
areas=()
for arg in "$@"; do
  case "$arg" in
    --refresh) refresh=true ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Opcion desconocida: $arg" >&2; exit 2 ;;
    *) areas+=("$arg") ;;
  esac
done
if [ "${#areas[@]}" -eq 0 ]; then
  echo "Falta al menos una zona de Geofabrik, por ejemplo: europe/portugal asia/israel-and-palestine" >&2
  exit 2
fi
for area in "${areas[@]}"; do
  # Solo letras, cifras, guiones y barras: la zona acaba en una URL y en un nombre de fichero.
  if ! [[ "$area" =~ ^[a-z0-9-]+(/[a-z0-9-]+)*$ ]]; then
    echo "Zona no valida: '$area' (se espera algo como europe/portugal)" >&2; exit 2
  fi
done

mkdir -p "$DATA_DIR/osm"

files=()
for area in "${areas[@]}"; do
  name=$(basename "$area")
  file="$DATA_DIR/osm/$name.osm.pbf"
  if $refresh || [ ! -s "$file" ]; then
    echo "Descargando $area de Geofabrik..."
    curl --fail --location --retry 3 --silent --show-error -o "$file.part" "$GEOFABRIK_URL/$area-latest.osm.pbf"
    mv "$file.part" "$file"
  else
    echo "Ya esta descargado: $file (--refresh lo vuelve a bajar)"
  fi
  files+=("osm/$name.osm.pbf")
done

input=${files[0]}
bounds=()
if [ "${#files[@]}" -gt 1 ]; then
  # Varias zonas: un solo fichero, y el recuadro que las contiene a todas. Sin el recuadro, planetiler no
  # sabria donde acaba el mapa (el fichero fundido no lo dice) y generaria el mar del planeta entero.
  echo "Fundiendo ${#files[@]} zonas..."
  docker run --rm -v "$PWD/$DATA_DIR:/data" -w /data "$OSMIUM_IMAGE" sh -ec '
    apt-get update -qq >/dev/null
    apt-get install -y -qq --no-install-recommends osmium-tool >/dev/null
    osmium merge --overwrite -o osm/merged.osm.pbf "$@"
    : > osm/merged.boxes
    for f in "$@"; do osmium fileinfo -g header.boxes "$f" >> osm/merged.boxes; done
    chown '"$(id -u):$(id -g)"' osm/merged.osm.pbf osm/merged.boxes
  ' sh "${files[@]}"
  # Cada linea es (oeste,sur,este,norte). La union: el minimo de los dos primeros y el maximo de los otros.
  box=$(tr -d '() ' < "$DATA_DIR/osm/merged.boxes" | awk -F, '
    NF == 4 { if (!n++) { w = $1; s = $2; e = $3; t = $4 }
              if ($1 < w) w = $1; if ($2 < s) s = $2; if ($3 > e) e = $3; if ($4 > t) t = $4 }
    END { if (n) printf "%s,%s,%s,%s", w, s, e, t }')
  if [ -z "$box" ] || [ "$(wc -l < "$DATA_DIR/osm/merged.boxes")" -ne "${#files[@]}" ]; then
    echo "No se pudo leer el recuadro de alguna zona (tiles/data/osm/merged.boxes)" >&2; exit 1
  fi
  input=osm/merged.osm.pbf
  bounds=("--bounds=$box")
  echo "Recuadro del mapa: $box"
fi

echo "Generando el mapa con planetiler (baja ademas las costas y los datos de poco zoom, la primera vez)..."
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD/$DATA_DIR:/data" "$PLANETILER_IMAGE" \
  --download --osm-path="/data/$input" "${bounds[@]}" --output=/data/mto.new.mbtiles --force
# Con otro nombre hasta que acaba (planetiler mira la extension): el servidor nunca lee un mapa a medias.
mv "$DATA_DIR/mto.new.mbtiles" "$DATA_DIR/mto.mbtiles"

echo
echo "Listo: $DATA_DIR/mto.mbtiles ($(du -h "$DATA_DIR/mto.mbtiles" | cut -f1))."
echo "Levanta el servidor con:  docker compose --profile map up -d tiles"
echo "y pon en .env:  MTO_MAP_TILES_URL=http://localhost:8092/styles/basic-preview/{z}/{x}/{y}.png"
