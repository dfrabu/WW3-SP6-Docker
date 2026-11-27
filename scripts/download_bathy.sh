#!/usr/bin/env bash
set -euo pipefail

# Baixa batimetria global tentando fontes da mais nova para a mais velha.
# Se um arquivo já existir, não baixa novamente.
#
# Uso:
#   ./scripts/download_bathy.sh [data_dir] [threads]
#   DOWNLOAD_THREADS=16 ./scripts/download_bathy.sh ./data
#
# Saída:
#   imprime no stdout: caminho_nc|var|lon_name|lat_name

DATA_DIR="${1:-./data}"
DEFAULT_THREADS="$(nproc --all 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 8)"
THREADS="${2:-${DOWNLOAD_THREADS:-$DEFAULT_THREADS}}"
mkdir -p "$DATA_DIR"
cd "$DATA_DIR"

# Sanitiza threads (deve ser inteiro >= 1)
if ! [[ "$THREADS" =~ ^[0-9]+$ ]] || [[ "$THREADS" -lt 1 ]]; then
  THREADS="$DEFAULT_THREADS"
fi

# Formato: name|url|filename|var|lon_name|lat_name|type(nc|zip)
# Ordem: mais novo -> mais velho
SOURCES=(
  "GEBCO_2026|https://dap.ceda.ac.uk/bodc/gebco/global/gebco_2026/ice_surface_elevation/netcdf/GEBCO_2026.zip?download=1|GEBCO_2026.zip|elevation|lon|lat|zip"
  "GEBCO_2025|https://dap.ceda.ac.uk/bodc/gebco/global/gebco_2025/ice_surface_elevation/netcdf/GEBCO_2025.nc|GEBCO_2025.nc|elevation|lon|lat|nc"
  "GEBCO_2024|https://dap.ceda.ac.uk/bodc/gebco/global/gebco_2024/ice_surface_elevation/netcdf/GEBCO_2024_CF.nc|GEBCO_2024_CF.nc|elevation|lon|lat|nc"
  "ETOPO_2022|https://www.ngdc.noaa.gov/thredds/fileServer/global/ETOPO2022/60s/60s_bed_elev_netcdf/ETOPO_2022_v1_60s_N90W180_bed.nc|ETOPO_2022_v1_60s_N90W180_bed.nc|z|lon|lat|nc"
)

download_file() {
  local url="$1" file="$2"
  if command -v wget >/dev/null 2>&1; then
    echo "[download_bathy] Usando wget..." >&2
    wget -c --tries=5 --timeout=60 --waitretry=5 -O "$file" "$url"
  elif command -v curl >/dev/null 2>&1; then
    echo "[download_bathy] Usando curl..." >&2
    curl -L -f -C - --retry 5 --retry-delay 5 --connect-timeout 30 -o "$file" "$url"
  else
    echo "[download_bathy] ERRO: nem wget nem curl encontrados." >&2
    return 1
  fi
}

extract_zip_nc() {
  local zip_file="$1"
  # Extrai no diretório atual (data/) e retorna caminho do primeiro .nc encontrado
  python3 - "$zip_file" <<'PY'
import sys, zipfile, os
zip_path = sys.argv[1]
with zipfile.ZipFile(zip_path) as z:
    z.extractall('.')
    nc_files = [n for n in z.namelist() if n.lower().endswith('.nc')]
if not nc_files:
    sys.exit(2)
# prefer GEBCO_*.nc in root
nc_files.sort(key=lambda n: (0 if os.path.basename(n).startswith('GEBCO') else 1, len(n)))
print(os.path.abspath(nc_files[0]))
PY
}

resolve_existing_nc() {
  local name="$1" file="$2" type="$3"
  if [[ "$type" == "nc" ]]; then
    [[ -f "$file" && -s "$file" ]] && echo "$PWD/$file"
    return 0
  fi
  # zip: procura nc correspondente já extraído
  if [[ "$name" == "GEBCO_2026" ]]; then
    local cand
    for cand in GEBCO_2026.nc GEBCO_2026_CF.nc gebco_2026.nc; do
      if [[ -f "$cand" && -s "$cand" ]]; then echo "$PWD/$cand"; return 0; fi
    done
    # busca geral
    cand="$(find . -maxdepth 2 -type f -iname '*GEBCO*2026*.nc' | head -n 1 || true)"
    if [[ -n "$cand" && -s "$cand" ]]; then echo "$(cd "$(dirname "$cand")" && pwd)/$(basename "$cand")"; return 0; fi
  fi
  return 0
}

for src in "${SOURCES[@]}"; do
  IFS='|' read -r name url file var lon_name lat_name type <<< "$src"
  existing_nc="$(resolve_existing_nc "$name" "$file" "$type")"
  if [[ -n "$existing_nc" ]]; then
    echo "[download_bathy] Já existe: $existing_nc ($name)" >&2
    printf '%s|%s|%s|%s\n' "$existing_nc" "$var" "$lon_name" "$lat_name"
    exit 0
  fi
done

for src in "${SOURCES[@]}"; do
  IFS='|' read -r name url file var lon_name lat_name type <<< "$src"
  echo "[download_bathy] Tentando $name: $url" >&2
  if download_file "$url" "$file"; then
    if [[ -f "$file" && -s "$file" ]]; then
      if [[ "$type" == "zip" ]]; then
        echo "[download_bathy] Extraindo $file em $PWD ..." >&2
        nc_path="$(extract_zip_nc "$file" || true)"
        if [[ -n "$nc_path" && -f "$nc_path" && -s "$nc_path" ]]; then
          echo "[download_bathy] Extraído: $nc_path" >&2
          printf '%s|%s|%s|%s\n' "$nc_path" "$var" "$lon_name" "$lat_name"
          exit 0
        fi
        echo "[download_bathy] Falha ao extrair/identificar NetCDF em $file" >&2
      else
        echo "[download_bathy] Baixado: $DATA_DIR/$file" >&2
        printf '%s|%s|%s|%s\n' "$PWD/$file" "$var" "$lon_name" "$lat_name"
        exit 0
      fi
    fi
  fi
  echo "[download_bathy] Falhou: $name" >&2
  rm -f "$file" "$file.part" "$file.aria2"
done

echo "[download_bathy] ERRO: não foi possível baixar batimetria de nenhuma fonte." >&2
exit 1
