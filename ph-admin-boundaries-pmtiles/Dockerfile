# syntax=docker/dockerfile:1

ARG GDAL_TAG=ubuntu-small-latest

# ---------------------------------------------------------------------------
# Stage 1: compile tippecanoe (provides `tippecanoe` and `tile-join`).
# Throwaway stage: the compiler toolchain never reaches the final image.
# ---------------------------------------------------------------------------
FROM ghcr.io/osgeo/gdal:${GDAL_TAG} AS tippecanoe-build

ARG TIPPECANOE_VERSION=2.79.0

RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    build-essential libsqlite3-dev zlib1g-dev git ca-certificates \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/tippecanoe
RUN git clone --depth 1 --branch "${TIPPECANOE_VERSION}" https://github.com/felt/tippecanoe.git . \
  && make -j"$(nproc)" \
  && make install PREFIX=/opt/tippecanoe

# ---------------------------------------------------------------------------
# Stage 2: runtime image. GDAL (ogr2ogr/ogrinfo, with the OpenFileGDB driver
# for the .gdb source) + tippecanoe + the pmtiles CLI.
# ---------------------------------------------------------------------------
FROM ghcr.io/osgeo/gdal:${GDAL_TAG}

ARG PMTILES_VERSION=1.31.2
# Set automatically by BuildKit: amd64 | arm64
ARG TARGETARCH

# Runtime libraries for tippecanoe, plus curl/unzip for the download stage
RUN apt-get update \
  && apt-get install -y --no-install-recommends curl ca-certificates unzip libsqlite3-0 zlib1g \
  && rm -rf /var/lib/apt/lists/*

# tippecanoe and tile-join built in stage 1
COPY --from=tippecanoe-build /opt/tippecanoe/bin/ /usr/local/bin/

# pmtiles CLI (prebuilt Go binary)
RUN case "${TARGETARCH:-$(uname -m)}" in \
      amd64|x86_64)  ARCH=x86_64 ;; \
      arm64|aarch64) ARCH=arm64 ;; \
      *) echo "unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/protomaps/go-pmtiles/releases/download/v${PMTILES_VERSION}/go-pmtiles_${PMTILES_VERSION}_Linux_${ARCH}.tar.gz" \
    | tar -xz -C /usr/local/bin pmtiles \
  && pmtiles version

WORKDIR /data
ENTRYPOINT ["/bin/bash"]
