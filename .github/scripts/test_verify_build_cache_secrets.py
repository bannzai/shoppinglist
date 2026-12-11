#!/usr/bin/env python3
"""verify-build-cache-secrets.py のテスト。一時ディレクトリに作り物のキャッシュを置き、exit code と出力を確かめる。

使い方: python3 -I .github/scripts/test_verify_build_cache_secrets.py
"""
import base64
import gzip
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "verify-build-cache-secrets.py"
SECRET = "secret-value-0123456789"
FIREBASE_API_KEY = "AIza" + "a" * 35


class VerifyBuildCacheSecretsTest(unittest.TestCase):
    def setUp(self):
        temporary_directory = tempfile.TemporaryDirectory()
        self.addCleanup(temporary_directory.cleanup)
        self.root = Path(temporary_directory.name).resolve()
        self.app_dir = self.root / "build/ios/iphonesimulator"
        self.public_sources_dir = self.root / "build/ios/SourcePackages/checkouts"
        self.derived_data = self.root / "DerivedData"
        for directory in (self.app_dir, self.public_sources_dir, self.derived_data):
            directory.mkdir(parents=True)

    def run_check(self, secrets, cache_paths=None):
        environment = {
            "PATH": os.environ["PATH"],
            "HOME": str(self.root),
            "APP_DIR": str(self.app_dir),
            "PUBLIC_SOURCES_DIR": str(self.public_sources_dir),
            "BUILD_CACHE_PATHS": "\n".join(cache_paths if cache_paths is not None else [str(self.root / "build/ios"), "~/DerivedData"]),
            "SECRET_NAMES": " ".join(secrets),
            **secrets,
        }
        return subprocess.run([sys.executable, "-I", str(SCRIPT)], env=environment, capture_output=True, text=True)

    def summary(self, result):
        notice = next(line for line in result.stdout.splitlines() if line.startswith("::notice::"))
        return json.loads(notice.split(": ", 1)[1])

    def test_value_only_outside_app_fails(self):
        (self.derived_data / "build.db").write_text(f"x {SECRET} y")
        result = self.run_check({"ANDROID_KEY": SECRET})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)
        self.assertEqual(self.summary(result)["outside_app"], {"ANDROID_KEY": 1})

    def test_value_also_in_app_passes(self):
        (self.derived_data / "build.db").write_text(SECRET)
        (self.app_dir / "Runner.app").mkdir()
        (self.app_dir / "Runner.app/config").write_text(SECRET)
        result = self.run_check({"IOS_KEY": SECRET})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["in_app"], ["IOS_KEY"])

    def test_no_value_in_cache_passes(self):
        (self.derived_data / "build.db").write_text("nothing")
        result = self.run_check({"IOS_KEY": SECRET})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["outside_app"], {})

    def test_one_exposed_value_fails_even_when_another_is_in_app(self):
        (self.app_dir / "config").write_text(SECRET)
        (self.derived_data / "build.db").write_text("other-secret-value")
        result = self.run_check({"IOS_KEY": SECRET, "ANDROID_KEY": "other-secret-value"})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)
        self.assertNotIn("::error::IOS_KEY", result.stdout)

    def test_public_sources_are_not_searched(self):
        (self.public_sources_dir / "package").mkdir()
        (self.public_sources_dir / "package/README.md").write_text(SECRET)
        result = self.run_check({"AD_ID": SECRET})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["outside_app"], {})

    def test_sibling_of_public_sources_is_searched(self):
        (self.root / "build/ios/SourcePackages/artifacts").mkdir(parents=True)
        (self.root / "build/ios/SourcePackages/artifacts/log").write_text(SECRET)
        result = self.run_check({"AD_ID": SECRET})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_gzip_build_log_is_searched(self):
        (self.derived_data / "build.xcactivitylog").write_bytes(gzip.compress(SECRET.encode()))
        result = self.run_check({"ANDROID_KEY": SECRET})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_build_log_that_is_not_gzip_is_searched_as_is(self):
        (self.derived_data / "build.xcactivitylog").write_text(SECRET)
        result = self.run_check({"ANDROID_KEY": SECRET})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_api_key_inside_firebase_base64_is_searched(self):
        (self.derived_data / "build.db").write_text(f'"api_key": "{FIREBASE_API_KEY}"')
        encoded = base64.b64encode(f'{{"current_key": "{FIREBASE_API_KEY}"}}'.encode()).decode()
        result = self.run_check({"FIREBASE_BASE64_ANDROID": encoded})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::FIREBASE_BASE64_ANDROID", result.stdout)

    def test_invalid_firebase_base64_fails(self):
        result = self.run_check({"FIREBASE_BASE64_ANDROID": "a"})
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_all_secrets_empty_fails(self):
        (self.derived_data / "build.db").write_text("nothing")
        result = self.run_check({"IOS_KEY": "", "ANDROID_KEY": "  "})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("探す Secrets の値が 1 つも無い", result.stdout)

    def test_empty_secret_is_skipped_when_another_has_value(self):
        (self.derived_data / "build.db").write_text("nothing")
        result = self.run_check({"IOS_KEY": SECRET, "ANDROID_KEY": ""})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["checked"], ["IOS_KEY"])

    def test_missing_and_empty_cache_paths_pass(self):
        (self.root / "empty").mkdir()
        result = self.run_check({"IOS_KEY": SECRET}, cache_paths=[str(self.root / "missing"), str(self.root / "empty"), ""])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_directory_named_like_a_value_is_not_read(self):
        (self.derived_data / SECRET).mkdir()
        result = self.run_check({"IOS_KEY": SECRET})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_symlink_to_file_outside_cache_is_not_read(self):
        outside = self.root / "outside.txt"
        outside.write_text(SECRET)
        (self.derived_data / "link").symlink_to(outside)
        result = self.run_check({"IOS_KEY": SECRET})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_home_relative_cache_path_is_expanded(self):
        (self.derived_data / "build.db").write_text(SECRET)
        result = self.run_check({"ANDROID_KEY": SECRET}, cache_paths=["~/DerivedData"])
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)


class WorkflowCachePathsTest(unittest.TestCase):
    """保存するパスを足した時に、検査しないパスができないことを確かめる。"""

    def test_checked_paths_equal_restored_and_saved_paths(self):
        workflow = (SCRIPT.parents[1] / "workflows/simulator-session.yml").read_text()
        path_lists = [
            [line.strip() for line in block.splitlines()]
            for block in re.findall(r"^ +(?:path|BUILD_CACHE_PATHS): \|\n((?: +\S.*\n)+?)(?= +[\w-]+:|\n)", workflow, flags=re.MULTILINE)
        ]
        self.assertEqual(len(path_lists), 3, path_lists)
        self.assertEqual(path_lists[0], path_lists[1])
        self.assertEqual(path_lists[0], path_lists[2])


if __name__ == "__main__":
    unittest.main()
