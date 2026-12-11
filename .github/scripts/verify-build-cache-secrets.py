#!/usr/bin/env python3
"""ビルドキャッシュに保存するパスに、公開済みの artifact (.app) に入っていない Secrets の値が無いことを確かめる。

Actions cache は fork からの PR の run にも main のキャッシュを読ませる
(https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching の「Restrictions for accessing a cache」) ため、
キャッシュに入った値は誰でも読める。誰でも取得できる artifact (.app) に入っている値は、キャッシュにあっても公開の範囲が広がらないので通す。

使い方 (リポジトリのルートで実行する。`-I` は、作業ディレクトリに置かれた同名のファイルを標準ライブラリの代わりに読ませないため):
  python3 -I .github/scripts/verify-build-cache-secrets.py

環境変数:
  BUILD_CACHE_PATHS  保存するパス (1 行に 1 つ。先頭の ~ はホームディレクトリ)
  SECRET_NAMES       探す値を持つ環境変数の名前 (空白区切り)。FIREBASE_BASE64_ で始まる名前は、base64 を戻した中の API キーも探す
  APP_DIR            artifact に上げるディレクトリ
  PUBLIC_SOURCES_DIR 公開リポジトリから取得したソースのディレクトリ。この下は探さない

exit code: 0 = artifact の外にだけある値は無い、1 = ある・探す値が 1 つも無い (Secrets が全て空だと何も確かめずに通ってしまうため)
"""
import base64
import gzip
import json
import os
import re
import sys
from pathlib import Path


def search_targets(secret_names):
    """名前ごとの探すバイト列。値が空の名前は含めない。"""
    targets = {}
    for name in secret_names:
        value = os.environ.get(name, "").strip()
        if not value:
            continue
        targets[name] = [value.encode()]
        if name.startswith("FIREBASE_BASE64_"):
            targets[name] += re.findall(rb"AIza[0-9A-Za-z_-]{35}", base64.b64decode(value, validate=False))
    return targets


def searchable_bytes(path):
    """ファイルの中身。Xcode のビルドログ (.xcactivitylog) は gzip で保存されるため、展開した中身も足す。"""
    file_bytes = path.read_bytes()
    if path.suffix != ".xcactivitylog":
        return file_bytes
    try:
        return file_bytes + gzip.decompress(file_bytes)
    except (gzip.BadGzipFile, EOFError):
        return file_bytes


def main():
    app_dir = Path(os.environ["APP_DIR"]).resolve()
    public_sources_dir = Path(os.environ["PUBLIC_SOURCES_DIR"]).resolve()
    targets = search_targets(os.environ["SECRET_NAMES"].split())
    if not targets:
        print("::error::探す Secrets の値が 1 つも無い (SECRET_NAMES の環境変数が全て空)")
        return 1

    in_app, outside_app = set(), {}
    for cache_path in os.environ["BUILD_CACHE_PATHS"].split("\n"):
        if not cache_path.strip():
            continue
        for path in Path(cache_path.strip()).expanduser().rglob("*"):
            # symlink はリンクとして保存され、指す先の中身はキャッシュに入らない (指す先が保存するパスの中なら、そのファイルとして探す)
            if path.is_symlink() or not path.is_file():
                continue
            parents = path.resolve().parents
            if public_sources_dir in parents:
                continue
            file_bytes = searchable_bytes(path)
            for name, values in targets.items():
                if any(value in file_bytes for value in values):
                    if app_dir in parents:
                        in_app.add(name)
                    else:
                        outside_app.setdefault(name, []).append(str(path))

    exposed = sorted(name for name in outside_app if name not in in_app)
    for name in exposed:
        # 注釈を読める長さにとどめるため、パスは先頭の 5 件だけ出す (全体の件数は併記する)
        print(f"::error::{name} の値が、artifact (.app) に無いのにビルドキャッシュのパスにある ({len(outside_app[name])} 件): {outside_app[name][:5]}")
    print("::notice::build cache secret check: " + json.dumps({"checked": sorted(targets), "in_app": sorted(in_app), "outside_app": {name: len(paths) for name, paths in sorted(outside_app.items())}}))
    return 1 if exposed else 0


if __name__ == "__main__":
    sys.exit(main())
