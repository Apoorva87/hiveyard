import json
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
        row = dict(type="assistant", requestId="r", message=dict(model="main", usage=usage))
        model = dict(inputTokens=8, cacheReadInputTokens=10, outputTokens=5)
        state = dict(type="cost-state", modelUsage=dict(main=model, aux=dict(outputTokens=3)))
        requests, _, _ = self.session("Coordinator", [row, row, state], '{"unfinished"')
        self.assertEqual(requests, {"r": (8, 10, 0, 5), "aux aux": (0, 0, 0, 3)})

    def test_codex_cumulative_and_reasoning_counts_are_excluded(self):
        meta = dict(type="session_meta", payload=dict(originator="buzz_codex_plugin", cwd="/work"))
        usage = dict(input_tokens=8, cached_input_tokens=3, output_tokens=5,
                     total_tokens=13, reasoning_output_tokens=2)
        record = dict(type="token_usage_record", payload=dict(response_id="r", usage=usage))
        cumulative = dict(type="event_msg", payload=dict(type="token_count", info=dict(total_token_usage=usage)))
        requests, _, _ = self.session("Builder", [meta, record, record, cumulative])
        self.assertEqual(requests, {"r": (5, 3, 0, 5)})
        meta["payload"]["cwd"] = "/unrelated"
        self.assertIsNone(self.session("Builder", [meta, record]))

    def test_field_escaping(self):
        self.assertNotIn("<script>", dashboard.detail("<script>", "<script>", dashboard.note("<script>")))


if __name__ == "__main__":
    unittest.main()
