import json
from pathlib import Path
import plistlib
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)
        self.commit = "a" * 40
        self.bundle = "com.example.release"
        self.info = {
            "CFBundleIdentifier": self.bundle,
            "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
            "CFBundleExecutable": "Fixture",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "23",
        }
        self.app = self.path / "Fixture.app"
        self.app.mkdir()
        (self.app / "Fixture").touch()
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))
        self.metadata = release.app_metadata(self.app, self.bundle, "simulator")
        self.metadata.update(kind="simulator", schema=1, commit=self.commit)
        self.artifact = self.path / "simulator.zip"
        self.artifact.write_bytes(b"fixture ZIP bytes")
        (self.path / release.METADATA).write_text(json.dumps(self.metadata))
        (self.path / release.CHECKSUMS).write_text("".join(
            f"{release.sha256(self.path / name)}  {name}\n"
            for name in ("simulator.zip", release.METADATA)
        ))

    def test_verifies_pin_and_rejects_modified_zip(self):
        self.assertEqual(release.verified_release(self.path, self.commit), self.metadata)
        with self.assertRaisesRegex(ValueError, "different commit"):
            release.verified_release(self.path, "b" * 40)
        self.artifact.write_bytes(b"modified")
        with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
            release.verified_release(self.path, self.commit)

    def test_rejects_artifact_paths_outside_release(self):
        with (self.path / release.CHECKSUMS).open("a") as manifest:
            manifest.write(f"{'a' * 64}  ../outside\n")
        with self.assertRaisesRegex(ValueError, "Invalid SHA256SUMS"):
            release.verified_release(self.path, self.commit)

    def test_rejects_wrong_bundle_or_platform(self):
        with self.assertRaisesRegex(ValueError, "identifier does not match"):
            release.app_metadata(self.app, "com.example.other", "simulator")
        with self.assertRaisesRegex(ValueError, "iPhoneOS"):
            release.app_metadata(self.app, self.bundle, "device")

    def test_clean_install_removes_only_the_matching_app_if_present(self):
        args = SimpleNamespace(command="install-simulator", release_dir=self.path, clean=True,
                               device="a-simulator", commit=self.commit)
        for installed in ({}, {self.bundle: {}}):
            with self.subTest(installed=installed), patch.object(release, "run") as run, \
                    patch.object(release, "app_metadata", return_value=self.metadata), \
                    patch.object(release.subprocess, "run") as plutil:
                run.return_value = "{}"
                plutil.return_value.stdout = plistlib.dumps(installed)
                release.install(args, self.metadata)
                self.assertEqual(plutil.call_args.kwargs["input"], b"{}")
                operations = [entry.args[2] for entry in run.call_args_list if entry.args[:2] == ("xcrun", "simctl")]
                expected = ["listapps", "uninstall", "install"] if installed else ["listapps", "install"]
                self.assertEqual(operations, expected)
                if installed:
                    self.assertEqual(run.call_args_list[-2].args[-2:], (args.device, self.bundle))


if __name__ == "__main__":
    unittest.main()
