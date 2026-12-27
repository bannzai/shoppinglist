#!/usr/bin/env python3
"""verify-build-cache-secrets.py のテスト。一時ディレクトリに作り物のキャッシュを置き、exit code と出力を確かめる。

使い方: python3 -I .github/scripts/test_verify_build_cache_secrets.py
"""
import ast
import base64
import gzip
import json
import os
import re
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "verify-build-cache-secrets.py"
WORKFLOW = SCRIPT.parents[1] / "workflows/simulator-session.yml"
# テストがキャッシュのパスに置く作り物の値。実際の秘密の値ではない (名前に secret・key を入れると、CodeQL の
# py/clear-text-storage-sensitive-data が、検査に見つけさせるためにファイルへ書く行を平文の保存として検出する)
PLANTED_VALUE = "planted-value-0123456789"
PLANTED_GOOGLE_VALUE = "AIza" + "a" * 35
OTHER_PLANTED_GOOGLE_VALUE = "AIza" + "b" * 35


def firebase_base64(*planted_values):
    """作り物の値を並べた JSON を、Secrets に登録する形 (base64) にして返す。"""
    return base64.b64encode(json.dumps({"values": planted_values}).encode()).decode()


class VerifyBuildCacheSecretsTest(unittest.TestCase):
    """スクリプトを子プロセスで起動し、作り物のキャッシュに対する exit code と注釈を確かめる。"""

    def setUp(self):
        """workflow と同じ並び (artifact・公開ソース・DerivedData) のディレクトリを一時ディレクトリに作る。"""
        temporary_directory = tempfile.TemporaryDirectory()
        self.addCleanup(temporary_directory.cleanup)
        self.root = Path(temporary_directory.name).resolve()
        self.app_dir = self.root / "build/ios/iphonesimulator"
        self.public_sources_dir = self.root / "build/ios/SourcePackages/checkouts"
        self.derived_data = self.root / "DerivedData"
        for directory in (self.app_dir, self.public_sources_dir, self.derived_data):
            directory.mkdir(parents=True)

    def run_check(self, secrets, cache_paths=("build/ios", "~/DerivedData")):
        """secrets (名前から値) を環境変数に入れてスクリプトを起動し、終了した子プロセスを返す。

        cache_paths は BUILD_CACHE_PATHS に渡す行で、子プロセスは self.root を作業ディレクトリとホームにして読む。
        既定は workflow と同じ形 (リポジトリからの相対パスと、ホームからのパス) の 2 つ。
        """
        return subprocess.run(
            [sys.executable, "-I", str(SCRIPT)],
            cwd=self.root,
            env={
                "PATH": os.environ["PATH"],
                "HOME": str(self.root),
                "APP_DIR": "build/ios/iphonesimulator",
                "PUBLIC_SOURCES_DIR": "build/ios/SourcePackages/checkouts",
                "BUILD_CACHE_PATHS": "\n".join(cache_paths),
                "SECRET_NAMES": " ".join(secrets),
                **secrets,
            },
            capture_output=True,
            text=True,
        )

    def summary(self, result):
        """子プロセスの標準出力の `::notice::` の行から、集計の JSON を取り出して返す。"""
        return json.loads(next(line for line in result.stdout.splitlines() if line.startswith("::notice::")).split(": ", 1)[1])

    def test_value_only_outside_app_fails(self):
        """artifact の外にだけある値は失敗にする。"""
        (self.derived_data / "build.db").write_text(f"x {PLANTED_VALUE} y")
        result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)
        self.assertEqual(self.summary(result)["exposed"], {"ANDROID_KEY": 1})

    def test_value_also_in_app_passes(self):
        """artifact にも入っている値は、外にあっても通す。"""
        (self.derived_data / "build.db").write_text(PLANTED_VALUE)
        (self.app_dir / "Runner.app").mkdir()
        (self.app_dir / "Runner.app/config").write_text(PLANTED_VALUE)
        result = self.run_check({"IOS_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["in_app"], ["IOS_KEY"])
        self.assertEqual(self.summary(result)["outside_app"], ["IOS_KEY"])

    def test_no_value_in_cache_passes(self):
        """値がどこにも無ければ通す。"""
        (self.derived_data / "build.db").write_text("nothing")
        result = self.run_check({"IOS_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["outside_app"], [])

    def test_one_exposed_value_fails_even_when_another_is_in_app(self):
        """別の名前の値が artifact にあっても、外にだけある名前は失敗にする。"""
        (self.app_dir / "config").write_text(PLANTED_VALUE)
        (self.derived_data / "build.db").write_text("other-secret-value")
        result = self.run_check({"IOS_KEY": PLANTED_VALUE, "ANDROID_KEY": "other-secret-value"})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)
        self.assertNotIn("::error::IOS_KEY", result.stdout)

    def test_public_sources_are_not_searched(self):
        """公開ソースのディレクトリの下は探さない。"""
        (self.public_sources_dir / "package").mkdir()
        (self.public_sources_dir / "package/README.md").write_text(PLANTED_VALUE)
        result = self.run_check({"AD_ID": PLANTED_VALUE})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["outside_app"], [])

    def test_sibling_of_public_sources_is_searched(self):
        """公開ソースのディレクトリの隣は探す。"""
        (self.root / "build/ios/SourcePackages/artifacts").mkdir(parents=True)
        (self.root / "build/ios/SourcePackages/artifacts/log").write_text(PLANTED_VALUE)
        self.assertEqual(self.run_check({"AD_ID": PLANTED_VALUE}).returncode, 1)

    def test_gzip_file_is_searched(self):
        """gzip のファイルは展開して探す。"""
        (self.derived_data / "build.xcactivitylog").write_bytes(gzip.compress(PLANTED_VALUE.encode()))
        self.assertEqual(self.run_check({"ANDROID_KEY": PLANTED_VALUE}).returncode, 1)

    def test_truncated_gzip_file_is_searched_up_to_the_cut(self):
        """途中で切れた gzip は、展開できたところまでを探す。"""
        truncated = gzip.compress(PLANTED_VALUE.encode() * 200)[:-12]
        self.assertNotIn(PLANTED_VALUE.encode(), truncated)
        (self.derived_data / "build.xcactivitylog").write_bytes(truncated)
        result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)

    def test_every_member_of_concatenated_gzip_file_is_searched(self):
        """連結された gzip は、2 つ目以降のメンバーも展開して探す。"""
        (self.derived_data / "build.xcactivitylog").write_bytes(gzip.compress(b"public") + gzip.compress(PLANTED_VALUE.encode() * 200))
        result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)

    def test_gzip_file_with_corrupt_trailer_is_searched(self):
        """末尾の CRC32 が合わない gzip は、末尾を確かめずに展開して探す。"""
        corrupt = bytearray(gzip.compress(PLANTED_VALUE.encode() * 200))
        corrupt[-8] ^= 0xFF
        self.assertNotIn(PLANTED_VALUE.encode(), bytes(corrupt))
        (self.derived_data / "build.xcactivitylog").write_bytes(bytes(corrupt))
        result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)

    def test_member_with_corrupt_trailer_followed_by_another_member_is_searched(self):
        """末尾の CRC32 が合わないメンバーの後ろに別のメンバーが続く gzip は、どちらのメンバーも展開して探す。"""
        for secret_position, first_member, second_member in (("first", PLANTED_VALUE.encode() * 200, b"public"), ("second", b"public", PLANTED_VALUE.encode() * 200)):
            with self.subTest(secret_position=secret_position):
                corrupt_first_member = bytearray(gzip.compress(first_member))
                corrupt_first_member[-8] ^= 0xFF
                gzip_bytes = bytes(corrupt_first_member) + gzip.compress(second_member)
                self.assertNotIn(PLANTED_VALUE.encode(), gzip_bytes)
                (self.derived_data / "build.xcactivitylog").write_bytes(gzip_bytes)
                result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("::error::ANDROID_KEY", result.stdout)

    def test_gzip_file_with_optional_header_fields_is_searched(self):
        """ヘッダーに任意の部分 (追加の欄・ファイル名・コメント・ヘッダーの CRC) を持つ gzip も展開して探す。

        追加の欄だけの場合も確かめる (後ろにファイル名が続くと、欄の長さを読み違えても、名前の終わりを探す処理が正しい位置に戻すため)。
        """
        plain = gzip.compress(PLANTED_VALUE.encode() * 200)
        for flags, optional_fields in ((0x04, b"\x03\x00abc"), (0x02 | 0x04 | 0x08 | 0x10, b"\x03\x00abc" + b"name\x00" + b"comment\x00" + b"\x00\x00")):
            with self.subTest(flags=flags):
                (self.derived_data / "build.xcactivitylog").write_bytes(plain[:3] + bytes([flags]) + plain[4:10] + optional_fields + plain[10:])
                result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("::error::ANDROID_KEY", result.stdout)

    def test_gzip_file_with_unterminated_header_field_is_searched_as_is(self):
        """ヘッダーのファイル名が終わらない gzip は展開せず、そのままの中身を探す。"""
        (self.derived_data / "build.xcactivitylog").write_bytes(b"\x1f\x8b\x08\x08" + b"\x00" * 6 + PLANTED_VALUE.encode())
        result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)

    def test_gzip_file_cut_within_or_right_after_fixed_header_does_not_stop_check(self):
        """gzip の必ずあるヘッダー (10 バイト) の途中か直後で切れたファイルがあっても、検査は落ちずに終わる。"""
        for byte_count in (2, 3, 9, 10):
            with self.subTest(byte_count=byte_count):
                (self.derived_data / "build.xcactivitylog").write_bytes(gzip.compress(b"public")[:byte_count])
                result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(self.summary(result)["outside_app"], [])

    def test_broken_gzip_file_is_searched_as_is(self):
        """gzip の先頭を持つが展開できないファイルは、そのままの中身を探す。"""
        (self.derived_data / "build.xcactivitylog").write_bytes(b"\x1f\x8b" + PLANTED_VALUE.encode())
        result = self.run_check({"ANDROID_KEY": PLANTED_VALUE})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::ANDROID_KEY", result.stdout)

    def test_api_key_inside_firebase_base64_is_searched(self):
        """FIREBASE_BASE64_ の名前は、base64 を戻した中の API キーを探す。"""
        (self.derived_data / "build.db").write_text(f'"api_key": "{PLANTED_GOOGLE_VALUE}"')
        result = self.run_check({"FIREBASE_BASE64_ANDROID": firebase_base64(PLANTED_GOOGLE_VALUE)})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("::error::FIREBASE_BASE64_ANDROID", result.stdout)

    def test_string_one_character_shorter_than_api_key_inside_firebase_base64_is_not_searched(self):
        """base64 を戻した中の、API キーの形より 1 文字短い文字列は探さない。"""
        (self.derived_data / "build.db").write_text(PLANTED_GOOGLE_VALUE[:-1])
        self.assertEqual(self.run_check({"FIREBASE_BASE64_ANDROID": firebase_base64(PLANTED_GOOGLE_VALUE[:-1] + ".")}).returncode, 0)

    def test_api_key_inside_base64_of_other_name_is_not_searched(self):
        """FIREBASE_BASE64_ で始まらない名前は、base64 を戻した中を探さない。"""
        (self.derived_data / "build.db").write_text(PLANTED_GOOGLE_VALUE)
        self.assertEqual(self.run_check({"FIREBASE_IOS": firebase_base64(PLANTED_GOOGLE_VALUE)}).returncode, 0)

    def test_firebase_base64_string_itself_is_searched(self):
        """FIREBASE_BASE64_ の名前は、base64 の文字列そのものも探す。"""
        (self.derived_data / "build.db").write_text(firebase_base64(PLANTED_GOOGLE_VALUE))
        self.assertEqual(self.run_check({"FIREBASE_BASE64_ANDROID": firebase_base64(PLANTED_GOOGLE_VALUE)}).returncode, 1)

    def test_value_outside_app_fails_even_when_another_value_of_the_same_name_is_in_app(self):
        """1 つの名前が持つ値の 1 つが artifact にあっても、外にだけある別の値は失敗にする。"""
        (self.app_dir / "config").write_text(PLANTED_GOOGLE_VALUE)
        (self.derived_data / "build.db").write_text(OTHER_PLANTED_GOOGLE_VALUE)
        result = self.run_check({"FIREBASE_BASE64_ANDROID": firebase_base64(PLANTED_GOOGLE_VALUE, OTHER_PLANTED_GOOGLE_VALUE)})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["exposed"], {"FIREBASE_BASE64_ANDROID": 1})

    def test_invalid_firebase_base64_fails(self):
        """base64 として戻せない FIREBASE_BASE64_ の値は、通さずに失敗にする。"""
        self.assertNotEqual(self.run_check({"FIREBASE_BASE64_ANDROID": "a"}).returncode, 0)

    def test_all_secrets_empty_fails(self):
        """探す値が 1 つも無い時は、何も確かめずに通さず失敗にする。"""
        (self.derived_data / "build.db").write_text("nothing")
        result = self.run_check({"IOS_KEY": "", "ANDROID_KEY": "  "})
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("探す Secrets の値が 1 つも無い", result.stdout)

    def test_empty_secret_is_skipped_when_another_has_value(self):
        """空の値の名前は探さず、値のある名前だけを探す。"""
        (self.derived_data / "build.db").write_text("nothing")
        result = self.run_check({"IOS_KEY": PLANTED_VALUE, "ANDROID_KEY": ""})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.summary(result)["checked"], ["IOS_KEY"])

    def test_missing_and_empty_cache_paths_pass(self):
        """無いパス・空のディレクトリ・空の行は、何も探さずに通す (空の行を作業ディレクトリの全体として探さない)。"""
        (self.root / "empty").mkdir()
        (self.root / "not-cached.txt").write_text(PLANTED_VALUE)
        self.assertEqual(self.run_check({"IOS_KEY": PLANTED_VALUE}, cache_paths=("missing", "empty", "")).returncode, 0)

    def test_directory_named_like_a_value_is_not_read(self):
        """ディレクトリは読まない (名前が値と同じでも数えない)。"""
        (self.derived_data / PLANTED_VALUE).mkdir()
        self.assertEqual(self.run_check({"IOS_KEY": PLANTED_VALUE}).returncode, 0)

    def test_symlink_to_file_outside_cache_is_not_read(self):
        """symlink は読まない (キャッシュにはリンクとして入り、指す先の中身は入らない)。"""
        (self.root / "outside.txt").write_text(PLANTED_VALUE)
        (self.derived_data / "link").symlink_to(self.root / "outside.txt")
        self.assertEqual(self.run_check({"IOS_KEY": PLANTED_VALUE}).returncode, 0)

    def test_error_lists_paths_up_to_the_limit_with_total_count(self):
        """エラーの注釈は、パスをスクリプトの上限の件数まで出し、全体の件数を併記する。"""
        reported_path_limit = runpy.run_path(str(SCRIPT))["REPORTED_PATH_LIMIT"]
        for file_count in (reported_path_limit, reported_path_limit + 1):
            with self.subTest(file_count=file_count):
                for index in range(file_count):
                    (self.derived_data / f"file-{index}").write_text(PLANTED_VALUE)
                error = next(line for line in self.run_check({"ANDROID_KEY": PLANTED_VALUE}).stdout.splitlines() if line.startswith("::error::"))
                self.assertIn(f"({file_count} 件)", error)
                self.assertEqual(len(ast.literal_eval(error.split(": ", 1)[1])), reported_path_limit)


