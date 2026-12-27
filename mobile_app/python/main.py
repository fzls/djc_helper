"""serious_python 内嵌 Python 入口。"""

from __future__ import annotations

import os
import sys
import traceback


def _find_app_dir() -> str:
    candidates: list[str] = []
    env_dir = os.environ.get("DJC_MOBILE_APP_DIR", "")
    if env_dir:
        candidates.append(env_dir)
    if "__file__" in globals():
        candidates.append(os.path.dirname(os.path.abspath(__file__)))  # type: ignore[name-defined]
    cwd = os.getcwd()
    candidates.extend([cwd, os.path.join(cwd, "app"), os.path.join(cwd, "flet", "app")])
    for c in candidates:
        if os.path.isdir(os.path.join(c, "_core")):
            return c
    return env_dir or cwd


APP_DIR = _find_app_dir()
for _p in (os.path.join(APP_DIR, "_core"), APP_DIR):
    if os.path.isdir(_p) and _p not in sys.path:
        sys.path.insert(0, _p)
os.environ.setdefault("DJC_MOBILE_APP_DIR", APP_DIR)


def main() -> None:
    try:
        from mobile_adapter.bootstrap import bootstrap

        bootstrap()
        from mobile_adapter.runtime import run_forever

        run_forever()
    except Exception as e:  # noqa: BLE001
        msg = f"Python 运行时启动失败: {e}\n{traceback.format_exc()}"
        try:
            crash_dir = os.environ.get("DJC_MOBILE_DATA_DIR") or os.getcwd()
            with open(os.path.join(crash_dir, "python_startup_error.txt"), "w", encoding="utf-8") as f:
                f.write(msg)
        except Exception:
            pass
        try:
            print(msg, file=sys.stderr)
        except Exception:
            pass
        try:
            from mobile_adapter.bridge import call

            call("runtime.log", {"level": "ERROR", "text": msg}, timeout=10)
        except Exception:
            pass


if __name__ == "__main__":
    main()
