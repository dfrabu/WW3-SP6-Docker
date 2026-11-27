#!/usr/bin/env bash
set -euo pipefail

# Wrapper de compatibilidade: usa download_bathy.sh (GEBCO 2026 -> GEBCO 2025 -> GEBCO 2024 -> ETOPO 2022).
# Não baixa novamente se o arquivo já existir.

OUT_DIR="${1:-./data}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "$SCRIPT_DIR/download_bathy.sh" "$OUT_DIR" >/dev/null