def workflow_parts_around_session_job():
    """workflow を session job の見出しで分け、前 (workflow 全体の指定と build job) と後ろ (session job の中身) の 2 つの文字列を返す。"""
    return WORKFLOW.read_text().split("\n  session:\n")


def workflow_steps():
    """build job の step ごとの文字列を、ファイルに書かれた順に返す (先頭の要素は最初の step より前の部分)。"""
    return re.split(r"\n      - ", workflow_parts_around_session_job()[0])


def step_index(marker):
    """marker を含む最初の step の、workflow_steps() の中の位置を返す。"""
    return next(index for index, step in enumerate(workflow_steps()) if marker in step)


def check_step():
    """検査のスクリプトを実行する step の文字列を返す。"""
    return workflow_steps()[step_index("verify-build-cache-secrets.py")]


def checked_secret_names():
    """検査の step の SECRET_NAMES に書かれた名前の集合を返す。"""
    return set(re.search(r"SECRET_NAMES: >-\n((?: +[A-Z0-9_ ]+\n)+)", check_step()).group(1).split())


def names_passed_from_secrets(workflow_part):
    """workflow の一部の文字列の中で、env に Secrets から渡している名前の集合を返す。"""
    return set(re.findall(r"^ +([A-Z0-9_]+): \$\{\{ secrets\.", workflow_part, flags=re.MULTILINE))


