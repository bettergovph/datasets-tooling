#!/usr/bin/env bash
#
# Convert the OCHA COD-AB Philippines administrative boundaries geodatabase to
# a single PMTiles file with one named layer per admin level (adm0-adm4).
#
# Stages:
#   1. Download: fetch the geodatabase ZIP from HDX into source/. An existing
#      file is skipped (checkpoint); a partial download is resumed.
#   2. Validate: confirm the ZIP opens as a geodatabase and has every layer
#      this script reads.
#   3. Convert: one process per admin level, each streaming ogr2ogr (GeoJSONSeq)
#      straight into tippecanoe. No intermediate GeoJSON is written to disk.
#      Each layers/<layer>.pmtiles is a checkpoint; re-running skips it.
#   4. Merge: tile-join combines the per-level archives into one file.
#   5. Verify: `pmtiles verify` and `pmtiles show` on the output.
#
# Run inside the ph-admin-boundaries-pmtiles Docker container with the project
# root at /data:
# `docker run --rm -v $(pwd):/data ph-admin-boundaries-pmtiles gdb_to_pmtiles.sh`

set -euo pipefail

WORKDIR="/data"
SRCDIR="$WORKDIR/source"
LAYERDIR="$WORKDIR/layers"
OUTPUT="$WORKDIR/ph_admin_boundaries.pmtiles"

GDB_URL="https://data.humdata.org/dataset/caf116df-f984-4deb-85ca-41b349d3f313/resource/3fa0dbcf-e07d-4506-9821-ba15baa6da07/download/phl_admin_boundaries.gdb.zip"
GDB_ZIP="$SRCDIR/phl_admin_boundaries.gdb.zip"
GDB="/vsizip/$GDB_ZIP"

cd "$WORKDIR"
mkdir -p "$SRCDIR" "$LAYERDIR"

# Stage 1: Download
#
# Downloads to <file>.part and renames on success, so an interrupted run never
# leaves a truncated file that looks complete. `-C -` resumes a partial file.
echo "[stage1] Downloading source geodatabase..."

if [ -f "$GDB_ZIP" ]; then
  echo "[skip] $(basename "$GDB_ZIP") (already exists)" >&2
else
  echo "[get]  $GDB_URL" >&2
  curl -fSL --retry 3 -C - -o "$GDB_ZIP.part" "$GDB_URL"
  mv "$GDB_ZIP.part" "$GDB_ZIP"
fi

# Stage 2: Validate
echo "[stage2] Validating source layers..."

for src in phl_admin0 phl_admin1 phl_admin2 phl_admin3 phl_admin4; do
  if ! ogrinfo -so "$GDB" "$src" > /dev/null 2>&1; then
    echo "[error] layer '$src' not found in $(basename "$GDB_ZIP")" >&2
    exit 1
  fi
  echo "[ok]   $src" >&2
done

# Stage 3: Convert each admin level
#
# Arguments: <output layer> <source layer> <min zoom> <max zoom>
#
# Every source attribute is kept (no ogr2ogr -select): names in all languages,
# parent names and pcodes, language codes, area, centroids, iso codes and the
# valid_on / valid_to / version fields. Null values (such as an open-ended
# valid_to) are omitted from the tiles by tippecanoe.
#
# ogr2ogr flags:
#   -mapFieldType Date=String    GeoJSON has no date type; keep valid_on and
#                                valid_to as YYYY/MM/DD strings
#   -lco COORDINATE_PRECISION=7  ~1 cm; the default of 15 digits only bloats
#                                the stream.
#
# tippecanoe flags:
#   --detect-shared-borders  simplify the border between two polygons once, so
#                            neighbouring areas keep matching edges at low zooms
#   --no-tile-size-limit     never drop features; a missing area would leave a
#                            hole in the map
process_layer() {
  local name="$1" src="$2" minz="$3" maxz="$4"
  local out="$LAYERDIR/$name.pmtiles"
  # tippecanoe picks the output format from the extension, so the temporary
  # file must still end in .pmtiles (a `.tmp` suffix would write MBTiles).
  local tmp="$LAYERDIR/$name.tmp.pmtiles"

  if [ -f "$out" ]; then
    echo "[skip] $name (already exists: $out)" >&2
    return
  fi

  echo "[start] $name ($src, z$minz-z$maxz)" >&2

  ogr2ogr -f GeoJSONSeq /vsistdout/ "$GDB" "$src" \
    -mapFieldType Date=String \
    -lco COORDINATE_PRECISION=7 \
  | tippecanoe -o "$tmp" \
      --force \
      --no-progress-indicator \
      -Z"$minz" -z"$maxz" \
      --detect-shared-borders \
      --no-tile-size-limit \
      -l "$name" \
      2>&1 | sed "s/^/[$name] /" >&2

  mv "$tmp" "$out"
  echo "[done] $name -> $out" >&2
}

echo "[stage3] Converting admin levels in parallel..."

process_layer adm0 phl_admin0 0 6 &
pids=($!)
process_layer adm1 phl_admin1 0 7 &
pids+=($!)
process_layer adm2 phl_admin2 4 9 &
pids+=($!)
process_layer adm3 phl_admin3 6 11 &
pids+=($!)
process_layer adm4 phl_admin4 8 14 &
pids+=($!)

# `wait` on each pid so a failed layer fails the script instead of being ignored
for pid in "${pids[@]}"; do
  wait "$pid" || { echo "[error] a layer failed (pid $pid)" >&2; exit 1; }
done
echo "[stage3] All layers complete."

# Stage 4: Merge
#
# -pk  skips tile-join's default 500 KB tile size limit.
# -f   overwrites an existing output file.
# -n/-N/-A  set the output's name, description and attribution metadata.
echo "[stage4] Merging layers with tile-join..."

tile-join -o "$OUTPUT" -f -pk \
  -n "Philippines Administrative Boundaries (COD-AB) PMTiles: 5 Layers" \
  -N "OCHA COD-AB Philippines subnational boundaries, version 03: country, region, province, municipality and barangay (adm0-adm4)" \
  -A "OCHA Philippines; OCHA Field Information Services; HDX. CC BY 3.0 IGO. Adapted from https://data.humdata.org/dataset/cod-ab-phl (converted to vector tiles; not endorsed by OCHA)" \
  "$LAYERDIR"/adm0.pmtiles \
  "$LAYERDIR"/adm1.pmtiles \
  "$LAYERDIR"/adm2.pmtiles \
  "$LAYERDIR"/adm3.pmtiles \
  "$LAYERDIR"/adm4.pmtiles

echo ""
echo "[done] Output: $OUTPUT"

# Stage 5: Verify the output
echo "[stage5] Verifying output..."
pmtiles verify "$OUTPUT"
pmtiles show "$OUTPUT"
