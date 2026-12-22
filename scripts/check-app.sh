#!/bin/bash
# Runs the real app, hidden, against two loopback devices at once: audio I/O on one, page pictures on the other.
# usage: scripts/check-app.sh [--all-plugins]     Override the devices with IO_DEVICE and PAGE_DEVICE.
cd "$(dirname "$0")/.."; swift build -c release --product Thruput 2>&1 | grep -E "error:" && exit 1
O="$PWD/build/check"; rm -rf "$O"; mkdir -p "$O/io" "$O/pages"; B=.build/release/Thruput
# PART=pages or PART=io runs one half
[ "$PART" != pages ] && $B --self-check "$O/io" "${IO_DEVICE:-Pro Tools Audio Bridge 64}" io > "$O/io.txt" 2>&1 & [ "$PART" != pages ] && A=$!
[ "$PART" != io ] && $B --self-check "$O/pages" "${PAGE_DEVICE:-Pro Tools Audio Bridge 16}" pages $1 > "$O/pages.txt" 2>&1 & [ "$PART" != io ] && P=$!
a=0; p=0; [ -n "$A" ] && { wait $A; a=$?; }; [ -n "$P" ] && { wait $P; p=$?; }; cat "$O"/*.txt; exit $((a + p))
