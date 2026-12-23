#!/usr/bin/env bash
# Streams JstMusic's log from a USB-connected iPhone, with identifiers redacted.
# Usage: scripts/ios-logs.sh [output-file]
set -euo pipefail

for tool in idevicesyslog idevice_id; do
  command -v "$tool" >/dev/null || { echo "$tool not found: install libimobiledevice" >&2; exit 1; }
done
[[ -n "$(idevice_id -l)" ]] || { echo "No iPhone detected over USB" >&2; exit 1; }

# YTMiOS is the app's executable name. Device IDs, IPs, emails and URL queries are masked.
stdbuf -oL idevicesyslog -p YTMiOS | sed -u -E \
  -e 's/[0-9A-Fa-f]{8}-?[0-9A-Fa-f]{16,32}/<ID>/g' \
  -e 's/([0-9]{1,3}\.){3}[0-9]{1,3}/<IP>/g' \
  -e 's/[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,}/<EMAIL>/g' \
  -e 's#(https?://[^ ?]+)\?[^ ]*#\1?<redacted>#g' \
  | tee "${1:-/dev/null}"
