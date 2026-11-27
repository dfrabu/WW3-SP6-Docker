# WW3 (WAVEWATCH III) + ST6 + MPI + NetCDF — Atlântico

Este repositório/diretório contém uma configuração Docker para compilar e rodar o **WAVEWATCH III (WW3) 6.07.1** com o pacote físico **ST6**, suporte a **MPI** e saída **NetCDF4**, além de um caso de exemplo para o Atlântico.

O caso de exemplo foi preparado para:

- domínio: `-110W .. 30E`, `-80S .. 30N` (quase todo o Atlântico)
- resolução: `0.5° x 0.5°` (mais leve para teste)
- janela: **72 horas** (dia atual + 72h de previsão; ajustar datas)
- entrada de vento: arquivo NetCDF gerado a partir de saída **MONAN** (convertida para lat-lon)
- batimetria: gerada a partir de **GEBCO** (realista), em formato `bottom.dat` do WW3

> **Importante**: os scripts e arquivos `.inp` são um ponto de partida. Para uso científico, valide switches ST6, batimetria, forçantes, time steps, bordas e calibração.

---

## 1) Estrutura

```text
.
├── docker-file.yml              # Docker Compose (nome solicitado)
├── docker-compose.yml           # Mesmo conteúdo (nome padrão)
├── Dockerfile                   # Build WW3 6.07.1 (ST6, NC4, DIST MPI, -O3)
├── README.md
├── scripts/
│   ├── download_bathy.sh        # Baixa batimetria: GEBCO 2025 -> GEBCO 2024 -> ETOPO 2022
│   ├── download_etopo.sh        # Wrapper de compatibilidade para download_bathy.sh
│   ├── prepare_run.sh           # Item 2: garante batimetria e gera bottom.dat
│   ├── prepare_wind.sh          # Item 3: baixa/recorta vento MONAN para grade WW3
│   ├── prepare_bottom.py        # Gera bottom.dat do WW3 a partir de ETOPO/GEBCO
│   └── prepare_monan_wind.py    # Normaliza vento MONAN lat-lon para ww3_prnc
└── work/
    └── atlantic/
        ├── ww3_grid.inp         # Grade 0.5°
        ├── ww3_shel.inp         # Rodada 72h, lê vento de arquivo
        ├── ww3_prnc_wind.inp    # Preprocessador de vento (ww3_prnc)
        ├── ww3_ounf.inp         # Pós-processamento NetCDF
        ├── bottom.dat           # Batimetria (dummy por padrão; substituir por realista)
        ├── run_72h.sh           # Execução: ww3_grid -> ww3_prnc -> ww3_shel -> ww3_ounf
        └── run_7d.sh            # Link compatível para run_72h.sh
```

---

## 2) Pré-requisitos

- Docker + Docker Compose (`docker compose`)
- Espaço em disco para imagem Docker e dados (ETOPO ~450 MB)
- Para preparar batimetria/vento fora do container: Python 3 com `xarray`, `numpy` e backend NetCDF (`netCDF4` ou `h5netcdf`)

Exemplo (host):

```bash
python3 -m pip install xarray numpy netCDF4
```

---

## 3) Build da imagem Docker

Na raiz do projeto (`/home/gerson/ww3`):

```bash
docker compose -f docker-file.yml build
```

O que o build faz:

- usa `ubuntu:22.04`
- instala dependências de compilação e bibliotecas: `build-essential`, `gfortran`, `make`, `csh`, `curl`, `m4`, `pkg-config`, `zlib`, `HDF5`, `NetCDF-C`, `NetCDF-Fortran`, `OpenMPI`
- clona `NOAA-EMC/WW3` na tag `6.07.1`
- garante `-O3` no `model/bin/comp.Gnu`
- configura switches com `ST6`, `NC4`, `DIST`, `MPI`
- compila com `w3_setup` + `w3_make` (fluxo legado do WW3 6.07.x)

Para rebuild limpo:

```bash
docker compose -f docker-file.yml build --no-cache
```

---

## 4) Preparar batimetria realista — `prepare_run.sh`

O WW3 usa um arquivo de profundidade (`bottom.dat`) lido pelo `ww3_grid.inp`. O `bottom.dat` incluído é **dummy** (4000 m) apenas para smoke test.

Use o script:

```bash
./scripts/prepare_run.sh
```

Ele faz:

