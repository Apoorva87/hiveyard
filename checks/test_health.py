import io
import json
from contextlib import redirect_stdout
from unittest import TestCase
from unittest.mock import patch

import health


class Health(TestCase):
    def report(self, levels, color):
        stream = io.StringIO()
        with redirect_stdout(stream):
            code = health.print_health([("service", level, "detail") for level in levels], color)
        return code, stream.getvalue()

    def test_failure_status_and_color(self):
        code, text = self.report(["FAIL", "WARN", "SKIP"], True)
        self.assertEqual(code, 1)
        self.assertIn("\033[1;31mFAIL", text)
        self.assertIn("0 OK · 1 WARN · 1 FAIL · 1 SKIP", text)
        code, text = self.report(["OK", "WARN"], False)
        self.assertEqual(code, 0)
        self.assertNotIn("\033", text)

    def test_unknown_gateway_shape_is_a_failed_check(self):
        with patch.object(health, "run", return_value="{}"):
            self.assertEqual(health.guarded(health.channel, "channel unavailable", "FAIL"),
                             ("FAIL", "channel unavailable"))

    def test_grant_requires_the_agent_and_its_exact_sources(self):
        claim = {"access": {"member": "openclaw"}, "write_source": "agent-openclaw",
                 "read_sources": ["agent-openclaw", "shared-core"]}
        with patch.object(health, "run", return_value=json.dumps(claim)):
            self.assertTrue(health.grant("openclaw"))
        claim["read_sources"].append("agent-builder")
        with patch.object(health, "run", return_value=json.dumps(claim)):
            self.assertFalse(health.grant("openclaw"))

    def test_commands_need_no_running_services(self):
        stream = io.StringIO()
        with patch("sys.argv", ["health", "--commands-only"]), patch.object(health, "run") as probe, redirect_stdout(stream):
            self.assertEqual(health.main(), 0)
        probe.assert_not_called()
        self.assertIn("./hiveyard dashboard --live", stream.getvalue())
