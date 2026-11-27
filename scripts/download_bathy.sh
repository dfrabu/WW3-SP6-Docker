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
#   imprime no stdout: caminho|var|lon_name|lat_name

DATA_DIR="${1:-./data}"
DEFAULT_THREADS="$(nproc --all 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 8)"
THREADS="${2:-${DOWNLOAD_THREADS:-$DEFAULT_THREADS}}"
mkdir -p "$DATA_DIR"
cd "$DATA_DIR"

# Sanitiza threads (deve ser inteiro >= 1)
if ! [[ "$THREADS" =~ ^[0-9]+$ ]] || [[ "$THREADS" -lt 1 ]]; then
  THREADS="$DEFAULT_THREADS"
fi
# aria2c aceita -x/-s até 16; limita para evitar erro
if [[ "$THREADS" -gt 16 ]]; then THREADS_ARIA=16; else THREADS_ARIA="$THREADS"; fi

# Formato: name|url|filename|var|lon_name|lat_name
# Ordem: mais novo -> mais velho
SOURCES=(
  "GEBCO_2025|https://dap.ceda.ac.uk/bodc/gebco/global/gebco_2025/ice_surface_elevation/netcdf/GEBCO_2025.nc|GEBCO_2025.nc|elevation|lon|lat"
  "GEBCO_2024|https://dap.ceda.ac.uk/bodc/gebco/global/gebco_2024/ice_surface_elevation/netcdf/GEBCO_2024_CF.nc|GEBCO_2024_CF.nc|elevation|lon|lat"
  "ETOPO_2022|https://www.ngdc.noaa.gov/thredds/fileServer/global/ETOPO2022/60s/60s_bed_elev_netcdf/ETOPO_2022_v1_60s_N90W180_bed.nc|ETOPO_2022_v1_60s_N90W180_bed.nc|z|lon|lat"
)

download_file() {
  local url="$1" file="$2"
  if command -v aria2c >/dev/null 2>&1; then
    echo "[download_bathy] Usando aria2c com ${THREADS_ARIA} conexões..." >&2
    aria2c \
      --continue=true \
      --allow-overwrite=true \
      --file-allocation=none \
      --max-connection-per-server="$THREADS_ARIA" \
      --split="$THREADS_ARIA" \
      --min-split-size=1M \
      --max-tries=5 \
      --retry-wait=5 \
      --timeout=60 \
      --connect-timeout=30 \
      --summary-interval=15 \
      --console-log-level=warn \
      -o "$file" \
      "$url"
  else
    echo "[download_bathy] aria2c não encontrado; usando curl..." >&2
    curl -L -f --retry 3 --retry-delay 5 -o "$file.part" "$url"
    mv "$file.part" "$file"
  fi
}

for src in "${SOURCES[@]}"; do
  IFS='|' read -r name url file var lon_name lat_name <<< "$src"
  if [[ -f "$file" && -s "$file" ]]; then
    echo "[download_bathy] Já existe: $DATA_DIR/$file ($name)" >&2
    printf '%s|%s|%s|%s\n' "$PWD/$file" "$var" "$lon_name" "$lat_name"
    exit 0
  fi
done

for src in "${SOURCES[@]}"; do
  IFS='|' read -r name url file var lon_name lat_name <<< "$src"
  echo "[download_bathy] Tentando $name: $url" >&2
  if download_file "$url" "$file"; then
    if [[ -f "$file" && -s "$file" ]]; then
      echo "[download_bathy] Baixado: $DATA_DIR/$file" >&2
      printf '%s|%s|%s|%s\n' "$PWD/$file" "$var" "$lon_name" "$lat_name"
      exit 0
    fi
  fi
  echo "[download_bathy] Falhou: $name" >&2
  rm -f "$file" "$file.part" "$file.aria2"
done

echo "[download_bathy] ERRO: não foi possível baixar batimetria de nenhuma fonte." >&2
exit 1
