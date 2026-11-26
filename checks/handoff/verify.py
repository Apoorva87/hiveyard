#!/usr/bin/env python3
"""Check the builder's returned artifact against the shared, public fixture."""
import argparse
import hashlib
from collections import Counter
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("artifact", type=Path, help="returned summary.tsv")
args = parser.parse_args()
events = Path(__file__).with_name("events.txt").read_text().splitlines()
counts = Counter(events)
expected = "event\tcount\n" + "".join(f"{event}\t{counts[event]}\n" for event in sorted(counts))
actual = args.artifact.read_bytes()
if actual != expected.encode("utf-8"):
    raise SystemExit("FAIL: expected a TSV header and sorted counts for the entire fixture, ending with LF")
print(f"PASS  {hashlib.sha256(actual).hexdigest()}  {args.artifact.name}")
