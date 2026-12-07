# ph-admin-boundaries-pmtiles

Converts the OCHA COD-AB Philippines administrative boundaries into a single
[PMTiles](https://docs.protomaps.com/pmtiles/) file with one layer per admin level.

The converted dataset is published on Hugging Face:
[bettergovph/ph-admin-boundaries-pmtiles](https://huggingface.co/datasets/bettergovph/ph-admin-boundaries-pmtiles).

## Output

`ph_admin_boundaries.pmtiles` (~126 MB), vector tiles (`mvt`), zoom 0–14, bounds ~114.3–126.6°E, 4.6–21.1°N.

| Layer | Level | Features | Zoom | Attributes |
|---|---|---|---|---|
| `adm0` | Country | 1 | 0–6 | `adm0_name`, `adm0_pcode`, `iso2`, `iso3`, `area_sqkm`, `lang` |
| `adm1` | Region | 17 | 0–7 | `adm1_name`, `adm1_pcode`, `adm0_name`, `adm0_pcode`, `area_sqkm`, `center_lat`, `center_lon`, `lang` |
| `adm2` | Province | 88 | 4–9 | `adm2_name`, `adm2_pcode`, `adm1_*`, `adm0_*` (name and pcode), `area_sqkm`, `center_lat`, `center_lon`, `lang` |
| `adm3` | Municipality / city | 1,642 | 6–11 | `adm3_name`, `adm3_pcode`, `adm3_ref_name`, `adm2_*`, `adm1_*`, `adm0_*` (name and pcode), `area_sqkm`, `center_lat`, `center_lon`, `lang` |
| `adm4` | Barangay | 42,048 | 8–14 | `adm4_name`, `adm4_pcode`, `adm4_ref_name`, `adm3_*`, `adm2_*`, `adm1_*`, `adm0_*` (name and pcode), `area_sqkm`, `center_lat`, `center_lon`, `lang` |

Every layer also carries `valid_on` (`YYYY/MM/DD` string), `version`, and `valid_to` where the source has a value. In
this release `valid_on` is `2025/02/13` (`2018/03/26` for `adm0`) and `version` is `v03`. `valid_to` is empty for every area except the country.

All source attributes are kept; none are filtered out. The source also defines alternate-language names
(`*_name1`–`*_name3`) and `lang1`–`lang3`, but they are empty for every feature in this release, and tippecanoe omits
null values from tiles, so they do not appear in the output. The same applies to `center_lat` and `center_lon` on `adm0`.
If a future release fills them in, they come through without any change to the script. The source's `phl_adminlines`
and `phl_adminpoints` layers are not converted.

The archive-level metadata (name, description, attribution, bounds, zoom range) is set at merge time and described in
[Stage 4](#stage-4-merge).

Each layer only appears from its minimum zoom, so a map shows country and region boundaries when zoomed out and adds
finer levels as you zoom in. Above a layer's maximum zoom, clients overzoom its tiles.

## Usage

```bash
cd ph-admin-boundaries-pmtiles

# Build the image
docker build -t ph-admin-boundaries-pmtiles .

# Download, validate, convert, merge and verify
docker run --rm -v $(pwd):/data ph-admin-boundaries-pmtiles gdb_to_pmtiles.sh
```

The script writes:

- `source/` — the downloaded geodatabase ZIP (361 MB)
- `layers/` — one PMTiles file per admin level (checkpoints)
- `ph_admin_boundaries.pmtiles` — the merged output

The full run takes a couple of minutes plus the download. Files are created by the container, so they are owned by
root on Linux.

## How it works

### Stage 1: Download

Downloads `phl_admin_boundaries.gdb.zip` from HDX into `source/`.

- An existing file is skipped (checkpoint)
- The download goes to `<file>.part` and is renamed on success, so an interrupted run never leaves a truncated file
- `curl -C -` resumes a partial `.part` file

### Stage 2: Validate

Checks that the ZIP opens as a geodatabase and contains the layers `phl_admin0` to `phl_admin4`.

### Stage 3: Convert

One process per admin level, run in parallel. Each streams `ogr2ogr` (GeoJSONSeq, read straight from the ZIP through
`/vsizip`) into `tippecanoe`, with no intermediate GeoJSON on disk.

- No `ogr2ogr -select`, so every source attribute is carried into the tiles (empty ones are dropped as nulls)
- `-mapFieldType Date=String` — GeoJSON has no date type
- `-lco COORDINATE_PRECISION=7` — about 1 cm, instead of 15 digits
- `tippecanoe --detect-shared-borders` — simplifies the border between two polygons once, so neighbouring areas keep
  matching edges at low zooms
- `tippecanoe --no-tile-size-limit` — never drops features, because a missing area would leave a hole in the map

Each `layers/<layer>.pmtiles` is a checkpoint; re-running skips any layer whose file already exists. tippecanoe picks
its output format from the file extension, so the temporary file is named `<layer>.tmp.pmtiles`.

### Stage 4: Merge

`tile-join` combines the five archives into one file, with one tile per z/x/y that holds every layer present at that
address. `pmtiles merge` cannot be used because the layers share tile addresses (see
[ph-osm-pmtiles](../ph-osm-pmtiles/)). `-pk` skips the default 500 KB tile size limit.

`-n`, `-N` and `-A` set the archive's `name`, `description` and `attribution` metadata (license and "not endorsed by
OCHA" notice). tile-join also records `vector_layers` (fields per layer), `tilestats`, `bounds` and `generator_options`.

### Stage 5: Verify

`pmtiles verify` and `pmtiles show` run on the output.

## Docker image

[`Dockerfile`](Dockerfile) is a two-stage build on `ghcr.io/osgeo/gdal` (`ubuntu-small-latest`):

- **Stage 1** compiles tippecanoe `2.79.0` and is discarded, so the compiler toolchain is not in the final image
- **Stage 2** is the GDAL image plus `curl`, `unzip`, the tippecanoe binaries and the `pmtiles` CLI `1.31.2` (picks
  `x86_64` or `arm64` automatically)

Versions are build arguments:

```bash
docker build -t ph-admin-boundaries-pmtiles \
  --build-arg PMTILES_VERSION=1.31.2 \
  --build-arg TIPPECANOE_VERSION=2.79.0 .
```

## Resuming an interrupted run

Re-run the same command. The download resumes or is skipped, and finished layers are not rebuilt. To rebuild one layer,
delete it first:

```bash
rm layers/adm4.pmtiles
docker run --rm -v $(pwd):/data ph-admin-boundaries-pmtiles gdb_to_pmtiles.sh
```

The merge always runs again.

## Verifying the output

Verification runs at the end of the script. To run it manually:

```bash
docker run --rm -v $(pwd):/data ph-admin-boundaries-pmtiles -c \
  "pmtiles verify /data/ph_admin_boundaries.pmtiles && pmtiles show /data/ph_admin_boundaries.pmtiles"
```

List the layers and fields:

```bash
docker run --rm -v $(pwd):/data ph-admin-boundaries-pmtiles -c \
  "pmtiles show --metadata /data/ph_admin_boundaries.pmtiles"
```

## Known quirks

- **Warnings during merge** — `Warning: mismatched maxzooms: 9 in …adm2… vs previous 7` and similar are expected. Each
  layer has its own max zoom by design.
- **GDAL warning** — `organizePolygons() received a polygon with more than 100 parts` is harmless. It appears five
  times (once for `adm0`, twice for `adm1`, once each for `adm2` and `adm3`), from polygons made of many islands.
  `adm4` does not trigger it.
- **Feature counts** — the HDX description lists 11,920 admin 4 areas, but the geodatabase has 42,048, which matches
  the current barangay count. Counts in the table above come from the data.
- **Inherited metadata** — `generator_options` in the output lists every per-layer tippecanoe command.
- **`valid_to`** — present only on `adm0`, because it is null for every other area.
- **File size** — keeping every attribute makes the file about 35% larger than a trimmed build (~126 MB vs ~93 MB), almost
  all of it in `adm4`, where the attributes repeat on each of the 42,048 barangay features and in every tile they touch.
- **`tilestats` counts** — these count features per tile, so a feature split across tiles is counted more than once and
  the totals exceed the feature counts in the table above.

## Data source and license

Original data: [Philippines — Subnational Administrative Boundaries
(COD-AB)](https://data.humdata.org/dataset/cod-ab-phl), version 03, contributed by
[OCHA Philippines](https://data.humdata.org/organization/ocha-philippines), quality assured and published by
[OCHA Field Information Services](https://data.humdata.org/organization/ocha-fiss) and
[HDX](https://data.humdata.org/organization/hdx). Source file:
[`phl_admin_boundaries.gdb.zip`](https://data.humdata.org/dataset/caf116df-f984-4deb-85ca-41b349d3f313/resource/3fa0dbcf-e07d-4506-9821-ba15baa6da07/download/phl_admin_boundaries.gdb.zip).

The data is licensed under [Creative Commons Attribution for Intergovernmental Organisations (CC BY 3.0
IGO)](https://creativecommons.org/licenses/by/3.0/igo/), and so is this converted dataset.
