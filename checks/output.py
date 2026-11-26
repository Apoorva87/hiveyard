"""Operator diagnostics. Evidence and IDs stay on stdout."""
import sys


def report(status, component, message):
    print(f"{status:4}  {component:9} {message}", file=sys.stderr, flush=True)
