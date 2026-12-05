#!/usr/bin/env python3
"""Release policy regressions using future/changed upstream metadata, without network."""
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import resolve


class ReleasePolicyTests(unittest.TestCase):
    def upstream(self, url):
        if url.endswith("?mode=json"):
            value = {"Version": "9.2.9", "TarballsVersion": "9.2.4"}
        elif "/proot-me/proot/releases/" in url:
            value = {"tag_name": "v8.0.1", "assets": [{"name": "proot", "digest": "sha256:" + "b" * 64,
                     "browser_download_url": "https://github.com/proot-me/proot/releases/download/v8.0.1/proot"}]}
        elif "/nvm-sh/nvm/releases/" in url:
            value = {"tag_name": "v1.2.3", "assets": []}
        elif url.endswith("meta-release"):
            return ("Version: 28.04.3 LTS\nSupported: 1\n\nVersion: 32.04 LTS\nSupported: 0\n\n"
                    "Version: 30.04.2 LTS\nSupported: 1\n").encode()
        elif url.endswith("SHA256SUMS"):
            return ("c" * 64 + " *ubuntu-base-30.04.1-base-amd64.tar.gz\n" +
                    "d" * 64 + " *ubuntu-base-30.04.2-base-amd64.tar.gz\n" +
                    "e" * 64 + " *ubuntu-base-30.04.3-base-arm64.tar.gz\n").encode()
        elif url.endswith(".sha256"):
            return ("a" * 64 + "  tailscale_9.2.4_amd64.tgz\n").encode()
        elif url.endswith("SHASUMS256.txt"):
            selected = url.split("/")[-2]
            return ("f" * 64 + f"  node-{selected}-linux-x64.tar.xz\n").encode()
        elif url.endswith("install.sh"):
            return b"#!/bin/sh\necho fixture installer\n"
        elif url.endswith("index.json"):
            value = [{"version": "v43.1.0", "lts": False}, {"version": "v40.9.0", "lts": "Old"},
                     {"version": "v42.4.0", "lts": "New"}]
        else:
            raise AssertionError("unexpected provider request: " + url)
        return json.dumps(value).encode()

    @patch.object(resolve, "get")
    def test_future_stable_and_supported_lts_are_selected(self, get):
        get.side_effect = self.upstream
        result = resolve.resolve()
        self.assertEqual(result["tailscale"]["version"], "9.2.4")
        self.assertEqual(result["proot"]["version"], "8.0.1")
        self.assertEqual(result["ubuntu"]["version"], "30.04.2")
        self.assertEqual(result["ubuntu"]["image"], "ubuntu:30.04")
        self.assertEqual(result["ubuntu"]["sha256"], "d" * 64)
        self.assertEqual(result["node"]["version"], "42.4.0")
        self.assertEqual(result["nvm"]["sha256"], hashlib.sha256(self.upstream("install.sh")).hexdigest())

    @patch.object(resolve, "get")
    def test_explicit_node_policy_can_choose_current_or_a_major(self, get):
        get.side_effect = self.upstream
        self.assertEqual(resolve.resolve(node="latest")["node"]["version"], "43.1.0")
        self.assertEqual(resolve.resolve(node="40")["node"]["version"], "40.9.0")

    @patch.object(resolve, "get")
    def test_unpublished_release_is_not_silently_accepted(self, get):
        def changed(url):
            if "/proot-me/proot/releases/" in url:
                return json.dumps({"tag_name": "v8.1.0", "prerelease": True}).encode()
            return self.upstream(url)
        get.side_effect = changed
        with self.assertRaisesRegex(ValueError, "published stable"):
            resolve.resolve()

    @patch.object(resolve, "get")
    def test_missing_digest_stops_resolution(self, get):
        get.side_effect = lambda url: b"not a checksum" if url.endswith(".sha256") else self.upstream(url)
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            resolve.resolve()

    @patch.object(resolve, "get")
    def test_record_replay_is_offline_and_shell_output_is_data(self, get):
        get.side_effect = self.upstream
        data = resolve.resolve()
        with tempfile.TemporaryDirectory() as directory:
            record = Path(directory) / "record.json"
            marker = Path(directory) / "must-not-execute"
            data["nvm"]["url"] = f"https://example.invalid/$(touch {marker});'file"
            record.write_text(json.dumps(data))
            get.side_effect = AssertionError("record replay must not query upstream")
            output = io.StringIO()
            with patch("sys.argv", ["resolve.py", "--read", str(record), "--format", "shell"]), contextlib.redirect_stdout(output):
                resolve.main()
            process = subprocess.run(["sh", "-c", output.getvalue() + '\nprintf "%s" "$NVM_URL"'],
                                     capture_output=True, text=True, check=True)
            self.assertEqual(process.stdout, data["nvm"]["url"])
            self.assertFalse(marker.exists())

    def test_build_stops_before_docker_on_an_invalid_record(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            record = path / "invalid.json"
            record.write_text("{}")
            docker = path / "docker"
            marker = path / "must-not-build"
            docker.write_text('#!/bin/sh\ntouch "$REBUILD_CAPTURE"\n')
            docker.chmod(0o755)
            env = dict(os.environ, REBUILD_LOCK=str(record), REBUILD_CAPTURE=str(marker),
                       PATH=str(path) + os.pathsep + os.environ["PATH"])
            build = str(Path(__file__).resolve().parents[1] / "build.sh")
            process = subprocess.run(["bash", build, "home"], env=env, capture_output=True, text=True)
            self.assertNotEqual(process.returncode, 0)
            self.assertIn("resolution record", process.stderr)
            self.assertFalse(marker.exists())
            for args in ([], ["no-such-instance"]):
                process = subprocess.run(["bash", build, *args], env=env, capture_output=True, text=True)
                self.assertEqual(process.returncode, 2)
                self.assertFalse(marker.exists())

    def test_bundle_omits_transient_inputs_and_directory_headers(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            script = path / "bundle.sh"
            script.write_text((Path(__file__).parent / "bundle.sh").read_text())
            (path / "bundle.py").write_text((Path(__file__).parent / "bundle.py").read_text())
            (path / "bootstrap.sh").write_text("#!/bin/sh\necho fixture\n")
            (path / "resolve.py").write_text("# fixture resolver\n")
            (path / "config").mkdir()
            (path / "config" / "settings.txt").write_text("kept source")
            (path / ".vnc-password").write_text("dummy test input")
            (path / "rebuild-lock.json").write_text("old test record")
            (path / "__pycache__").mkdir()
            (path / "__pycache__" / "module.pyc").write_bytes(b"cache")
            packed = subprocess.check_output(["bash", str(script)])
            with tarfile.open(fileobj=io.BytesIO(packed)) as archive:
                self.assertTrue(all(not entry.isdir() for entry in archive))
                names = archive.getnames()
                self.assertIn("./config/settings.txt", names)
                self.assertEqual(archive.extractfile("./bootstrap.sh").read(), b"#!/bin/sh\necho fixture\n")
                self.assertNotIn("./.vnc-password", names)
                self.assertNotIn("./rebuild-lock.json", names)
                self.assertFalse(any("__pycache__" in name for name in names))
            (path / "bootstrap.sh").write_text("")
            rejected = subprocess.run(["bash", str(script)], capture_output=True)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertEqual(rejected.stdout, b"")

    @patch.object(resolve, "get")
    def test_build_reuses_a_record_and_forwards_optional_compose_arguments(self, get):
        get.side_effect = self.upstream
        data = resolve.resolve()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            record = path / "record.json"
            record.write_text(json.dumps(data))
            docker = path / "docker"
            capture = path / "build.txt"
            docker.write_text('#!/bin/sh\nprintf "%s\\n" "$UBUNTU_IMAGE" "$TS_VERSION" "$TS_SHA256" "$@" > "$REBUILD_CAPTURE"\n')
            docker.chmod(0o755)
            env = dict(os.environ, REBUILD_LOCK=str(record), REBUILD_CAPTURE=str(capture),
                       REBUILD_USE_CACHE="1", PATH=str(path) + os.pathsep + os.environ["PATH"])
            subprocess.run(["bash", str(Path(__file__).resolve().parents[1] / "build.sh"), "home", "--no-cache", "workspace"],
                           env=env, capture_output=True, text=True, check=True)
            self.assertEqual(capture.read_text().splitlines(),
                             ["ubuntu:30.04", "9.2.4", "a" * 64, "compose", "--env-file", "hosts/home.env",
                              "build", "--pull", "--no-cache", "workspace"])
            env["REBUILD_USE_CACHE"] = "0"
            subprocess.run(["bash", str(Path(__file__).resolve().parents[1] / "build.sh"), "vps", "workspace"],
                           env=env, capture_output=True, text=True, check=True)
            self.assertEqual(capture.read_text().splitlines()[3:],
                             ["compose", "--env-file", "hosts/vps.env", "build", "--pull", "--no-cache", "workspace"])


if __name__ == "__main__":
    unittest.main()
