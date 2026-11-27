#!/bin/sh
# Keep operator diagnostics separate from command output consumed by scripts.
# Statuses: pass fail gap step wait ask warn. gap is informational and never fails a command.
report() { printf '%-4s  %-9s %s\n' "$1" "$2" "$3" >&2; }
