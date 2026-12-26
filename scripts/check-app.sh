#!/bin/bash
# Runs the real app, hidden: audio I/O first by itself, since it is timed, then the rest side by side. Tempo records, so it has the first device to itself.
# usage: scripts/check-app.sh [--all-plugins]     Override the loopback devices with IO_DEVICE and PAGE_DEVICE.
cd "$(dirname "$0")/.."; swift build -c release --product Thruput 2>&1 | grep -E "error:" && exit 1
O="$PWD/build/check"; rm -rf "$O"; B=.build/release/Thruput; RC=0; PIDS=()
for p in ${PART:-io pages visuals claude stems tempo}; do   # PART="pages claude" runs only those
  [ $p = io ] || [ $p = tempo ] && D="${IO_DEVICE:-Pro Tools Audio Bridge 64}" || D="${PAGE_DEVICE:-Pro Tools Audio Bridge 16}"
  mkdir -p "$O/$p"; $B --self-check "$O/$p" "$D" $p $1 > "$O/$p.txt" 2>&1 & PIDS+=($!)
  [ $p = io ] && { wait $! || RC=1; PIDS=(); }
done
for i in ${PIDS[@]+"${PIDS[@]}"}; do wait $i || RC=1; done; cat "$O"/*.txt; exit $RC
