#!/bin/bash
# Builds and runs every engine test section side by side. Exits non-zero if any fails. -q prints only problems and timings.
set -uo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product EngineTests 2>&1 | grep -E "error:|Build complete" || true
OUT=$(mktemp -d); RC=0; SECTIONS=(beat tempo meters automation routing record rate44 rate48 rate96 behaviour visuals load); PIDS=()
for s in "${SECTIONS[@]}"; do .build/release/EngineTests "$s" > "$OUT/$s" 2>&1 & PIDS+=("$!"); done
for i in "${!SECTIONS[@]}"; do
  s=${SECTIONS[$i]}; wait "${PIDS[$i]}" || { RC=1; echo "== $s FAILED"; }
  if [[ "${1:-}" == -q ]]; then grep -E "FAIL|blows|heaviest|core|real time" "$OUT/$s"; else cat "$OUT/$s"; fi
done
rm -rf "$OUT"; [[ $RC == 0 ]] && echo "All sections passed."; exit $RC
