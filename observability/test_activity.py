import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from activity import Activity, Session, native_activity, native_sessions, session_panels
from dashboard_live import Live, terminal_script


class ActivityTest(unittest.TestCase):
    def test_room_scope_and_metadata(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            workspace = root / ".local/handoff/builder"
            workspace.mkdir(parents=True)
            room = "00000000-0000-4000-8000-000000000001"
            sid = "00000000-0000-4000-8000-000000000002"
            binding = root / ("buzz.codex.sessions.v18%3A" + "a"*64)
            data = dict(threadId=sid, workspace=str(workspace), at=1000)
            binding.write_text(json.dumps({json.dumps([room, "b"*64]):data,
                                           json.dumps(["another-relay-room"]):data}))
            rollouts = root / "codex-home/sessions/2026/01/01"
            rollouts.mkdir(parents=True)
            path = rollouts / ("rollout-day-" + sid + ".jsonl")
            records = [dict(type="event_msg", payload=dict(type="task_started")),
                       dict(type="response_item",payload=dict(type="function_call",call_id="c",arguments="private args")),
                       dict(type="event_msg", payload=dict(type="turn_aborted"))]
            path.write_text("".join(json.dumps(r)+"\n" for r in records) + '{"partial":')
            with patch("activity.STATE",root), patch("activity.BUZZ",root):
                rows = native_sessions({room:"demo"},root,set())
            self.assertEqual(len(rows),1)
            self.assertEqual(rows[0].status,"Turn interrupted")
            self.assertEqual(rows[0].workspace,workspace)
            self.assertIn("1 without a recorded result", rows[0].info)
            self.assertNotIn("private args", session_panels(rows,{},live=True))

    def test_openclaw_context_and_multiple_sessions_same_room(self):
        room = "00000000-0000-4000-8000-000000000001"
        first = dict(key="agent:main:buzz:group:buzz:"+room, sessionId=room, updatedAt=1000,
                     contextTokens=100, totalTokens=25, totalTokensFresh=True, status="done")
        other = dict(first, sessionId=room[:-1]+"2", totalTokensFresh=False, status="failed")
        with patch("activity.run",return_value=json.dumps([room,"demo"])), patch("activity.native_sessions",return_value=[]), patch("activity.openclaw",return_value={"sessions":[first,other]}):
            rows,gaps = Activity(Path("/work")).collect()
        self.assertFalse(gaps)
        self.assertEqual(len(rows),2)
        self.assertIn("25%",rows[0].info)
        self.assertNotIn("context",rows[1].info)
        self.assertIn("2 sessions",session_panels(rows,gaps))

    def test_guest_desktop_and_control_ui_share_the_viewer(self):
        with TemporaryDirectory() as tmp:
            live = Live(Path(tmp), Path(tmp))
            base = "http://127.0.0.1:41234/"
            with patch.object(live, "open_viewer", return_value=base):
                self.assertEqual(live.launch({"action": "interactive-desktop"}), {"url": base + "focus/desktop/source/gateway"})
                self.assertEqual(live.launch({"action": "viewer"}), {"url": base})
        self.assertIn('href="/desktop"', session_panels([], [], live=True))
        for action in ("interactive-desktop", "viewer"):
            self.assertIn(f'data-action="{action}"', session_panels([], [], live=True))

    def test_desktop_frame_cache_and_cold_start(self):
        live = Live(Path(__file__).resolve().parents[1], Path("."))
        frame = bytes.fromhex("ffd8ffd9")
        with patch("dashboard_live.subprocess.run", return_value=subprocess.CompletedProcess([], 0, frame)) as run:
            self.assertEqual(live.frame(), frame)
            self.assertEqual(live.frame(), frame)
            self.assertEqual(run.call_count, 1)
        live.frame_time = float("-inf")
        with patch("dashboard_live.subprocess.run", return_value=subprocess.CompletedProcess([], 3, b"")) as run:
            for _ in range(2):
                with self.assertRaises(ValueError):
                    live.frame()
            self.assertEqual(run.call_count, 3)
            self.assertIn("desktop.observe", run.call_args_list[1].args[0])

    def test_desktop_input_requires_valid_gesture_and_invalidates_frame(self):
        root = Path(__file__).resolve().parents[1]
        live = Live(root, root)
        with patch("dashboard_live.subprocess.run") as run:
            for invalid in ({"kind":"unknown"}, {"kind":"click","x":-1,"y":0,"count":1,"button":0},
                            {"kind":"text","text":"a"*2049}, {"kind":"key","key":"Return","modifiers":["other"]}):
                with self.assertRaises(ValueError):
                    live.desktop_input(invalid)
            run.assert_not_called()
            text = {"kind":"text","text":"a test phrase"}
            live.frame_time = 50
            self.assertEqual(live.desktop_input(text), {"ok":True})
            self.assertEqual(json.loads(run.call_args.kwargs["input"]), text)
            self.assertNotIn(text["text"], str(run.call_args.args[0]))
            self.assertEqual(live.frame_time, float("-inf"))

    def test_terminal_arguments_with_quoted_paths(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "config/buzz").mkdir(parents=True)
            workspace = root / "someone's workspace"
            workspace.mkdir()
            (root / "config/buzz/runtime.sh").write_text(
                'buzz_data="$PWD/buzz managed"\nmanaged_binary() { echo /usr/bin/printf; }\n')
            # Inspect the actual argv and cwd in a fresh bash launched like Terminal.
            binary = root / "stub"
            binary.write_text('#!/bin/bash\nprintf "%s\\n" "$PWD" "$@"\n')
            binary.chmod(0o700)
            with (root / "config/buzz/runtime.sh").open("a") as stream:
                stream.write('managed_binary() { echo "$STUB"; }\n')
            for runtime in ("Claude","Codex"):
                s = Session("project","agent",runtime,"session-id","",0,"","",workspace)
                for mode in ("fork","resume"):
                    output = subprocess.check_output(["bash","-c",terminal_script(root,s,mode)],env={"STUB":str(binary)},text=True)
                    lines = output.splitlines()
                    self.assertEqual(lines[0],str(workspace))
                    self.assertIn(s.sid,lines)
                    if runtime=="Claude":
                        self.assertEqual("--fork-session" in lines, mode=="fork")
                    else:
                        self.assertIn(mode,lines)
                        self.assertTrue(any(arg.startswith('sqlite_home="') for arg in lines))
            with self.assertRaises(ValueError):
                Live(root,root).launch({"action":"resume","runtime":"Claude","sid":"unknown"})


if __name__ == "__main__":
    unittest.main()
