#!/bin/sh
# Keep operator diagnostics separate from command output consumed by scripts.
report() { printf '%-4s  %-9s %s\n' "$1" "$2" "$3" >&2; }
