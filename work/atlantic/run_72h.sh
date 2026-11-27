#!/usr/bin/env bash
set -euo pipefail

# Execução WW3 - grade Atlântica 0.5°, ST6, MPI, janela 72h
# Uso dentro do container:
#   cd /work/atlantic
#   NP=$(nproc) WIND_NC=wind_monan_latlon.nc ./run_72h.sh
#
# Pré-requisitos:
# - bottom.dat realista já gerado (scripts/prepare_run.sh)
# - vento MONAN já preparado em grade lat-lon compatível com ww3_prnc
# - datas em ww3_shel.inp / ww3_ounf.inp cobrindo a janela do vento (72h)

# Padrão: usa todos os cores visíveis no container para evitar erro de slots do Open MPI.
NPROC="$(nproc)"
NP="${NP:-$NPROC}"
WIND_NC="${WIND_NC:-wind_monan_latlon.nc}"
CASE_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$CASE_DIR"

if ! [[ "$NP" =~ ^[0-9]+$ ]] || [ "$NP" -lt 1 ]; then
  echo "ERRO: NP inválido: $NP" >&2
  exit 1
fi

# Open MPI em container pode detectar menos slots que nproc reporta; --oversubscribe evita falha.
MPI_OVERSUBSCRIBE="${MPI_OVERSUBSCRIBE:-1}"
if [ "$MPI_OVERSUBSCRIBE" = "1" ]; then
  MPI_EXTRA=(--oversubscribe)
else
  MPI_EXTRA=()
  if [ "$NP" -gt "$NPROC" ]; then
    echo "Aviso: NP=$NP > nproc=$NPROC e MPI_OVERSUBSCRIBE=0; pode falhar por slots." >&2
  fi
fi

if [ ! -f "$WIND_NC" ]; then
  echo "ERRO: arquivo de vento não encontrado: $CASE_DIR/$WIND_NC" >&2
  echo "Gere com scripts/prepare_wind.sh / prepare_monan_wind.py ou ajuste WIND_NC." >&2
  exit 1
fi

# ww3_prnc_wind.inp espera 'wind_monan_latlon.nc'; cria link/cópia se necessário
if [ "$WIND_NC" != "wind_monan_latlon.nc" ]; then
  ln -sfn "$WIND_NC" wind_monan_latlon.nc
fi

echo "[1/4] ww3_grid (NP=$NP, nproc=$NPROC)"
mpirun --allow-run-as-root "${MPI_EXTRA[@]}" -np "$NP" ww3_grid

echo "[2/4] ww3_prnc (vento MONAN)"
# ww3_prnc lê ww3_prnc.inp por padrão; usamos cópia temporária
cp -f ww3_prnc_wind.inp ww3_prnc.inp
mpirun --allow-run-as-root -np 1 ww3_prnc

echo "[3/4] ww3_shel (72h)"
time mpirun --allow-run-as-root "${MPI_EXTRA[@]}" -np "$NP" ww3_shel

echo "[4/4] ww3_ounf (NetCDF)"
mpirun --allow-run-as-root -np 1 ww3_ounf

echo "Concluído. Verifique arquivos ww3.*.nc em $CASE_DIR"
