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
import json
import os
import re
import sys
import zlib
from pathlib import Path

# gzip のファイルの先頭 2 バイト (RFC 1952 の ID1・ID2)
GZIP_MAGIC = b"\x1f\x8b"
# gzip のメンバーの先頭にある、必ずある部分のバイト数 (RFC 1952 の ID1 から OS まで)
GZIP_FIXED_HEADER_BYTES = 10
# gzip のヘッダーの FLG の位置と、その後ろに任意の部分があることを示すビット (RFC 1952 の FLG)
GZIP_FLAGS_OFFSET = 3
GZIP_FLAG_HEADER_CRC = 0x02
GZIP_FLAG_EXTRA = 0x04
GZIP_FLAG_NAME = 0x08
GZIP_FLAG_COMMENT = 0x10
# FLG が追加の欄を示す時に、その欄の先頭にある長さの値のバイト数 (RFC 1952 の XLEN)
GZIP_EXTRA_LENGTH_BYTES = 2
# FLG がヘッダーの CRC を示す時に、ヘッダーの末尾にある CRC のバイト数 (RFC 1952 の CRC16)
GZIP_HEADER_CRC_BYTES = 2
# gzip のメンバーの末尾にある CRC32 と元のサイズの合計のバイト数 (RFC 1952 の CRC32・ISIZE)
GZIP_TRAILER_BYTES = 8
# Google の API キーの形。gitleaks の gcp-api-key の規則 (https://github.com/gitleaks/gitleaks/blob/master/config/gitleaks.toml) と同じ
GOOGLE_API_KEY_PATTERN = rb"AIza[\w-]{35}"
# エラーの注釈に出すパスの上限。注釈を 1 画面で読める長さにとどめる (全体の件数は併記する)
REPORTED_PATH_LIMIT = 5


def search_targets(secret_names):
    """名前ごとの探すバイト列の一覧を返す。値が空の名前は含めない。"""
    targets = {}
    for name in secret_names:
        value = os.environ.get(name, "").strip()
        if not value:
            continue
        targets[name] = [value.encode()]
        if name.startswith("FIREBASE_BASE64_"):
            targets[name] += re.findall(GOOGLE_API_KEY_PATTERN, base64.b64decode(value))
    return targets


def gzip_compressed_data_offset(gzip_bytes):
    """gzip のメンバーの先頭のヘッダーを読み、圧縮されたデータが始まる位置を返す。ヘッダーが途中で切れていれば None を返す。"""
    if len(gzip_bytes) < GZIP_FIXED_HEADER_BYTES:
        return None
    flags = gzip_bytes[GZIP_FLAGS_OFFSET]
    offset = GZIP_FIXED_HEADER_BYTES
    if flags & GZIP_FLAG_EXTRA:
        offset += GZIP_EXTRA_LENGTH_BYTES + int.from_bytes(gzip_bytes[offset:offset + GZIP_EXTRA_LENGTH_BYTES], "little")
    for zero_terminated_field in (GZIP_FLAG_NAME, GZIP_FLAG_COMMENT):
        if flags & zero_terminated_field:
            terminator = gzip_bytes.find(b"\x00", offset)
            if terminator == -1:
                return None
            offset = terminator + 1
    if flags & GZIP_FLAG_HEADER_CRC:
        offset += GZIP_HEADER_CRC_BYTES
    return offset if offset <= len(gzip_bytes) else None


def gzip_contents(gzip_bytes):
    """gzip のバイト列を、連結されたメンバーを先頭から順に展開して返す。gzip でなければ空を返す。

    メンバーの末尾の CRC32・サイズは確かめない (合わないことを理由に、中の値を探さずに通さないため)。
    途中で切れたメンバーは、読めたところまでを返す。ヘッダーか圧縮されたデータそのものが読めないメンバーに当たったら、
    そのメンバーと後ろのメンバーは展開せず、それより前のメンバーの中身だけを返す。
    """
    contents = b""
    while gzip_bytes.startswith(GZIP_MAGIC):
        offset = gzip_compressed_data_offset(gzip_bytes)
        if offset is None:
            break
        # 負の wbits は、ヘッダーと末尾の無い圧縮データとして読ませる指定 (https://docs.python.org/3/library/zlib.html#zlib.decompress の wbits の表)
        member = zlib.decompressobj(wbits=-zlib.MAX_WBITS)
        try:
            contents += member.decompress(gzip_bytes[offset:])
        except zlib.error:
            break
        gzip_bytes = member.unused_data[GZIP_TRAILER_BYTES:]
    return contents


def searchable_bytes(path):
    """ファイルの中身を返す。gzip のファイル (Xcode のビルドログ等) は、展開した中身を後ろに足す。"""
    file_bytes = path.read_bytes()
    return file_bytes + gzip_contents(file_bytes)


def main():
    """環境変数 (冒頭の一覧) を読んで保存するパスを探し、exit code (冒頭の定義) を返す。

    標準出力には、artifact の外にだけある値を持つ名前ごとの `::error::` と、集計の `::notice::` (GitHub Actions の注釈) を出す。
    値が artifact にあるかは名前ごとではなく値ごとに判定する (1 つの名前が複数の値を持つ時に、1 つが artifact にあるだけで残りを通さないため)。
    """
    app_dir = Path(os.environ["APP_DIR"]).resolve()
    public_sources_dir = Path(os.environ["PUBLIC_SOURCES_DIR"]).resolve()
    targets = search_targets(os.environ["SECRET_NAMES"].split())
    if not targets:
        print("::error::探す Secrets の値が 1 つも無い (SECRET_NAMES の環境変数が全て空)")
        return 1

    values_in_app, paths_outside_app = set(), {}
    for cache_path in os.environ["BUILD_CACHE_PATHS"].split("\n"):
        if not cache_path.strip():
            continue
        for path in Path(cache_path.strip()).expanduser().rglob("*"):
            # actions/cache は tar に symlink をたどる指定 (-h) を付けないため、symlink はリンクとして保存され、指す先の中身は入らない
            # (https://github.com/actions/toolkit/blob/main/packages/cache/src/internal/tar.ts の getTarArgs)
            if path.is_symlink() or not path.is_file():
                continue
            parents = path.resolve().parents
            if public_sources_dir in parents:
                continue
            file_bytes = searchable_bytes(path)
            for name, values in targets.items():
                for value in values:
                    if value not in file_bytes:
                        continue
                    if app_dir in parents:
                        values_in_app.add((name, value))
                    else:
                        paths_outside_app.setdefault((name, value), []).append(str(path))

    exposed_paths = {}
    for (name, value), paths in paths_outside_app.items():
        if (name, value) not in values_in_app:
            exposed_paths.setdefault(name, []).extend(paths)
    for name, paths in sorted(exposed_paths.items()):
        print(f"::error::{name} の値が、artifact (.app) に無いのにビルドキャッシュのパスにある ({len(paths)} 件): {paths[:REPORTED_PATH_LIMIT]}")
    print("::notice::build cache secret check: " + json.dumps({
        "checked": sorted(targets),
        "in_app": sorted({name for name, _ in values_in_app}),
        "outside_app": sorted({name for name, _ in paths_outside_app}),
        "exposed": {name: len(paths) for name, paths in sorted(exposed_paths.items())},
    }))
    return 1 if exposed_paths else 0


if __name__ == "__main__":
    sys.exit(main())