1. verifica se já existe batimetria em `./data/`; **se existir, não baixa novamente**
2. se não existir, tenta baixar na ordem **mais nova -> mais velha**:
   - GEBCO 2026
   - GEBCO 2025
   - GEBCO 2024 CF
   - ETOPO 2022 60s bedrock
4. usa `aria2c` com conexões paralelas (padrão: `nproc`, limitado a 16 por limitação do aria2) para acelerar o download
5. gera `work/atlantic/bottom.dat` recortado/interpolado para a grade WW3 (`-110..30`, `-80..30`, `0.5°`)

Opções úteis:

```bash
./scripts/prepare_run.sh --data-dir ./data --out work/atlantic/bottom.dat

# Controlar threads/conexões do aria2c
./scripts/prepare_run.sh --threads 16
# ou
DOWNLOAD_THREADS=16 ./scripts/prepare_run.sh

# Usando arquivo local específico (sem download)
./scripts/prepare_run.sh \
  --source ./data/GEBCO_2025.nc \
  --var elevation --lon-name lon --lat-name lat
```

O `prepare_bottom.py` converte elevação (positivo para cima) em profundidade WW3 (positivo para baixo), marca terra como negativa e aplica `ZMIN`.

---

## 5) Preparar vento MONAN para o WW3 — `prepare_wind.sh`

O WW3 6.07.x lê forçantes externas via `ww3_prnc` (NetCDF) e depois `ww3_shel` usa os arquivos preprocessados.

### 5.1 Script automático (CPTEC/INPE)

Use:

```bash
./scripts/prepare_wind.sh
```

Por padrão, o script:

- usa a **data atual em UTC** e ciclo `00` (`YYYY/MM/DD/00`)
- baixa arquivos MONAN do CPTEC:
  `https://dataserver.cptec.inpe.br/dataserver_modelos/monan/10km/brutos/YYYY/MM/DD/HH/`
- seleciona arquivos `MONAN_DIAG_G_POS_GFS_YYYYMMDD00_*.nc` para **72h** (0..72h, passo 3h)
- para cada arquivo global (~5 GB, muitas variáveis), faz **recorte por arquivo** extraindo apenas `u10` e `v10` na área da grade WW3
- interpola/mescla para a grade WW3 (`-110..30`, `-80..30`, `0.5°`)
- gera `work/atlantic/wind_monan_latlon.nc` para uso no `ww3_prnc`
- remove brutos/recortes ao final (use `--keep-raw` para depurar)

Exemplos:

```bash
# Data/ciclo específicos (72h)
./scripts/prepare_wind.sh --date 2026-11-25 --cycle 00 --hours 72 --step 3

# Manter arquivos baixados/recortados
./scripts/prepare_wind.sh --date 2026-11-25 --cycle 00 --keep-raw
```

Dependências Python no host: `xarray`, `numpy`, `netCDF4` (ou `h5netcdf`).

### 5.2 Formato esperado pelo WW3

O arquivo gerado terá:

- `u10(time, latitude, longitude)`
- `v10(time, latitude, longitude)`
- coordenadas `time`, `latitude`, `longitude`

`work/atlantic/ww3_prnc_wind.inp` já aponta para `wind_monan_latlon.nc`:

```text
'WND' 'LL' T T
longitude latitude
u10 v10
'wind_monan_latlon.nc'
```

### 5.3 Observação sobre MONAN nativo

Os arquivos MONAN desse endpoint já vêm em grade lat-lon global no NetCDF diagnóstico. Ainda assim, o script **não usa o global inteiro no WW3**: ele recorta `u10/v10` para o domínio da grade antes de montar a forçante final.

---

## 6) Ajustar janela de 72 horas

Antes de rodar, ajuste datas em:

- `work/atlantic/ww3_shel.inp`
- `work/atlantic/ww3_ounf.inp`

Formato WW3: `YYYYMMDD HHMMSS`. Exemplo (72h):

```text
20261125 000000  -> início
20261128 000000  -> fim (início + 72h)
```

Garanta que o arquivo de vento cubra toda a janela.

---

## 7) Rodar o caso (sequência recomendada, 72h)

### 7.1 Preparar insumos (host)

Na raiz do projeto:

