"""从根目录 version.py 读取 now_version，输出 `<version> <build_number>`，供移动端构建脚本对齐版本号。"""

from __future__ import annotations

import os
import re
import sys


def main() -> int:
    repo_root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
    version_file = os.path.join(repo_root, "version.py")
    with open(version_file, encoding="utf-8") as f:
        text = f.read()
    match = re.search(r'now_version\s*=\s*["\'](\d+)\.(\d+)\.(\d+)["\']', text)
    if not match:
        print(f"无法从 {version_file} 解析 now_version", file=sys.stderr)
        return 1
    major, minor, patch = (int(x) for x in match.groups())
    build_number = major * 1_000_000 + minor * 1000 + patch
    print(f"{major}.{minor}.{patch} {build_number}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
