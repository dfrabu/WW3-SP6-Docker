#!/usr/bin/env bash
set -euo pipefail

# Item 2: garante batimetria recente e gera bottom.dat para a grade WW3.
#
# Uso:
#   ./scripts/prepare_run.sh
#   ./scripts/prepare_run.sh --data-dir ./data --out work/atlantic/bottom.dat
#   ./scripts/prepare_run.sh --threads 16
#
# Fontes automáticas (mais nova -> mais velha):
#   1) GEBCO 2026
#   2) GEBCO 2025
#   3) GEBCO 2024 CF
#   4) ETOPO 2022 60s bedrock
# Se o arquivo já existir, não baixa novamente.

DATA_DIR="./data"
SOURCE=""
OUT="work/atlantic/bottom.dat"
VAR=""
LON_NAME=""
LAT_NAME=""
X0="-110"; X1="30"; Y0="-80"; Y1="30"; DX="0.5"; DY="0.5"
DEFAULT_THREADS="$(nproc --all 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 8)"
THREADS="${DOWNLOAD_THREADS:-$DEFAULT_THREADS}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --data-dir) DATA_DIR="$2"; shift 2;;
    --source) SOURCE="$2"; shift 2;;
    --out) OUT="$2"; shift 2;;
    --var) VAR="$2"; shift 2;;
    --lon-name) LON_NAME="$2"; shift 2;;
    --lat-name) LAT_NAME="$2"; shift 2;;
    --x0) X0="$2"; shift 2;;
    --x1) X1="$2"; shift 2;;
    --y0) Y0="$2"; shift 2;;
    --y1) Y1="$2"; shift 2;;
    --dx) DX="$2"; shift 2;;
    --dy) DY="$2"; shift 2;;
    --threads) THREADS="$2"; shift 2;;
    *) echo "Unknown arg: $1" >&2; exit 2;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

if [[ -z "$SOURCE" ]]; then
  echo "[prepare_run] Verificando/baixando batimetria (mais nova -> mais velha)..."
  IFS='|' read -r SOURCE VAR LON_NAME LAT_NAME < <(bash "$SCRIPT_DIR/download_bathy.sh" "$DATA_DIR" "$THREADS")
fi

if [[ ! -f "$SOURCE" ]]; then
  echo "ERRO: arquivo de batimetria não encontrado: $SOURCE" >&2
  exit 1
fi

# Defaults caso source manual sem metadados
[[ -z "$VAR" ]] && VAR="elevation"
[[ -z "$LON_NAME" ]] && LON_NAME="lon"
[[ -z "$LAT_NAME" ]] && LAT_NAME="lat"

echo "[prepare_run] Fonte: $SOURCE (var=$VAR lon=$LON_NAME lat=$LAT_NAME)"
echo "[prepare_run] Gerando bottom.dat em $OUT ..."
python3 "$SCRIPT_DIR/prepare_bottom.py" \
  --source "$SOURCE" \
  --var "$VAR" --lon-name "$LON_NAME" --lat-name "$LAT_NAME" \
  --x0 "$X0" --x1 "$X1" --y0 "$Y0" --y1 "$Y1" \
  --dx "$DX" --dy "$DY" \
  --out "$OUT"

echo "[prepare_run] OK: $OUT"
