#!/bin/bash
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '%s' "$POPCLIP_TEXT" > "$tmp/selection.txt"
# Deliver as a Services request, preserving arbitrary Unicode and multiple lines.
exec_path=$(osascript -e 'POSIX path of (path to application id "com.yomoss.9notes")')
"$exec_path/Contents/Helpers/Collect" "$tmp/selection.txt"
