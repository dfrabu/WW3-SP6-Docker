# WAVEWATCH III (WW3) com pacote físico ST6, NetCDF e MPI
# Build: docker compose -f docker-file.yml build
# Ref: https://github.com/NOAA-EMC/WW3
#
# Observação: WW3 6.07.x usa o build legado (w3_setup/w3_make), não CMake.
# O comp.Gnu padrão do WW3 6.07.1 já usa -O3.

FROM ubuntu:22.04

ARG DEBIAN_FRONTEND=noninteractive
ARG WW3_VERSION=6.07.1
# Switches de compilação. ST6 = pacote de termos fonte observation-based.
# DIST MPI = execução paralela por MPI; NC4 = saída NetCDF4.
# OBS: WW3 6.07.x exige switch de compilador (F90).
ARG WW3_SWITCH="F90 NOGRB NC4 DIST MPI PR3 UQ FLX4 LN1 ST6 STAB0 NL1 BT4 DB1 MLIM TR0 BS0 IC0 IS0 REF1 WNT2 WNX1 RWND CRT1 CRX1 XX0 O0 O1 O2 O3 O4 O5 O6 O7 O14 O15"

ENV WW3_DIR=/opt/ww3 \
    WWATCH3_DIR=/opt/ww3/model \
    WWATCH3_NETCDF=NC4 \
    NETCDF_CONFIG=/usr/bin/nc-config \
    PATH=/opt/ww3/model/bin:/opt/ww3/model/exe:${PATH} \
    OMPI_ALLOW_RUN_AS_ROOT=1 \
    OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1

# Instala dependências de sistema/bibliotecas antes da compilação
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    csh \
    curl \
    gfortran \
    git \
    m4 \
    make \
    perl \
    pkg-config \
    zlib1g-dev \
    libhdf5-dev \
    libhdf5-openmpi-dev \
    libnetcdf-dev \
    libnetcdff-dev \
    netcdf-bin \
    openmpi-bin \
    libopenmpi-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt

# Clona a versão escolhida do WW3
RUN git clone --depth 1 --branch ${WW3_VERSION} https://github.com/NOAA-EMC/WW3.git ww3

# Garante compilação com -O3 e compatibilidade gfortran>=10/MPI no comp.Gnu
RUN sed -i 's/-O2/-O3/g; s/-fconvert=big-endian/-fconvert=big-endian -fallow-argument-mismatch/g' \
    /opt/ww3/model/bin/comp.Gnu

# Corrige comp/link para NC4 + MPI no WW3 6.07.1:
# - comp: usa nf-config --fflags/--flibs para incluir NetCDF-Fortran e libs
# - link: usa nf-config --flibs (ou nc-config --libs) ao linkar
RUN set -eux; \
    perl -0pi -e 's/  # netcdf include dir\n  if \[ "\$netcdf_compile" = '\''yes'\'' \]\n  then\n    case \$WWATCH3_NETCDF in\n      NC3\) opt="\$opt -I\$NETCDF_INCDIR" ;;\n      NC4\) if \[ "\$mpi_mod" = '\''no'\'' \]; then comp="`\$NETCDF_CONFIG --fc`"; fi\n           opt="\$opt -I`\$NETCDF_CONFIG --includedir`" ;;\n    esac\n  fi/  # netcdf include dir\n  if [ "\$netcdf_compile" = '\''yes'\'' ]\n  then\n    case \$WWATCH3_NETCDF in\n      NC3) opt="\$opt -I\$NETCDF_INCDIR" ;;\n      NC4)\n        if [ "\$mpi_mod" = '\''no'\'' ]; then comp="`\$NETCDF_CONFIG --fc`"; fi\n        if command -v nf-config >\/dev\/null 2>&1; then\n          opt="\$opt `nf-config --fflags`"\n          libs="`nf-config --flibs`"\n        else\n          opt="\$opt -I`\$NETCDF_CONFIG --includedir`"\n          libs="`\$NETCDF_CONFIG --libs`"\n        fi\n        ;;\n    esac\n  fi/' /opt/ww3/model/bin/comp.Gnu; \
    perl -0pi -e 's/  opt="\$opt \$ESMF_F90COMPILEPATHS"\n  opt="\$opt \$EXTRA_COMP_OPTIONS"/  opt="\$opt \$ESMF_F90COMPILEPATHS"\n  opt="\$opt \$EXTRA_COMP_OPTIONS"\n\n  export libs/' /opt/ww3/model/bin/comp.Gnu; \
    perl -0pi -e 's/  # netcdf lib dir\n  if \[ "\$netcdf_compile" = '\''yes'\'' \]\n  then\n    case \$WWATCH3_NETCDF in\n      NC3\) libs="\$libs -L\$NETCDF_LIBDIR -lnetcdf" ;;\n      NC4\) libs="\$libs `\$NETCDF_CONFIG --libs`" ;;\n    esac\n  fi/  # netcdf lib dir\n  if [ "\$netcdf_compile" = '\''yes'\'' ]\n  then\n    case \$WWATCH3_NETCDF in\n      NC3) libs="\$libs -L\$NETCDF_LIBDIR -lnetcdf" ;;\n      NC4)\n        if command -v nf-config >\/dev\/null 2>&1; then\n          libs="\$libs `nf-config --flibs`"\n        else\n          libs="\$libs `\$NETCDF_CONFIG --libs`"\n        fi\n        ;;\n    esac\n  fi/' /opt/ww3/model/bin/link.Gnu

# Configura e compila WW3 (build legado)
# - w3_setup prepara ambiente, auxiliares, comp/link e switch
# - w3_make compila os programas padrão (inclui ww3_ounf quando NC4 está ativo)
RUN printf '%s\n' "${WW3_SWITCH}" > /opt/ww3/model/bin/switch_ST6_custom && \
    cd /opt/ww3 && \
    ./model/bin/w3_setup ./model -c Gnu -s ST6_custom -q && \
    ./model/bin/w3_make

# Diretório de trabalho para os casos de simulação
WORKDIR /work

CMD ["/bin/bash"]
