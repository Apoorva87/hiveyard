#!/usr/bin/env python3
"""Send one synthetic span to local Jaeger, or look up a previous smoke span."""
import argparse
import json
import re
import secrets
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

NAME = "hiveyard-storage-check"


def wait_for_query():
    for _ in range(30):
        try:
            with urlopen("http://127.0.0.1:16686/api/v3/services", timeout=1) as response:
                services = json.load(response)
                # Jaeger's protobuf JSON can omit the empty services list.
                if isinstance(services, dict) and (
                    not services or isinstance(services.get("services"), list)
                ):
                    return
        except (URLError, ValueError, TimeoutError):
            pass
        time.sleep(0.5)
    raise SystemExit("Local Jaeger query service is unavailable.")


def send(trace_id):
    now = time.time_ns()
    payload = {"resourceSpans": [{
        "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": NAME}}]},
        "scopeSpans": [{"scope": {"name": NAME}, "spans": [{
            "traceId": trace_id, "spanId": secrets.token_hex(8), "name": NAME,
            "startTimeUnixNano": str(now - 1000), "endTimeUnixNano": str(now),
        }]}],
    }]}
    request = Request("http://127.0.0.1:4318/v1/traces", data=json.dumps(payload).encode(),
                      headers={"Content-Type": "application/json"})
    with urlopen(request, timeout=3) as response:
        rejected = json.load(response).get("partialSuccess", {}).get("rejectedSpans", 0)
        if int(rejected):
            raise SystemExit("Jaeger rejected the synthetic span.")


def lookup(trace_id):
    for _ in range(20):
        # Jaeger UI reads the JSON query endpoint. Batch export can delay indexing.
        try:
            with urlopen("http://127.0.0.1:16686/api/traces/" + trace_id, timeout=3) as response:
                data = json.load(response).get("data") or []
            if any(span.get("traceID") == trace_id and span.get("operationName") == NAME
                   for trace in data for span in trace.get("spans", [])):
                return
        except HTTPError as error:
            if error.code != 404:
                raise
        time.sleep(0.5)
    raise SystemExit("Jaeger query could not find the expected span.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace_id", nargs="?", help="look up this existing trace without sending again")
    args = parser.parse_args()
    trace_id = args.trace_id or secrets.token_hex(16)
    if not re.fullmatch("[0-9a-f]{32}", trace_id):
        parser.error("expected a 32-character lowercase hex trace ID")
    try:
        wait_for_query()
        if args.trace_id is None:
            send(trace_id)
        lookup(trace_id)
    except (URLError, OSError, ValueError) as error:
        raise SystemExit(f"Local Jaeger check failed: {error}")
    print(trace_id)
