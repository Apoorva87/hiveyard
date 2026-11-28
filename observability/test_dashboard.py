import json
import os
import time
from datetime import datetime, timezone
from unittest.mock import patch
import tempfile
import unittest
from pathlib import Path

import dashboard


class SessionUsage(unittest.TestCase):
    def session(self, runtime, records, tail=""):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.jsonl"
            path.write_text("".join(json.dumps(r) + "\n" for r in records) + tail)
            return dashboard.read_session(path, runtime, Path("/work"))

    def test_claude_repeated_request_and_auxiliary_model(self):
        usage = dict(input_tokens=8, cache_read_input_tokens=10, output_tokens=5)
        row = dict(type="assistant", requestId="r", timestamp="2026-11-26T22:03:00Z", message=dict(model="main", usage=usage))
        model = dict(inputTokens=8, cacheReadInputTokens=10, outputTokens=5)
        state = dict(type="cost-state", modelUsage=dict(main=model, aux=dict(outputTokens=3)))
        requests, _, _ = self.session("Coordinator", [row, row, state], '{"unfinished"')
        self.assertEqual(requests["r"], dashboard.RequestUsage((8, 10, 0, 5), "main", row["timestamp"]))
        self.assertEqual(requests["aux aux"], dashboard.RequestUsage((0, 0, 0, 3), "aux", None))

    def test_codex_cumulative_and_reasoning_counts_are_excluded(self):
        meta = dict(type="session_meta", payload=dict(originator="buzz_codex_plugin", cwd="/work"))
        usage = dict(input_tokens=8, cached_input_tokens=3, output_tokens=5,
                     total_tokens=13, reasoning_output_tokens=2)
        record = dict(type="token_usage_record", payload=dict(response_id="r", usage=usage))
        cumulative = dict(type="event_msg", payload=dict(type="token_count", info=dict(total_token_usage=usage)))
        requests, _, _ = self.session("Builder", [meta, record, record, cumulative])
        self.assertEqual(requests, {"r": dashboard.RequestUsage((5, 3, 0, 5), None, None)})
        meta["payload"]["cwd"] = "/unrelated"
        self.assertIsNone(self.session("Builder", [meta, record]))

    def test_codex_model_tracks_the_usage_records_own_turn(self):
        meta = dict(type="session_meta", payload=dict(originator="buzz_codex_plugin", cwd="/work"))
        context = lambda turn, model: dict(type="turn_context", payload=dict(turn_id=turn, model=model))
        record = dict(type="token_usage_record", timestamp="2026-11-26T22:13:33Z", payload=dict(
            response_id="r", turn_id="first", usage=dict(input_tokens=3, output_tokens=2, total_tokens=5)))
        requests, _, _ = self.session("Builder", [meta, context("first", "a"), context("second", "b"), record, record])
        self.assertEqual(list(requests.values()), [dashboard.RequestUsage((3, 0, 0, 2), "a", record["timestamp"])])

    def test_local_time_buckets_and_undated_totals(self):
        self.addCleanup(time.tzset)
        with patch.dict(os.environ, TZ="America/Los_Angeles"):
            time.tzset()
            end = datetime(2026, 11, 2, 20, 15, tzinfo=timezone.utc).timestamp()
            history = dashboard.UsageHistory(end)
            history.add("2026-11-01T08:05:00Z", "a", 20, 2)
            history.add("2026-11-01T09:05:00Z", "a", 30, 4)
            history.add("2026-11-01T09:25:00Z", "a", 10, 3)
            history.add(None, "</script>", 7, 4)
            history.add("bad time", None, 3, 1)
            history.add(history.start - 1, "old", 8, 8)
            history.add(end + 1, "future", 8, 8)
            encoded = history.json()
            self.assertNotIn("</script>", encoded)
            result = json.loads(encoded)
            self.assertEqual(result["points"], [
                ["2026-11-01", 1, "a", 20, 2], ["2026-11-01", 2, "a", 40, 7]])
            self.assertEqual(result["undated"], [["</script>", 7, 4], ["Unreported model", 3, 1]])
            self.assertEqual(len(result["days"]), 30)
            self.assertEqual(len(result["days"][-1]["hours"]), 13)
            hours = result["days"][-2]["hours"]
            self.assertEqual(len(hours), 25)
            self.assertNotEqual(hours[1], hours[2])

    def test_field_escaping(self):
        self.assertNotIn("<script>", dashboard.detail("<script>", "<script>", dashboard.note("<script>")))


if __name__ == "__main__":
    unittest.main()
