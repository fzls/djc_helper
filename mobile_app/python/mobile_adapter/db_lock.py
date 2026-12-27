"""三类写路径的线程安全补丁：DBInterface / util.with_cache / urls 直接写。

由 bootstrap.install_db_locks() 正式安装。锁只包住读-改-写临界区，
不包住网络请求，避免把 HTTP 活动并发串行化。
"""
from __future__ import annotations

import datetime
import json
import os
import tempfile
import threading
import time
from contextlib import contextmanager
from typing import Any

from .platform import _atomic_write_text

_DB_LOCK = threading.RLock()
_FILE_REPLACE_LOCK = threading.Lock()


def _atomic_save_db(db: Any) -> None:
    from util import format_now

    db_file = db.prepare_env_and_get_db_filepath()
    with _DB_LOCK:
        if not os.path.isfile(db_file):
            db.create_at = format_now()
        db.save_at = format_now()
        db.file_created = True
        db.version = db.get_version()
        from data_struct import to_raw_type

        data = json.loads(json.dumps(to_raw_type(db)))
        _atomic_write_text(db_file, json.dumps(data, ensure_ascii=False, indent=2))


def _locked_load(db: Any) -> Any:
    with _DB_LOCK:
        return _ORIGINAL_LOAD(db)


def _locked_update(db: Any, op: Any) -> Any:
    # 回调经核查为纯内存赋值，无网络调用；整段读-改-写持锁
    with _DB_LOCK:
        _ORIGINAL_LOAD(db)
        res = op(db)
        _atomic_save_db(db)
        return res


_ORIGINAL_LOAD: Any = None


def _patch_db_interface(db_def: Any) -> None:
    global _ORIGINAL_LOAD
    _ORIGINAL_LOAD = db_def.DBInterface.load
    db_def.DBInterface.load = _locked_load
    db_def.DBInterface.save = _atomic_save_db
    db_def.DBInterface.update = _locked_update


def _patch_with_cache(util: Any) -> None:
    original_with_cache = util.with_cache

    def safe_with_cache(
        cache_category,
        cache_key,
        cache_miss_func,
        cache_value_unmarshal_func=None,
        cache_validate_func=None,
        cache_hit_func=None,
        cache_max_seconds=0,
        force_update=False,
        return_none_on_exception=False,
        *args,
        **kwargs,
    ):
        from db import CacheDB, CacheInfo

        def _load_cache():
            return CacheDB().with_context(cache_category).load()

        cached_value = ""
        with _DB_LOCK:
            db = _load_cache()
            if cache_key in db.cache:
                cache_info = db.cache[cache_key]
                if cache_value_unmarshal_func is not None:
                    cache_info.value = cache_value_unmarshal_func(cache_info.value)
                cached_value = cache_info.value
                if not force_update:
                    if (
                        cache_info.get_update_at() + datetime.timedelta(seconds=cache_max_seconds) >= util.get_now()
                        or cache_max_seconds == util.never_expired_cache_seconds
                    ):
                        if cache_validate_func is None or cache_validate_func(cache_info.value):
                            if cache_hit_func:
                                cache_hit_func(cache_info.value)
                            return cache_info.value

        # 网络请求在锁外执行
        try:
            latest_value = cache_miss_func()
        except Exception:
            if not return_none_on_exception:
                latest_value = cached_value
            else:
                latest_value = None

        cache_info = CacheInfo()
        cache_info.value = latest_value
        cache_info.set_update_at()

        # 锁内重新 load 并合并本次 key，避免并发丢更新
        with _DB_LOCK:
            db = _load_cache()
            db.cache[cache_key] = cache_info
            _atomic_save_db(db)

        return latest_value

    util.with_cache = safe_with_cache


@contextmanager
def _atomic_open_text(filepath: str, mode: str, encoding: str = "utf-8"):
    fd, tmp = tempfile.mkstemp(prefix=".tmp_", dir=os.path.dirname(filepath) or ".")
    try:
        with os.fdopen(fd, mode, encoding=encoding) as f:
            yield f
        with _FILE_REPLACE_LOCK:
            for attempt in range(5):
                try:
                    os.replace(tmp, filepath)
                    break
                except PermissionError:
                    if attempt == 4:
                        raise
                    time.sleep(0.02)
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass


def _patch_urls_writes(urls: Any) -> None:
    import builtins

    original_open = builtins.open

    def safe_open(file, mode="r", *args, **kwargs):
        if isinstance(file, (str, os.PathLike)) and "w" in mode and "b" not in mode:
            return _atomic_open_text(os.fspath(file), mode, kwargs.get("encoding", "utf-8"))
        return original_open(file, mode, *args, **kwargs)

    urls.open = safe_open


def install_db_locks(db_def: Any = None, util: Any = None, urls: Any = None) -> None:
    if db_def is None:
        import db_def as db_def  # type: ignore[no-redef]
    if util is None:
        import util as util  # type: ignore[no-redef]
    _patch_db_interface(db_def)
    _patch_with_cache(util)
    if urls is None:
        import urls as urls  # type: ignore[no-redef]
    _patch_urls_writes(urls)
