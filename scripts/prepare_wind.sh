#!/usr/bin/env bash
set -euo pipefail

# Baixa vento MONAN (CPTEC/INPE) do ciclo 00Z do dia atual (ou data informada),
# recorta para a grade WW3 e gera NetCDF de vento para ww3_prnc.
#
# Fonte padrão:
#   https://dataserver.cptec.inpe.br/dataserver_modelos/monan/10km/brutos/YYYY/MM/DD/HH/
# Arquivos esperados:
#   MONAN_DIAG_G_POS_GFS_YYYYMMDDHH_YYYYMMDDHH.00.00.x5898242L55.nc
#
# Uso:
#   ./scripts/prepare_wind.sh
#   ./scripts/prepare_wind.sh --date 2026-11-25 --cycle 00 --hours 72
#   ./scripts/prepare_wind.sh --keep-raw

DATE_UTC="$(date -u +%F)"   # YYYY-MM-DD (hoje UTC)
CYCLE="00"
HOURS="72"                  # 72h = 3 dias (inclui t0..t72 a cada 3h)
STEP="3"
RAW_DIR="data/monan_raw"
OUT="work/atlantic/wind_monan_latlon.nc"
BASE_URL="https://dataserver.cptec.inpe.br/dataserver_modelos/monan/10km/brutos"
PREFIX="MONAN_DIAG_G_POS_GFS"
SUFFIX="x5898242L55.nc"
KEEP_RAW="0"

# Grade WW3 (deve bater com ww3_grid.inp)
X0="-110"; X1="30"; Y0="-80"; Y1="30"; DX="0.5"; DY="0.5"
LON_NAME="longitude"; LAT_NAME="latitude"; TIME_NAME="Time"; U_NAME="u10"; V_NAME="v10"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --date) DATE_UTC="$2"; shift 2;;        # YYYY-MM-DD
    --cycle) CYCLE="$2"; shift 2;;           # 00
    --hours) HOURS="$2"; shift 2;;           # horizonte em horas
    --step) STEP="$2"; shift 2;;             # passo em horas
    --raw-dir) RAW_DIR="$2"; shift 2;;
    --out) OUT="$2"; shift 2;;
    --base-url) BASE_URL="$2"; shift 2;;
    --keep-raw) KEEP_RAW="1"; shift 1;;
    --x0) X0="$2"; shift 2;; --x1) X1="$2"; shift 2;;
    --y0) Y0="$2"; shift 2;; --y1) Y1="$2"; shift 2;;
    --dx) DX="$2"; shift 2;; --dy) DY="$2"; shift 2;;
    *) echo "Unknown arg: $1" >&2; exit 2;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

for cmd in curl python3; do
  command -v "$cmd" >/dev/null || { echo "ERRO: comando necessário não encontrado: $cmd" >&2; exit 1; }
done

# Valida deps Python (netCDF4 ou h5netcdf)
python3 - <<'PY'
import importlib, sys
missing=[]
for m in ['xarray','numpy']:
    try: importlib.import_module(m)
    except Exception: missing.append(m)
ok_engine=False
for m in ['netCDF4','h5netcdf']:
    try:
        importlib.import_module(m); ok_engine=True; break
    except Exception:
        pass
if missing or not ok_engine:
    if missing:
        print('ERRO: dependências Python ausentes: ' + ', '.join(missing), file=sys.stderr)
    if not ok_engine:
        print('ERRO: instale netCDF4 ou h5netcdf para ler/gravar NetCDF', file=sys.stderr)
    print('Instale com: python3 -m pip install xarray numpy netCDF4', file=sys.stderr)
    sys.exit(1)
PY

YYYY="${DATE_UTC:0:4}"
MM="${DATE_UTC:5:2}"
DD="${DATE_UTC:8:2}"
CYCLE_PAD="$(printf '%02d' "$CYCLE")"
INIT="${YYYY}${MM}${DD}${CYCLE_PAD}"
URL_DIR="$BASE_URL/$YYYY/$MM/$DD/$CYCLE_PAD"
RAW_RUN_DIR="$RAW_DIR/$INIT"
mkdir -p "$RAW_RUN_DIR"