class WorkflowTest(unittest.TestCase):
    """workflow の build job が、ビルドキャッシュに秘密の値を入れない並びと指定になっていることを確かめる。"""

    def test_checked_paths_equal_restored_and_saved_paths(self):
        """復元・検査・保存の 3 か所のパスの一覧が一致する (保存するパスを足した時に、検査しないパスができない)。"""
        path_lists = [
            [line.strip() for line in block.splitlines()]
            for block in re.findall(r"^ +(?:path|BUILD_CACHE_PATHS): \|\n((?: +\S.*\n)+?)(?= +[\w-]+:|\n)", WORKFLOW.read_text(), flags=re.MULTILINE)
        ]
        self.assertEqual(len(path_lists), 3, path_lists)
        self.assertEqual(path_lists[0], path_lists[1])
        self.assertEqual(path_lists[0], path_lists[2])

    def test_check_runs_on_every_run_of_default_branch_before_save(self):
        """検査の step は、保存の step より前にあり、デフォルトブランチの run (push と手動起動) の全てで動く条件を持つ。

        保存の action が保存するのはデフォルトブランチの run だけで、push の対象は main だけのため、
        `github.ref_name == github.event.repository.default_branch` の側が手動起動の main を、`push` の側が push の main を受ける。
        """
        self.assertIn("if: github.event_name == 'push' || github.ref_name == github.event.repository.default_branch\n", check_step())
        self.assertLess(step_index("verify-build-cache-secrets.py"), step_index("build-cache-save@"))

    def test_cache_is_restored_after_xcode_is_selected(self):
        """復元の step は、Xcode を選ぶ step より後にある (キャッシュのキーに、選ばれている Xcode の版が入る)。"""
        self.assertLess(step_index("setup-xcode@"), step_index("build-cache-restore@"))

    def test_check_step_receives_every_value_it_is_told_to_search(self):
        """検査の step の SECRET_NAMES は、その step の env に Secrets から渡す名前と、Secrets 以外から来る 2 つの名前に一致する。

        Secrets 以外から来るのは、Secret Manager から取って job の環境に入れる GOOGLE_MAPS_API_KEY_IOS_DEV と、
        runner が step の環境に入れる ACTIONS_ID_TOKEN_REQUEST_TOKEN。スクリプトは値が空の名前を探さないため、
        名前だけあって値を渡していない Secrets があると、その値は検査されない。
        """
        self.assertEqual(checked_secret_names(), names_passed_from_secrets(check_step()) | {"GOOGLE_MAPS_API_KEY_IOS_DEV", "ACTIONS_ID_TOKEN_REQUEST_TOKEN"})

    def test_every_secret_passed_to_a_step_is_checked(self):
        """build job の step の env に Secrets から渡す名前は、全て検査の SECRET_NAMES に入っている (Secrets を足した時に検査から漏れない)。"""
        self.assertEqual(names_passed_from_secrets(workflow_parts_around_session_job()[0]) - checked_secret_names(), set())

    def test_secrets_are_not_passed_to_whole_build_job(self):
        """Secrets は build job の step の中だけで参照し、job か workflow の全体に効く指定では参照しない。

        job の env で渡した値は、Xcode が DerivedData に書き残してビルドキャッシュに入る (workflow の「Restore app secrets」のコメント)。
        step の env の値は 10 文字以上の字下げで書かれるため、それより浅い行を、job か workflow の全体に効く指定とみなす。
        """
        self.assertEqual(re.findall(r"^ {0,9}(?![ #]).*\$\{\{.*\bsecrets\b.*", workflow_parts_around_session_job()[0], flags=re.MULTILINE), [])

    def test_artifact_is_uploaded_only_on_manual_run(self):
        """artifact を上げる step は、手動起動の run でだけ動く (push の run には artifact を使う session job が無い)。"""
        self.assertRegex(workflow_steps()[step_index("actions/upload-artifact@")], r"(?m)^(?: {8})?if: github\.event_name == 'workflow_dispatch'$")

    def test_session_job_runs_only_on_manual_run(self):
        """session job は、手動起動の run でだけ動く (push の run ではセッションの入力が無い)。"""
        self.assertRegex(workflow_parts_around_session_job()[1], r"(?m)^ {4}if: github\.event_name == 'workflow_dispatch'$")

    def test_steps_that_write_cache_paths_drop_oidc_request_variables(self):
        """保存するパスに書く step (pub get・ビルド) は、OIDC のトークンを取るための環境変数を消してから実行する。"""
        for command in ("flutter pub get", "flutter build ios"):
            with self.subTest(command=command):
                step = next(step for step in workflow_steps() if re.search(rf"^ +{command}", step, flags=re.MULTILINE))
                self.assertLess(step.index("unset ACTIONS_ID_TOKEN_REQUEST_TOKEN ACTIONS_ID_TOKEN_REQUEST_URL"), step.rindex(command))


if __name__ == "__main__":
    unittest.main()
