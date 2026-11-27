# Caso Atlântico 0.5° — WW3 ST6 + MPI + NetCDF + vento MONAN

Caso de exemplo para WAVEWATCH III 6.07.1 com:

- domínio: `-110..30`, `-80..30`
- resolução: `0.5° x 0.5°` (281 x 221)
- física: `ST6`
- execução: `DIST MPI`
- saída: NetCDF via `ww3_ounf`
- janela: 7 dias (ajustar datas)
- vento: NetCDF lat-lon preparado a partir de MONAN CPTEC/INPE

## Fluxo rápido

Na raiz `/home/gerson/ww3` (host):

```bash
# 1) Batimetria realista
./scripts/prepare_run.sh

# 2) Vento MONAN do dia atual 00Z (UTC), recortado para a grade WW3
./scripts/prepare_wind.sh

# 3) Build e execução
docker compose -f docker-file.yml build
docker compose -f docker-file.yml run --rm ww3 bash
# dentro do container:
cd /work/atlantic
NP=10 WIND_NC=wind_monan_latlon.nc ./run_7d.sh
```

## O que `prepare_wind.sh` faz

- baixa os arquivos do ciclo `YYYY/MM/DD/00` do MONAN 10km/brutos
- seleciona a janela de 168h (7 dias), passo 3h
- recorta **apenas `u10` e `v10`** na área da grade WW3 de cada arquivo global (~5GB)
- gera `wind_monan_latlon.nc` pronto para `ww3_prnc`

## Arquivos

- `ww3_grid.inp`: grade/batimetria/time steps.
- `ww3_prnc_wind.inp`: mapeia variáveis NetCDF do vento para `ww3_prnc`.
- `ww3_shel.inp`: simulação 7 dias, `WND = T F` (vento de arquivo).
- `ww3_ounf.inp`: exporta campos para NetCDF.
- `run_7d.sh`: `ww3_grid -> ww3_prnc -> ww3_shel -> ww3_ounf`.

## Observação

`bottom.dat` pode ser dummy. Use `./scripts/prepare_run.sh` antes de rodar para gerar batimetria realista. O script tenta GEBCO 2025/2024/ETOPO 2022, reutiliza arquivo já existente e usa `aria2c` para download paralelo (`--threads N`).
