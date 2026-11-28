#!/usr/bin/env python3
"""Check lifecycle decisions with the JSON shapes emitted by Apple Container 1.3.1."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
INDEX = "sha256:" + "1" * 64
CHILD = "sha256:" + "2" * 64

FAKE = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
d=Path(os.environ['FIXTURE'])
a=sys.argv[1:]
with (d/'calls').open('a') as f: print(json.dumps(a), file=f)
if a == ['ls','--all','--format','json']:
    print((d/'inventory').read_text())
    if (d/'fail-list').exists(): sys.exit(1)
elif a[:2] == ['image','inspect']: print((d/'image').read_text())
elif a[:1] == ['inspect']: print((d/'inventory').read_text())
elif a[:2] == ['network','ls']: print('hiveyard-traces')
elif a[:2] == ['volume','ls']: print('hiveyard-gbrain\\nhiveyard-jaeger-badger')
"""


class ServiceReuse(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.d = Path(temp.name).resolve()
        self.root = self.d / "repo"
        for f in ("versions.lock", "infra/apple-container/memory/service",
                  "infra/apple-container/service-state.sh", "observability/jaeger.sh", "observability/jaeger.yaml"):
            target = self.root / f
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / f, target)
        self.lock = dict(line.split("=", 1) for line in (ROOT / "versions.lock").read_text().splitlines()
                         if line and not line.startswith("#"))
        self.private = self.d / "private"
        self.private.mkdir()
        (self.private / f"gbrain-{self.lock['GBRAIN_COMMIT']}.arm64.digest").write_text(CHILD + "\n")
        (self.d / "container").write_text(FAKE)
        (self.d / "container").chmod(0o700)
        self.memory = "hiveyard-gbrain"
        self.jaeger = "hiveyard-jaeger"

    def setup_service(self, name, state="running", legacy=False):
        memory = name == self.memory
        here = self.root / "observability"
        volume = name if memory else "hiveyard-jaeger-badger"
        ref = ("registry-1.docker.io/library/hiveyard-gbrain:" + self.lock["GBRAIN_COMMIT"] if memory
               else self.lock["JAEGER_IMAGE"].replace("docker.io/", "registry-1.docker.io/"))
        yaml = (here / "jaeger.yaml").read_bytes()
        labels = {} if legacy else {"io.hiveyard.service": name, "io.hiveyard.config-sha256": hashlib.sha256(yaml).hexdigest()}
        mounts = [{"type": {"volume": {"name": volume}}, "destination": "/data" if memory else "/var/lib/jaeger",
                   "source": "/host/volumes/" + volume + "/volume.img"}]
        if not memory:
            mounts.append({"type": {"virtiofs": {}}, "destination": "/etc/hiveyard", "source": str(here)})
        script = self.root / "infra/apple-container/memory/service"
        start_arg = next(l for l in script.read_text().splitlines() if l.startswith("serve_command=")).split("'", 2)[1]
        self.current = {"id": name, "configuration": {"id": name, "image": {"reference": ref, "descriptor": {"digest": INDEX}},
                        "labels": labels, "mounts": mounts,
                        "initProcess": {"arguments": ["sh", "-ec", start_arg] if memory else ["--config=/etc/hiveyard/jaeger.yaml"]}},
                        "status": {"state": state, "networks": []}}
        if not memory:
            self.current["configuration"]["publishedPorts"] = [
                dict(hostAddress="127.0.0.1", hostPort=host, containerPort=guest, proto="tcp", count=1)
                for host, guest in [(14317, 4317), (14318, 4318), (16686, 16686)]
            ]
        self.script = script if memory else here / "jaeger.sh"
        self.image = {"configuration": {"name": ref, "descriptor": {"digest": INDEX}},
                      "variants": [{"platform": {"os": "linux", "architecture": "arm64"}, "digest": CHILD}]}
        self.inventory = [self.current]

    def invoke(self, action="start", success=True):
        (self.d / "calls").write_text("")
        (self.d / "inventory").write_text(json.dumps(self.inventory))
        (self.d / "image").write_text(json.dumps([self.image]))
        env = dict(os.environ, FIXTURE=str(self.d), HIVEYARD_PRIVATE_DIR=str(self.private),
                   PATH=str(self.d) + os.pathsep + os.environ["PATH"])
        run = subprocess.run([self.script, action], capture_output=True, text=True, env=env, check=False)
        self.assertEqual(run.returncode == 0, success, run.stderr)
        calls = [json.loads(line) for line in (self.d / "calls").read_text().splitlines()]
        self.assertFalse(any(a[:2] in (["volume", "delete"], ["volume", "rm"]) for a in calls))
        return [a[0] for a in calls if a[0] in {"start", "stop", "delete", "run"}]

    def test_running_and_stopped_current(self):
        for name in (self.memory, self.jaeger):
            self.setup_service(name)
            self.assertEqual(self.invoke(), [])
            self.current["status"]["state"] = "stopped"
            self.assertEqual(self.invoke(), ["start"])

    def test_attached_openclaw_follows_memory_address(self):
        self.setup_service(self.memory)
        config = self.private / "agents/openclaw/config"
        config.mkdir(parents=True)
        (config / "gbrain.token").touch()
        endpoint = config / "gbrain-address"
        for ip in ("192.0.2.10", "192.0.2.20"):
            self.current["status"]["networks"] = [{"network": "default", "ipv4Address": ip + "/24"}]
            self.assertEqual(self.invoke(), [])
            self.assertEqual(endpoint.read_text().strip(), ip)
        self.assertEqual(self.invoke("stop"), ["stop"])
        self.assertFalse(endpoint.exists())

    def test_image_and_config_change(self):
        for name in (self.memory, self.jaeger):
            self.setup_service(name)
            self.current["configuration"]["image"]["descriptor"]["digest"] = "sha256:" + "9" * 64
            self.assertEqual(self.invoke()[:2], ["stop", "delete"])
        self.setup_service(self.jaeger)
        (self.root / "observability/jaeger.yaml").write_text("# different bytes")
        self.assertEqual(self.invoke(), ["stop", "delete", "run", "run"])

    def test_jaeger_migrates_old_ports_and_keeps_volume(self):
        self.setup_service(self.jaeger)
        for port in self.current["configuration"]["publishedPorts"]:
            port["hostPort"] = port["containerPort"]
        self.assertEqual(self.invoke(), ["stop", "delete", "run", "run"])
        launch = json.loads((self.d / "calls").read_text().splitlines()[-1])
        self.assertEqual([launch[i+1] for i, arg in enumerate(launch) if arg == "-p"],
                         ["127.0.0.1:14317:4317", "127.0.0.1:14318:4318", "127.0.0.1:16686:16686"])
        self.assertIn("hiveyard-jaeger-badger:/var/lib/jaeger", launch)

    def test_legacy_migration(self):
        self.setup_service(self.memory, legacy=True)
        self.assertEqual(self.invoke(), [])
        self.current["configuration"]["image"]["reference"] = "hiveyard-gbrain:" + "0" * 40
        self.assertEqual(self.invoke(), ["stop", "delete", "run"])
        self.setup_service(self.jaeger, legacy=True)
        self.assertEqual(self.invoke(), ["stop", "delete", "run", "run"])

    def test_foreign_containers_and_list_errors(self):
        for name in (self.memory, self.jaeger):
            self.setup_service(name)
            self.current["configuration"]["labels"]["io.hiveyard.service"] = "elsewhere"
            for action in ("start", "stop"):
                self.assertEqual(self.invoke(action, False), [])
        self.setup_service(self.memory)
        self.current["configuration"]["mounts"][0]["type"]["volume"]["name"] = "foreign-data"
        self.assertEqual(self.invoke("start", False), [])
        self.inventory = []
        (self.d / "fail-list").touch()
        for action in ("provision", "backup", "start", "stop"):
            self.assertEqual(self.invoke(action, False), [])

    def test_volume_in_use_and_invalid_pin(self):
        self.setup_service(self.memory)
        for action in ("provision", "backup"):
            self.assertEqual(self.invoke(action, False), [])
        self.inventory = [dict(self.current, id="maintenance", configuration=dict(self.current["configuration"], id="maintenance"))]
        for action in ("provision", "backup", "start"):
            self.assertEqual(self.invoke(action, False), [])
        self.inventory = [self.current]
        self.image["variants"][0]["digest"] = INDEX
        self.assertEqual(self.invoke("start", False), [])


if __name__ == "__main__":
    unittest.main()