```bash
# 1) Batimetria realista (GEBCO/ETOPO -> bottom.dat)
./scripts/prepare_run.sh

# 2) Vento MONAN recortado para a grade WW3 (72h, passo 3h)
# Ajuste --date para a data UTC do ciclo 00Z desejado.
./scripts/prepare_wind.sh --date YYYY-MM-DD --cycle 00 --hours 72 --step 3
```

Confirme que as datas em `work/atlantic/ww3_shel.inp` e `work/atlantic/ww3_ounf.inp` cobrem a mesma janela de 72h do vento.

### 7.2 Build da imagem (se ainda não buildou)

```bash
docker compose -f docker-file.yml build
```

### 7.3 Executar o modelo (comando corrigido)

Na raiz do projeto (host), rode diretamente sem entrar no container:

```bash
docker compose -f docker-file.yml run --rm ww3 bash -lc \
  "cd /work/atlantic && NP=\$(nproc) WIND_NC=wind_monan_latlon.nc ./run_72h.sh"
```

Se quiser limitar processos (mais conservador):

```bash
docker compose -f docker-file.yml run --rm ww3 bash -lc \
  "cd /work/atlantic && NP=4 WIND_NC=wind_monan_latlon.nc ./run_72h.sh"
```

O script executa:

1. `ww3_grid` (MPI) - gera `mod_def.ww3`
2. `ww3_prnc` (1 proc) - preprocessa vento MONAN para `wind.ww3`
3. `ww3_shel` (MPI) - roda modelo por 72h
4. `ww3_ounf` (1 proc) - converte campos para NetCDF

`NP` padrão é `$(nproc)` no container. O script passa `--oversubscribe` por padrão (`MPI_OVERSUBSCRIBE=1`) para evitar o erro `There are not enough slots available...` do Open MPI em container. Para desativar: `MPI_OVERSUBSCRIBE=0`.

### 7.4 Onde ficam os resultados

Todos os arquivos são gravados em `work/atlantic/` (montado como `/work/atlantic` no container):

| Arquivo | Descrição |
|---|---|
| `mod_def.ww3` | Definição do modelo/grade gerada pelo `ww3_grid` |
| `wind.ww3` | Vento preprocessado pelo `ww3_prnc` (formato WW3) |
| `out_grd.ww3` | Saída bruta de campos do `ww3_shel` |
| `out_pnt.ww3` | Saída bruta de pontos do `ww3_shel` (se pontos configurados) |
| `restart.ww3` / `restartNNN.ww3` | Arquivos de restart gerados pelo `ww3_shel` |
| `log.ww3` | Log principal da execução do `ww3_shel` |
| `ww3.YYYYMM.nc` | Campos em NetCDF gerados pelo `ww3_ounf` (nome/prefixo conforme `ww3_ounf.inp`) |

Para conferir rapidamente:

```bash
ls -lh work/atlantic/out_grd.ww3 work/atlantic/log.ww3 work/atlantic/ww3.*.nc
```

---

## 8) Ajustes de performance

- **0.5°** é mais leve que 0.25°. Para teste rápido, 1.0° pode ser melhor.
- Use `NP` de acordo com CPU/RAM. Em 10 núcleos, a estimativa para 0.5° pode variar muito; meça com `time`.
- `ww3_prnc` e `ww3_ounf` geralmente rodam bem em 1 processo.
- Para produção, substitua batimetria/vento dummy por dados reais, revise time steps/CFL e bordas.

---

## 9) Problemas comuns

- **`ww3_prnc` reclama de variável/dimensão**: confira nomes em `ww3_prnc_wind.inp` e no NetCDF (`ncdump -h`).
- **Datas fora do vento**: `ww3_shel` precisa de vento cobrindo a janela.
- **Terra/mar estranho**: verifique `ZLIM/ZMIN` em `ww3_grid.inp` e o `bottom.dat` gerado.
- **MPI em container root**: já configurado `OMPI_ALLOW_RUN_AS_ROOT=1`; em ambiente real, prefira usuário não-root.
- **MONAN nativo não-lonlat**: não passe direto ao `ww3_prnc`; converta para grade regular lat-lon antes.

---

## 10) Referências úteis
- Artigos do diretório de "references"
- WW3 (NOAA-EMC): https://github.com/NOAA-EMC/WW3
- WW3 wiki: https://github.com/NOAA-EMC/WW3/wiki
- ETOPO (NOAA NCEI): https://www.ncei.noaa.gov/products/etopo-global-relief-model
- MONAN: https://github.com/monanadmin