mapfile -t FCSTS < <(python3 - <<PY
from datetime import datetime, timedelta
init=datetime.strptime('$INIT','%Y%m%d%H')
for h in range(0, int($HOURS)+1, int($STEP)):
    print((init+timedelta(hours=h)).strftime('%Y%m%d%H'))
PY
)

echo "[prepare_wind] Ciclo: $INIT UTC  horizonte=${HOURS}h passo=${STEP}h"
echo "[prepare_wind] Fonte: $URL_DIR"
echo "[prepare_wind] Baixando/recortando ${#FCSTS[@]} arquivos..."

for fcst in "${FCSTS[@]}"; do
  fname="${PREFIX}_${INIT}_${fcst}.00.00.${SUFFIX}"
  url="$URL_DIR/$fname"
  raw="$RAW_RUN_DIR/$fname"
  crop="$RAW_RUN_DIR/crop_${fcst}.nc"

  # Se o recorte já existe, não precisa baixar o bruto
  if [[ -f "$crop" && -s "$crop" ]]; then
    echo "  - recorte já existe: crop_${fcst}.nc"
    continue
  fi

  # Verifica se arquivo bruto já existe antes de baixar
  if [[ -f "$raw" && -s "$raw" ]]; then
    echo "  - já existe: $fname"
  else
    echo "  - baixando: $fname"
    curl -L -f --retry 3 --retry-delay 2 -C - -o "$raw.part" "$url"
    mv "$raw.part" "$raw"
  fi

  # Recorte incremental por arquivo: extrai só u10/v10 e domínio WW3, reduzindo
  # o volume processado (os globais originais têm ~5GB com muitas variáveis).
  echo "  - recortando: $fname"
  python3 - "$raw" "$crop" "$U_NAME" "$V_NAME" "$LON_NAME" "$LAT_NAME" "$TIME_NAME" "$X0" "$X1" "$Y0" "$Y1" <<'PY'
import sys, numpy as np, xarray as xr
raw,crop,u,v,lon,lat,time,x0,x1,y0,y1 = sys.argv[1:12]
x0,x1,y0,y1 = map(float,[x0,x1,y0,y1])
with xr.open_dataset(raw) as ds:
    names={k.lower():k for k in list(ds.coords)+list(ds.data_vars)+list(ds.dims)}
    lon=names.get(lon.lower(),lon); lat=names.get(lat.lower(),lat)
    tim=names.get(time.lower(),time); uu=names.get(u.lower(),u); vv=names.get(v.lower(),v)
    ds = ds[[uu,vv]].assign_coords({c:ds[c] for c in [lon,lat,tim] if c in ds.coords})
    if float(ds[lon].max()) > 180:
        ds = ds.assign_coords({lon: (((ds[lon]+180)%360)-180)}).sortby(lon)
    lons = slice(x0-1, x1+1)
    lats = slice(y1+1, y0-1) if ds[lat].values[0] > ds[lat].values[-1] else slice(y0-1, y1+1)
    ds = ds.sel({lon:lons, lat:lats})
    if tim not in ds.dims and tim in ds.coords:
        ds = ds.expand_dims({tim:[ds[tim].values]})
    enc={uu:{"zlib":True,"complevel":4,"dtype":"float32"}, vv:{"zlib":True,"complevel":4,"dtype":"float32"}}
    ds.to_netcdf(crop, encoding=enc)
PY
done

# Monta arquivo final na grade WW3
CROPS=( "$RAW_RUN_DIR"/crop_*.nc )
echo "[prepare_wind] Interpolando/mesclando para grade WW3..."
python3 "$SCRIPT_DIR/prepare_monan_wind.py" \
  --input "${CROPS[@]}" \
  --u "$U_NAME" --v "$V_NAME" --lon "$LON_NAME" --lat "$LAT_NAME" --time "$TIME_NAME" \
  --x0 "$X0" --x1 "$X1" --y0 "$Y0" --y1 "$Y1" --dx "$DX" --dy "$DY" \
  --out "$OUT"

if [[ "$KEEP_RAW" != "1" ]]; then
  echo "[prepare_wind] Removendo arquivos brutos/recortes para economizar disco..."
  rm -rf "$RAW_RUN_DIR"
fi

echo "[prepare_wind] OK: $OUT"
