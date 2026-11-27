"""Operator diagnostics. Evidence and IDs stay on stdout."""
import sys

# Statuses: pass fail gap step wait ask warn. gap is informational and never fails a command.


def report(status, component, message):
    print(f"{status:4}  {component:9} {message}", file=sys.stderr, flush=True)
