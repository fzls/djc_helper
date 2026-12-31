# 小助手移动端 App v1 设计方案（Android 先行，iOS 复用）

> v4.1 修订：第四轮审核已确认「方案文档层面通过，可进入 P0」。本版补齐 P0 门槛与不通过时的降级条件、运行入口配置一致性、敏感数据与系统备份防泄漏、闭包自检误报、selenium stub 层级、日志节流与首启契约。
>
> **落地状态（2026-12-28）**：第 1~11 节保留设计初期方案与取舍过程；最终实现范围（全功能配置/付费/其他功能、8 种登录模式、二维码导入、Android 前台服务/定时/自动更新等）、真机验证结果与已知限制以 **§14** 为准；iOS（P3）适配与 iPad 真机验证见 **§15**；Android/iOS 分发策略、正式打包与 GitHub Actions CI 自动化（含冒烟测试）见 **§16**。

## 1. 目标与已确认决策

| 决策项 | 结论 |
|---|---|
| 运行位置 | **全部在用户手机本地**，账号密码、Cookie/skey、配置、缓存均不出设备；不依赖远程电脑或服务器 |
| 分发 | 自架网盘 + QQ 群文件，不追求应用市场上架，包体积与审核不是约束 |
| 后台 | **v1 完全不考虑后台运行**，先把功能实现；跑通后再评估 Android 前台服务/WorkManager、iOS BGTaskScheduler 等；用户切后台导致运行中断属预期行为 |
| 账号范围 | **v1 只支持单账号**；多账号及并发登录留到 P2 再设计 |
| 技术栈 | Flutter（UI + WebView）+ `serious_python`（内嵌 CPython 3.12/3.13），dart-bridge 同进程通信 |
| PC 改动 | **仅 2 处**：新增 `activity_switches.py` + `config_ui.py` 改 1~2 行 import；其余 PC 源码零改动 |
| 登录 | **只保证 `QQLogin` 的公开输入/输出契约一致**，移动端用独立顶层全自动实现替换 `qq_login` 模块；v1 不支持 `by_hand`，只支持 `qr_login` / `auto_login` |
| 配置界面 | 复刻 `config_ui.py` 的 Tab / 折叠分组 / 中文标签 / 操作按钮（Clash 式结构同构），活跃活动开关表共用 |
| 并发 | v1 单账号串行；P2 再引入 `ThreadPoolExecutor` 多账号并发、登录串行与 DB 锁 |
| 落地顺序 | Android 先跑通，再复用到 iOS WKWebView |

## 2. 总体架构

```
┌───────────────────────── Flutter App (Dart) ─────────────────────────┐
│  配置界面(复刻 config_ui.py)   运行页/日志页   账号表单              │
│  ────────────────────────────────────────────────────────────────    │
│  Host Bridge (dart_bridge 双向)      InAppWebView (flutter_inappwebview)│
│   ├─ config.get / config.save        ├─ 顶层 ptlogin / 各目标域名     │
│   ├─ config.switches                 ├─ CookieManager(含 HttpOnly)   │
│   ├─ browser.* (open/eval/cookies)   ├─ 登录前 clearCookies          │
│   ├─ ui.alert / ui.confirm           └─ shouldOverrideUrlLoading     │
│   └─ runtime.log / runtime.print        拦截 mqq:// 拉起 QQ 与回跳    │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ dart_bridge (同进程请求-响应 + 命令)
┌───────────────────────────────▼──────────────────────────────────────┐
│  内嵌 CPython (serious_python)                                        │
│  ┌──────────────────── mobile_adapter/ ─────────────────────┐        │
│  │ bootstrap.py   stub→chdir→patch util/usage→装DB锁→注入   │        │
│  │ platform.py    平台函数、日志/stdout 回调                  │        │
│  │ browser.py     IMobileBrowser（顶层页面 + CookieManager） │        │
│  │ qq_login.py    同契约全自动登录实现（替换 sys.modules）    │        │
│  │ db_lock.py     DBInterface/with_cache/urls 三类补丁        │        │
│  │ runtime.py     配置 API、命令队列、单账号运行编排          │        │
│  └───────────────────────────┬───────────────────────────────┘        │
│                              │ 直接 import（同一份源码，不拷贝）       │
│  ┌───────────────────────────▼───────────────────────────────┐        │
│  │ 仓库根目录核心模块（完整闭包见 §4）+ utils/reference_data │
│  └───────────────────────────────────────────────────────────┘        │
└──────────────────────────────────────────────────────────────────────┘
```

**核心解耦点**：`djc_helper.py` 只 `from qq_login import LoginResult, QQLogin` 并调用 `QQLogin(...).login(...)` / `.qr_login(...)`，消费 `LoginResult` 的同名字段。移动端在 `sys.modules["qq_login"]` 注入 `mobile_adapter/qq_login.py`，**PC 的 `qq_login.py` 及其 11 处 `switch_to.frame`、PC 选择器与对应导入链全部不进入手机运行时**。

## 3. 文件与目录规划

### 仓库根目录改动（仅 2 处）
1. **新增 `activity_switches.py`**：无 Qt 依赖的纯数据模块，定义
   `act_category_to_act_desc_switch_list`、`expired_act_category_to_act_desc_switch_list`。
2. **`config_ui.py` 改 1~2 行**：顶部 `from activity_switches import ...`，在 `FunctionSwitchesConfigUi` 类内**保留同名类属性**：
   ```python
   act_category_to_act_desc_switch_list = act_category_to_act_desc_switch_list
   expired_act_category_to_act_desc_switch_list = expired_act_category_to_act_desc_switch_list
   ```
   保证 `config_ui.py:3250` / `:3276` 的 `self.act_category_to_act_desc_switch_list` 不报 `AttributeError`，内部逻辑完全不动。

### 新增 `mobile_app/`
```
mobile_app/
├── DESIGN.md
├── python/
│   ├── pyproject.toml
│   ├── requirements_mobile.txt
│   ├── main.py                   # bootstrap.bootstrap() → runtime.start()
│   └── mobile_adapter/
│       ├── bootstrap.py          # stub / chdir / patch / DB锁 / sys.modules 注入
│       ├── platform.py           # 平台函数、日志/stdout 回调
│       ├── browser.py            # IMobileBrowser + MobileBrowser
│       ├── qq_login.py           # 同契约全自动登录实现（核心）
│       ├── db_lock.py            # DBInterface / with_cache / urls 三类补丁
│       └── runtime.py            # 配置 API、dart_bridge 命令队列、单账号编排
├── flutter/
│   ├── lib/
│   │   ├── main.dart
│   │   ├── bridge/ webview/ config_ui/ runtime_ui/
│   └── pubspec.yaml
└── build/
    ├── sync_core.py              # 同步核心 .py + 资源 + 清洗后的首启模板 + 闭包自检
    └── build_android.sh / .bat
```

**忽略规则**：`.gitignore` / `.dockerignore` 补 `mobile_app/python/_core/`、`mobile_app/flutter/.dart_tool/`、`mobile_app/flutter/build/`、`mobile_app/python/build/`，防止 `Dockerfile` 的 `COPY . .` 把 Flutter 工程与构建产物打进镜像。

**`sync_core.py` 复用机制与闭包自检**：构建期把根目录核心模块与资源同步到 `mobile_app/python/_core/`（自动生成，不提交副本）；同时做**自动依赖闭包校验**（发现未同步的本地模块即报错），防止 PC 后续新增 import 时手机端漏同步。当前闭包共 44 个本地模块（已复核闭合）。自检**只扫模块顶层 import**，或维护「函数内可选导入」白名单（如 `util.py:393-394` 在 `message_box` 的 Windows/Qt 分支内的 `from PyQt5.QtWidgets import QApplication` / `from qt_wrapper import show_message`），避免误报缺 `qt_wrapper.py`。

## 4. 依赖闭包与资源文件

- **同步的本地模块**：`djc_helper.py`、`config.py`、`data_struct.py`、`dao.py`、`urls.py`、`setting.py`、`setting_def.py`、`settings/`、`game_info.py`、`encrypt.py`、`sign.py`、`network.py`、`db_def.py`、`db.py`、`first_run.py`、`json_parser.py`、`exceptions_def.py`、`black_list.py`、`server.py`、`version.py`、`activity_switches.py`、`util.py`、`log.py`、`const.py`、`usage_count.py`、`notice.py`、`show_usage.py`、`pool.py`；以及为 `main_def.get_user_buy_info` 兜底链所需的 `main_def.py`、`config_cloud.py`、`update.py`、`upload_lanzouyun.py`、`download.py`、`alist.py`、`compress.py`、`lanzou/`、`ga.py`、`ga4.py`。
- **不同步 / 被替换**：PC 的 `qq_login.py`（mobile 侧以同契约模块注入 `sys.modules`）、`config_ui.py`、`main.py`、`auto_updater.py`、`qt_wrapper.py`、`qt_collapsible_box.py`、各 `_*.py` 与 `test_*.py`。
- **非 `.py` 资源**：`utils/reference_data/djc_biz_list.json`（`game_info.py:24`）、`utils/reference_data/public_key.der`（`config.py:1110`）、`utils/reference_data/` 其余文件、`config.example.toml`。
- **首启配置模板安全**：**禁止直接拷贝开发机仓库根目录的 `config.toml`**（配置工具会回写，可能含真实账号/skey/密码，AGENTS.md 有专门提醒；本工作树当前是干净默认值，但不能依赖这一点）。构建脚本从 `config.example.toml` 生成清洗后的模板，并清空 `account_configs` 或显式设 `enable = false`，再打包进 App。首次启动时 seed 到 App **可写数据目录**的 `config.toml`；seed 触发点在 Python 初始化阶段（`bootstrap` 之后、`runtime.start` 之前），seed 前 `config.get` 返回**带完整默认字段且 `account_configs = []` 的空配置模板**（由 `Config()` 序列化生成，而非仅 `{"account_configs": []}`），不让 `load_config` 直接抛异常；seed 失败时经 `ui.alert` 明确提示并终止本次运行。代码目录与数据目录分离（iOS app bundle 只读），`os.chdir(user_data_dir)` 后再把 `_core` 与 `utils/reference_data` 加入 `sys.path` / 复制到数据目录。
- **依赖（`requirements_mobile.txt`）**：`requests`、`requests-toolbelt`、`chardet`、`charset-normalizer`、`pycryptodome`、`toml`、`colorlog`。**去掉 `selenium`**：`util.py:33` 仅顶层 `import selenium.common.exceptions`（`:106` 用 `TimeoutException`），stub 需建立 `selenium`、`selenium.common`、`selenium.common.exceptions` 三级模块层级与对应异常类属性，不能只放一个空模块。`psutil`、`leancloud`、`pywin32`、`PyQt5`、`selenium` 全用 `sys.modules` stub。

## 5. 移动端登录模块（同契约、独立全自动实现）

### 5.1 接口契约（与 PC `qq_login.py` 完全一致）
```python
class LoginResult(ConfigInterface):
    # 字段与默认值与 PC 完全一致，必须支持无参 LoginResult() 构造：
    # uin="", skey="", openid="", p_skey="", vuserid="", qc_openid="",
    # qc_k="", apps_p_skey="", xinyue_openid="", xinyue_access_token="",
    # qc_access_token="", qc_nickname="", iwan_openid="", iwan_access_token="",
    # common_openid="", common_access_token="", guanjia_skey_version=0

class QQLogin:
    login_type_auto_login = "账密自动登录"
    login_type_qr_login = "扫码登录"
    login_mode_normal / xinyue / qzone / guanjia / wegame /
    club_vip / iwan / supercore / djc / jinggai   # + login_mode_to_description

    def __init__(self, common_config, window_index=1): ...  # 兼容位置/关键字两种调用
    def login(self, account, password, login_mode: str, name="") -> LoginResult: ...
    def qr_login(self, login_mode: str, name="", account="") -> LoginResult: ...
    def check_and_download_chrome_ahead(self): pass         # no-op，兼容 main_def.py:248
```
- 实证调用点：`djc_helper.py:290/297/2530` 用 `QQLogin(self.common_cfg, window_index=window_index)`，`:11860` 用 `QQLogin(self.common_cfg)`；`djc_helper.py:11845` 依赖 `LoginResult().auto_update_config` 做缓存反序列化，`guanjia_skey_version`（`qq_login.py:118`）也必须存在。
- `LoginResult` 序列化/缓存（`.skey` 文件、`updateUinSkey`）语义一致。

### 5.2 `by_hand` 取舍
- PC 的 `djc_helper.py:244-249` 会把 `login_mode == "by_hand"` 分派到 `update_skey_by_hand`（`:251-286`，含 F12 提示、`os.popen("start ...")`、`input()`、`pause_and_exit(-1)`），手机不可用；PC 配置工具已注释「手动登录」选项（`config_ui.py:2315`）。
- **v1 明确不支持 `by_hand`**：手机配置界面只提供 `qr_login` / `auto_login`；读到旧配置中的 `by_hand` 时自动迁移为 `qr_login`；同时在 `bootstrap.py` 对 `DjcHelper.update_skey_by_hand` 做保护性 monkeypatch（改为移动端流程或友好报错），防止误触发桌面逻辑。

### 5.3 全自动登录流程（顶层页面，无 iframe）与降级策略
1. **基础登录**：顶层加载 `xui.ptlogin2.qq.com/cgi-bin/xlogin?...`（复用 PC 已实测的 `appid/daid` 映射）：
   - `auto_login`：按移动端实际登录页 DOM 自动填账密提交（PC 的 `#switcher_plogin/#u/#p/#login_button` 不直接假设存在，P0 实测移动 UA 下的选择器）；
   - `qr_login`：显示二维码，支持长按识别/手机 QQ 授权；
   - `style=39/35/42` 手机 QQ 一键授权作为单账号快捷入口。
   - v1 单账号，登录前清理 WebView CookieManager 防串号。
2. **各模式登录态补齐**：按 `login_mode` 对应的目标域名顶层依次打开，让 SSO 下发 Cookie，由 `CookieManager` 全量读取并映射到 `LoginResult` 字段。
   - **P0 产出实测参数表**：10 种模式逐一验证「顶层 URL/OAuth 参数 → 目标域名 → Cookie 名 → `LoginResult` 字段」。已知只有 `normal`/`qzone`/`club_vip`/`wegame` 调用过 `get_login_url`，其余 6 种（`xinyue`/`guanjia`/`iwan`/`supercore`/`jinggai`/`djc`）需从活动页/OAuth 流程反推（如 `guanjia` 的 `graph.qq.com/oauth2.0/authorize` 与 `uInfo101478239` cookie、`iwan` 的 `vqq_openid`/`vqq_access_token`）。
   - **降级策略（防止 P2 才发现做不完）**：P0 验证不通过的模式，降级为「WebView 展示活动页，由用户手动完成登录/授权，适配层只负责等待并采集 Cookie」或「该模式要求用户切到 `qr_login`」，不承诺全模式无人值守；**P1 MVP 只验收 `normal + qr_login`（或 `auto_login`）闭环**，其余模式放 P2 逐项推进。
3. **拉起 QQ App 与回跳（P0 验证）**：`style=39/35/42` 依赖外部 App 跳转，需实现 `shouldOverrideUrlLoading` 拦截自定义 scheme、Android 11+ `<queries>` 声明 QQ 包名、iOS `LSApplicationQueriesSchemes` / Universal Link，以及授权完成后回到 App 的 WebView 状态恢复。`IMobileBrowser` 需补 `open_external_app` / `on_resume` 定义。
4. **有效期缓存**：沿用 `.skey` 本地缓存与 `updateUinSkey`，有效期内不重复登录。

### 5.4 `IMobileBrowser`（不模拟 Selenium）
`open(url, user_agent)`、`eval_js(script)`、`get_cookies(url)`（含 HttpOnly）、`get_cookie(name)`、`clear_cookies()`、`current_url`、`wait_for_url/predicate`、`open_external_app`、`on_resume`。
- Android `CookieManager.getCookies` 常只返回 `name`/`value`，`domain`/`path` 由适配层补默认值；`get_cookie(name)` 每次实时查，不缓存旧快照。
- **不需要** `switch_to`、`set_window_size`、`get_property`、`is_enabled` 等 Selenium 兼容接口。

### 5.5 `bootstrap.py` 注入顺序（时机关键）
```python
install_module_stubs()                    # psutil / leancloud / pywin32 / selenium.common.exceptions
os.chdir(user_data_dir)                   # const.py 相对路径落在沙盒
import util; patch_util_platform_funcs()  # 所有 from util import ... 绑定新函数
import usage_count; patch_usage_count()   # server.py:5 绑定 increase_counter
install_db_locks()                        # §6 三类补丁正式步骤，不可漏装
import mobile_adapter.qq_login            # 必须在 stub/chdir/patch 之后才导入
sys.modules["qq_login"] = mobile_adapter.qq_login
import djc_helper; patch_by_hand(djc_helper)   # 保护性覆写 update_skey_by_hand
import config, main_def, activity_switches
```
> `mobile_adapter/qq_login.py` 不能在 `bootstrap.py` 顶部 import，且其自身模块顶层不 import 业务模块，避免提前拉起 `config`/`util`。
> `install_db_locks()` 明确 patch 清单与顺序：`DBInterface.load/save/update` 与 `util.with_cache` 可在 patch `util` 时安装；`urls.py` 的 `download_act_desc_js`/`download_ide_act_desc_json` 需先 `import urls` 再 patch（当前 `urls` 不依赖 `qq_login`，可安全前置，也可延迟到 `urls` import 后）。`with_cache` 补丁在锁内重读合并本次 key 时，必须保留异常时的旧缓存保底值与 `CacheInfo._update_at` 语义。

## 6. 并发、缓存与文件写入安全

- **v1**：单账号串行执行，天然无并发竞争；三类补丁仍先实现，为 P2 多账号打底。
- **P2 多账号并发**：`ThreadPoolExecutor(max_workers=max(1, min(4, len(accounts))))`，账号过滤用 `account_config.is_enabled()`（含 `in_safe_mode`/`disable_in_run_env_list`）+ `account_info.has_login()`，并遵循 `run_first_account_only`；登录/WebView/弹窗 marshal 到 Flutter 主线程串行。
- **三类写路径由 `db_lock.py` 正式安装**（`bootstrap.py` 中 `install_db_locks()`）：
  1. `DBInterface.load/save/update`：全局 `RLock` 包住读-改-写临界区，写盘「临时文件 → `os.replace`」。经核查 `djc_helper.py:5337/5347` 的 update 回调为纯内存赋值、无网络调用。
  2. `util.with_cache`（`util.py:1359-1413`，被 `djc_helper.py:1218/2425/3225/11839`、`urls.py:652/708`、`main_def.py:1866` 使用）：缓存 miss 时在锁外做 `cache_miss_func()` 网络请求，完成后**在锁内重新 `load` 并合并本次 key** 再原子 `save`；保留 `CacheInfo._update_at` 语义与「异常时保底用旧缓存值」逻辑，不能整体给 `with_cache` 加全局锁（会把网络串行化）。
  3. `urls.py:663-684` / `:719-736` 的 `download_act_desc_js` / `download_ide_act_desc_json` 直接 `open(..., "w")`：改为临时文件 + `os.replace`；失败返回空字符串时**不清空已有缓存**。

## 7. 配置界面、dart-bridge 双向调用与保存

- **dart-bridge 双向调用（P0 必验）**：
  - Python→Dart（同步请求-响应）：`config.get`、`config.save`、`config.switches`、`browser.open`、`browser.eval`、`browser.cookies`、`browser.clear`、`ui.alert`、`ui.confirm`、`runtime.log`、`runtime.print`。
  - Dart→Python：`runtime.start()`（**无参**）、`runtime.status()`。落地机制：Python `main.py` 启动后先通过 bridge 向 Dart 报 `ready`，随后阻塞在命令队列/回调上等待 Dart 调用；P0 核对当前 `dart_bridge` 版本的双向调用 API，若仅支持 Python→Dart，则退化为 Python 侧短轮询 Dart 命令队列。必须验证「Flutter 点运行 → Python 收到命令并启动」闭环，且期间 Python 调 Dart（`browser.*`/`config.*`/`ui.*`）不死锁。
  - **运行入口配置一致性**：`runtime.start()` 无参，Python 运行时重新读取已保存的 `config.toml`（唯一权威来源）；点击运行前 Flutter 强制/自动保存配置并提示，避免表单未保存导致「界面账号」与「运行配置」不一致。v1 配置界面限制/提示只保留一个有效账号，避免多账号被静默忽略。
  - **删除 `runtime.cancel()`**：v1 不实现中途取消，避免空承诺。
  - **日志输出体验**：PC 代码大量 `print` / `count_down`（`util.py:1422`，带 `\r` 刷新），Flutter 侧对 `runtime.print` 做按行缓冲与节流刷新，并对单次运行日志使用本地环形缓冲，避免高频消息与长时间运行内存膨胀。
- **结构同构**：顶层 Tab 顺序复刻 PC：`付费相关`、`其他功能`、`公共配置`、动态 `账号 Tab`；折叠分组与中文标签按 `config_ui.py` 复刻，手机端映射为「Tab 栏 + 折叠卡片 + 底部常驻操作条」。
- **P1 配置界面范围边界**：优先「账号表单（添加/编辑/删除）、登录模式（仅 `qr_login`/`auto_login`）、活跃开关表（共享）、公共配置核心项、保存与运行」主链路；付费页、旧版配置继承、备份查看、复杂列表编辑器简化或延后。
- **保存语义**：
  - Flutter 传字段路径 → 新值 JSON（按 TOML schema 明确 bool/int/float/str/list 类型），Python 基于**当前 config.toml 原始 raw dict** 深合并；数组字段采用**整数组替换**以表达删除项。
  - **最终写盘内容是深合并后的 raw dict 由 `toml.dump` 序列化**，不是 `to_raw_type(Config)`，避免 `Config().auto_update_config` 改写 `common.account_count` 等派生字段污染配置。
  - 校验使用独立的 `Config()` 副本并置 `g_exit_on_check_error = False`，避免 `config.py:1523-1527` 的 `pause_and_exit(-1)` 杀掉 App；不动全局 `g_config`。
  - 临时文件 + `os.replace` 原子写；**运行期间禁止配置保存**（或运行开始时对配置做内存快照）。

- **敏感数据与系统备份**（对应「账号密码、Cookie、skey 不出设备」承诺）：
  - Android：`android:allowBackup="false"`（API 31+ 同时配 `dataExtractionRules` / `fullBackupContent`），防止 `config.toml`、WebView Cookie、`.db_v2`、`.cached` 被系统云备份。
  - iOS：对沙盒内配置文件、`.cached`、`.db_v2` 设置 `isExcludedFromBackup = true`。
  - 日志过滤：正式包屏蔽敏感信息输出——`network.py:118/171` 的 `logger.debug(f"{ctx} cookies = {actual_cookies}")` 等日志在移动端降级/过滤，日志落盘与转发 UI 前统一脱敏 cookie/skey/password；PC `qq_login.py:2085` 的 `print_cookie()` 已随模块替换不再进入运行时。

## 8. 付费信息查询

`main_def.py` 顶层无 GUI 调用，`get_user_buy_info` 整条链路（600s 缓存、服务器 `/query_buy_info`、失败后 alist 网盘兜底、DLC 额外时长）均为纯 Python。移动端在 stub/patch 完成后直接 `from main_def import get_user_buy_info`，**PC 零改动、无第二份实现**。`pool.py` 只 import 不 spawn 子进程。

## 9. 打包与分发

**从 `mobile_app/flutter` 目录执行**（Python 与 `flutter` 同级，故路径为 `../python`）：
```bash
export SERIOUS_PYTHON_VERSION=3.12   # 同一 shell 环境变量同时作用于 package 与 flutter build
export SERIOUS_PYTHON_SITE_PACKAGES=$(pwd)/build/site-packages
export SERIOUS_PYTHON_APP=$(pwd)/build/app
dart run serious_python:main package ../python -p Android \
  -r -r -r ../python/requirements_mobile.txt
flutter build apk          # 自测
flutter build appbundle    # 分发
```
- `-r -r -r <file>` 是 `serious_python` 官方要求的三次 `-r` 写法；默认 Python 版本已是 3.14，故显式 pin 3.12。
- **Android 实际要求**：仅需 `minSdk 23+`；按 serious_python 现行官方文档，**不需要** `ndkVersion`、`packagingOptions`/`useLegacyPackaging`、`keepDebugSymbols`、`doNotStrip`、`android:extractNativeLibs`、`android.bundle.enableUncompressedNativeLibs`。
- **iOS 阶段**：`ios/Podfile` 设 `platform :ios, '15.0'`，`SERIOUS_PYTHON_BUNDLE_ID` 在 P0/P3 按当前 serious_python 文档核对是否仍需同时传给 `package` 与 `flutter build`，补 WKWebView 的 CookieManager 实现，`flutter build ipa` + 签名侧载。
- 产物由自架网盘 / QQ 群文件分发，应用内不做自动更新器。

## 10. 分阶段实施与验收

**P0 可行性验证（先验证再写业务；任一不通过则先降级范围，不得直接进入 P1/P2）**
1. **dart_bridge 双向调用**：Python 报 ready 后能接收 Dart 的 `runtime.start`，Flutter 点运行有响应；验证真实速度与阻塞表现，以及期间 Python 调 Dart（`browser.*`/`config.*`/`ui.*`）不死锁；验证 Python 子线程/主线程调用约定。
2. **登录契约与外跳**：`normal` 顶层登录 + HttpOnly Cookie 采集，验证 `shouldOverrideUrlLoading` 拉起手机 QQ 与回跳恢复、Android 11+ `<queries>` 与 iOS `LSApplicationQueriesSchemes`；10 种 `login_mode` 产出「顶层 URL/OAuth 参数 → 目标域名 → Cookie 名 → `LoginResult` 字段」实测表与不可达模式的降级结论；验证移动 UA 下的登录页 DOM 选择器。
3. **依赖闭包与首启**：从 `config.example.toml` 清洗生成模板、补齐 stub/资源、闭包自检通过后，手机内完成 `import djc_helper → load_config → 跑 1 个免费活动`；验证 `multiprocessing` 可 import（只 import 不 spawn）；`pycryptodome` 无目标 ABI wheel 时，兼容 shim 必须覆盖 `data_struct.py` 的 AES-ECB 加解密与 `sign.py` 的 RSA PKCS1_v1_5 公钥加密，且 `cryptography` 目标 ABI wheel 可用。
4. **三类写路径原子性**：`with_cache`、`urls.py` 直接写、DB 读改写均不产生半截文件或丢更新，并形成验证记录。

**P0 结束必须产出**：① 10 模式登录参数/降级表；② dart_bridge 双向调用闭环证明；③ 手机内 `import djc_helper → load_config → 跑 1 个免费活动` 记录；④ 三类写路径原子性验证结果。若 ① 或 ② 不通过，应先降级范围（例如只保证 `normal/qr_login` 或改为活动页人工交互模式），不直接进入 P1/P2。

| 阶段 | 目标 | 验收标准 |
|---|---|---|
| P1 Android MVP | 单账号 `normal + qr_login`（或 `auto_login`）闭环；配置界面主链路 + 共享开关表；跑通免费活动一轮 | 手机本地完成添加账号 → 登录 → 配置 → 运行 → 日志，无桌面依赖报错 |
| P2 多账号与全模式 | 多账号并发、登录串行、DB 锁压测；按实测表补全其余 `login_mode`；`get_user_buy_info` 兜底 | 与 PC 端跑同一账号结果一致（奖励/日志/DB 状态） |
| P3 iOS 适配 | WKWebView CookieManager、只读代码目录/可写数据目录分离、签名侧载 | 同账号在 iOS 上跑通 P2 全部用例 |

## 11. 风险与待验证项

1. **10 种登录态的顶层 URL/域名/Cookie 映射需真机实测**：P0 产出实测表与降级结论；未通过的模式不得承诺全自动，P1 只验收 `normal` 闭环。
2. **dart_bridge 双向调用**：当前版本是否原生支持 Dart→Python 需 P0 核实，否则用命令队列轮询兜底。
3. **移动 UA 下登录页 DOM 与验证码**：PC 选择器不可直接沿用；滑块验证码在 PC 版也已提示人工处理，手机端仍可能需要偶发手动介入。
4. **WebView Cookie 串号与外部 App 回跳**：进程级 CookieManager 持久，登录前清理、实时读取；`mqq://` 拉起与回跳状态恢复需真机验证；v1 单账号风险低，P2 多账号需重点验证。
5. **移动端原生 wheel**：`pycryptodome`、`multiprocessing` import 需真机验证；`selenium` 已从依赖移除改为 stub；必要时用 `Crypto.Cipher` 兼容 shim。
6. **缓存/文件并发**：v1 单账号压力小，P2 多账号并发前必须完成 §6 三类写路径的锁与原子替换并压测。
7. **用户切后台导致运行中断**：v1 明确接受；后续再评估 Android 前台服务/WorkManager 与 iOS BGTaskScheduler（iOS 无法长时后台）。

## 12. P0 实现记录（落地偏差与验证结果）

- **桥接实现**：serious_python 官方 README 明确建议 Dart 与 Python 通过 REST/socket 等通信、不直接互调函数，且未公开 dart_bridge 双向 API。实际实现为**双向本地 HTTP JSON-RPC（127.0.0.1 loopback）**：Dart 启动 HostServer 并通过环境变量 `DJC_BRIDGE_DART_URL` 传入，同时每次启动随机生成令牌经 `DJC_BRIDGE_TOKEN` 传给 Python；Python 启动命令 server 后调 `runtime.ready(port)` 回报，之后 Dart→Python 用 `callPython(method, params)`、Python→Dart 用 `HostBridge.call(method, params)`。两侧服务都校验请求头 `X-DJC-Token`，缺失或不匹配返回 403，防止同设备其他 App 扫描 loopback 端口读配置/票据或触发运行。在此鉴权保护下 `debug.*` 命令在 release 也注册，`runPendingDebugTasks` 只读应用内部文档目录的 `pending_tasks.json` 并把结果写入同目录 `debug_result.json`，同时写入私有 `debug_bridge.json`（Python 端口+令牌）；`debug.webviewState` 只读回报当前 WebView 的 URL/标题/正文/iframe/Cookie 名，便于诊断白屏。
- **pycryptodome**：`3.18.0` 在移动源 `pypi.flet.dev` 无对应 wheel（可用 3.21.0/3.23.0/4.4.0），改为 `3.23.0`，AES-ECB 与 PKCS1_v1_5 接口不变。
- **Android 构建链**：Flutter 3.50.4 模板默认 AGP 9.3.1 + Gradle 9.5.0，与 `flutter_inappwebview_android 1.1.3`（仍用 `proguard-android.txt`）不兼容；已固定 **Gradle 8.14.3 + AGP 8.9.2**（`android/gradle/wrapper/gradle-wrapper.properties`、`android/settings.gradle.kts`），并使用腾讯云 Gradle 镜像与阿里云 Maven 镜像。
- **flutter_inappwebview 6.1.5 API**：URL 事件用 `onUpdateVisitedHistory`，UA 用 `setSettings(InAppWebViewSettings(userAgent: ...))`，错误用 `onReceivedError`。
- **本地 P0 冒烟**（桌面 venv 模拟）：`bootstrap()` → 38 模块闭包 → `config/djc_helper/qq_login(mobile)/main_def/activity_switches` 均 import 成功；`LoginResult()` 默认值正确；`load_config` 读到清洗模板（0 账号）；开关表 `普通skey 12 / QQ空间pskey 2`；闭包自检通过。

### 12.1 真机 P0 验证结果（Xiaomi 11 Ultra / Android 14 / arm64-v8a）

- 工具链：Flutter 3.50.4 + Dart 3.14.4 + JDK 17 + Android SDK（platforms 35/36、build-tools 35/36、CMake 3.22.1）；Flutter 3.50 强制 Gradle ≥9.3.1，故固定 **Gradle 9.5.0 + AGP 9.3.1 + flutter_inappwebview 6.2.0-beta.3**（已修 `proguard-android-optimize.txt`）；`flutter config --jdk-dir` 固定 JDK 17。
- 构建命令见 `build/build_android.sh`：`sync_core.py` → `serious_python:main package ../python -p Android --exclude ... -r -r -r ../python/requirements_mobile.txt` → `flutter build apk --debug`（`package` 与 `flutter build` 均需 `SERIOUS_PYTHON_VERSION/SITE_PACKAGES/APP` 环境变量）。
- 真机踩坑修复：① serious_python 执行 `main.py` 时无 `__file__`，改用 Dart `SeriousPython.prepareApp()` 传入 `DJC_MOBILE_APP_DIR` + cwd 兜底定位 `_core`；② Dart `HttpClientRequest` 默认 chunked 导致 Python 侧空请求体，两端改为显式 `contentLength` + chunked 兼容解析；③ bootstrap 自动把 `_core/utils/reference_data` 复制到可写数据目录；④ 打包需 `--exclude` 掉 `.venv_mobile` / `_p0_test_data` / `__pycache__`；⑤ App 数据目录实为 `app_flutter/djc_helper_data`（path_provider `getApplicationDocumentsDirectory`），模板在 `app_flutter/config.mobile.template.toml`。
- `p0_report.json` 实测（app 内自动自检，`app_flutter/p0_report.json`）：
  - `config.get`：`accounts=0`；`config.switches`：`普通skey 12 / QQ空间pskey 2`；`config.save`：`ok=true`；
  - `webview.cookies`：顶层打开 `xui.ptlogin2.qq.com/cgi-bin/xlogin?...style=39` 后 `CookieManager` 读出 `pt_login_sig`、`pt_clientip`、`pt_serverip`、`pt_local_token`、`uikey`、`__aegis_uid`（原生存储可读非 document.cookie 可见 Cookie）；
  - `runtime.start`：正确经 Dart→Python 分发并返回「没有有效账号，请先在配置界面添加账号并登录」；
  - `debug.djcProbe`：`DjcHelper` 实机构造成功，免费活动注册表返回 5 项（道聚城 / DNF地下城与勇士心悦特权专区 / 心悦app / dnf论坛签到 / 小酱油周礼包和生日礼包）。
- 限制：MIUI 无 SIM 卡无法开启「USB 调试（安全设置）」，`adb shell input tap` 被拒，因此界面点击需人工在手机上操作（或后续用 in-app 自检/集成测试替代）。

## 13. P1 真机联调记录（Xiaomi 15 Ultra / Android 17，2026-12-27）

- **手机登录（style=35）**：提交绑定 `touchstart` → 调 `window.pt.submitEvent()`；`.click()` 无效。`_page_info` 增加 `cap`（滑块/选图 iframe）与 `ver`（短信/安全验证 iframe，`/web/verify/iframe`）检测；重提交仅在 `pwd:true && cap:false && ver:false` 且无提示时触发。`ui.hint` → Flutter 中上部红色警示卡片（`Align(0,-0.62)`，不遮挡验证码题目），`_hint` 非空时自动 `browser.show`；等待超时 300s。
- **各模式**：`normal`(21000127/8, s_url dnf.qq.com)、`qzone`(15000103/5, act.qzone.qq.com) 实测可用；`djc` 需 QQ Connect OAuth：`client_id=1101958653`、`redirect_uri=https://daoju.qq.com/connect/qc_redirect.html`（daoju base.js `qcLoginAppid/qcLoginRedirectUri`），登录后页面自动跳 `qc_redirect.html?code=...`，在 WebView 内以 JSONP 调 `ams.game.qq.com/ams/userLoginSvr?a=qcCodeToOpenId&qc_code=...&appid=1101958653&redirect_uri=...` 换 `openid/access_token`。appid=101491592 的 token 会被 djcapp igw 判 -9908。
- **实测**：小号六号（467473259，测试账号）普通登录/空间 p_skey/djc OAuth 均自动成功（偶尔需短信验证，由用户按提示操作）；`道聚城` 活动完整跑通（真实余额 8275 等）。`小酱油` 仍报 lumen `err_code 11001 lumen api params is invalid`，待查。
- **一键登录（保留开关 `TRY_ONE_KEY=False`）**：参考一步助手——`wtloginmqq://...&schemacallback=<scheme>://` 可让 QQ 以自定义 scheme 回调 `ssl.ptlogin2.qq.com/jump?...`，在自家 WebView 加载完成登录；需 Manifest 注册 scheme 并实现 MainActivity.onNewIntent 转发。未带 schemacallback 的 `pt.doOneKey()` 会落到系统浏览器（无会话 Cookie 被拒）。
- **构建**：`build/serious_app` 作 Python staging（与 Gradle `build/app` 分离）；`--exclude` 相对 python 目录；`SERIOUS_PYTHON_BUILD_DIST`/`SERIOUS_PYTHON_DART_BRIDGE_DIST` 指向 `~/.flet/cache` 避免 GitHub 下载；Gradle 需 Java 25（Android Studio JBR）。

## 14. 最终落地范围、真机验证与已知限制（2026-12-27）

### 14.1 最终功能范围

- **平台与工程**：Android 先行（minSdk 23+，targetSdk 36），iOS 后续复用 WKWebView/Cookie 适配；Python 侧继续由 `sync_core.py` 同步 PC 核心源码到 gitignored 的 `mobile_app/python/_core/`，并做依赖闭包自检（当前 40 个模块）。
- **PC 侧共享/配套改动**：新增 Qt-free `activity_switches.py`、`config_defaults.py`、`config_qr.py`；`config_ui.py` 复用共享默认值填充/开关表并新增二维码导出按钮与对话框；`requirements_z_base.txt` 增加 `qrcode==7.4.2`（pip 会自动安装 `pypng` 等依赖）；按已下线确认将「小酱油周礼包和生日礼包」从 `djc_helper.py` 活跃活动与 `urls.py` 活跃列表移入过期列表。
- **主界面**：底部为「配置 / 运行与日志」两个 Tab；配置页含「账号 / 公共配置 / 付费相关 / 其他功能」四个 Tab 与底部常驻「保存配置」「保存并运行」两个按钮（前者只保存并提示；后者保存配置后自动切到运行/日志页并开始运行，省去单独去运行页点运行的操作）。运行前自动保存配置；运行中禁止保存配置与导入二维码；运行/日志页日志默认自动跟随最新日志，手动上翻查看历史时暂停跟随、重新滚动到底部后恢复，并提供跳到最上/最下的悬浮按钮。Python `ui.alert` 通过 Flutter 弹窗队列展示（`HostServer` 入队即返回，不等待用户关闭弹窗，避免后台/定时运行时卡住活动线程；`ui.alert` 支持可选 `image` asset 字段，用于支付宝红包等带图提示）；移动端 `util.message_box` / `async_message_box` 已对齐 PC 弹窗规则：`show_once` / `show_once_daily` / `show_once_weekly` / `show_once_monthly`（同一 `message_box_{title}` / `daily_message_box_{title}` 等键走 FirstRunDB，按设备记录）、`follow_flag_file`（`.no_message_box` 标记文件）、`do_not_show_message_box`、`print_log` 与 `open_url` 文案均与 PC 一致，`async_message_box` 参数透传。`MainActivity` 使用 `singleTask` 单实例（桌面图标、定时闹钟、QQ 回调等入口复用同一任务与 FlutterEngine/Python 运行时，避免重复创建运行时互相干扰）。
- **账号与详情页**：账号 Tab 顶部提供「清除登录状态」「扫码导入配置」，支持添加/删除账号并显示启用状态与登录模式；点击账号进入完整详情表单（基本信息、角色绑定、道聚城、兑换道具、心悦组队、心悦特权专区兑换、dnf助手、漫画、集卡、dnf论坛、心悦app、会员关怀、各类子编辑器与活动开关）。不暴露 uin/skey 手填字段；登录态在运行前自动触发并缓存到本机。
- **登录模式**：支持 `normal` / `xinyue` / `qzone` / `club_vip` / `iwan` / `supercore` / `djc` / `jinggai` 8 种；`wegame` / `guanjia` 标记为不支持并跳过。`by_hand` 自动迁移为 `qr_login`。
  - 心悦/道聚城/井盖/爱玩/超享玩采用真实页面 OAuth 链路或页面回调：`iwan` 使用 `client_id=101489622` + `redirect_uri=https://iwan.qq.com/login/qqcallback?ru=...`，等待 qqcallback 写入 `vqq_openid`/`vqq_access_token`；`supercore`/`jinggai` 使用嵌套 redirect_uri，先打开活动页预置 `qclogin_state=STATE` Cookie，再让 `qc_redirect`/`qccallback` 页面自行完成 `codeToSession` 并读取 `openid`/`access_token`。
  - 一键登录（`wtloginmqq://` + `schemacallback=djcmobile://`）当前 **默认启用**（`TRY_ONE_KEY=True`）：`auto_login` 先尝试拉起手机 QQ 授权，30 秒内未完成或账号不匹配回退账密；`qr_login` 仍由用户扫码/授权。可在移动端公共配置「登录 → 自动登录时尝试手机 QQ 一键登录」关闭（复用 PC 字段 `common.login.enable_auto_click_avatar_in_auto_login`，默认 True）。此前实测部分手机 QQ 版本会忽略 `schemacallback`，改用系统默认浏览器打开 `https://ssl.ptlogin2.qq.com/jump` 导致无法自动回传登录态，默认开启后需关注此风险并保留账密回退。
  - 停止操作可中断等待中的登录循环（停止事件注入 `qq_login`），运行中停止会在当前活动结束后停止。
- **付费与其他功能**：付费相关全量复刻（卡密/直购/支付宝红包/月卡/DLC 提示/查询购买信息/购买链接）；其他功能含公告查看、加群/Telegram 链接、付费指引、使用教程文字/视频、配置备份管理（查看/立即备份/恢复任意备份，保存配置前也会自动备份最近 10 份）、定时运行与权限引导、检查更新与 App 内下载安装。
- **自动更新**：`update.autoCheck` 由 Flutter 传入 `trigger`（start/end）与 `platform`（android/ios），触发规则对齐 PC：启动时 DLC 用户只看 `auto_update_on_start` 并自动下载 APK 安装（Android，不受 `check_update_on_start` 限制），非 DLC 用户按 `check_update_on_start` 提示手动更新；结束时 Android 的 DLC 用户跳过（`dlc_no_end_update`），非 DLC 用户与 iOS 的 DLC 用户按 `check_update_on_end` 提示「发现新版本」；iOS 不自动安装，返回 `should_notify` 不返回 `should_download`。云配置 `try_auto_update_ignore_permission` 命中时优先于上述开关与 DLC 权限强制触发检查更新。Android 的 DLC 用户有新版本时自动下载 APK 并通过 FileProvider 拉起系统安装器；提示类结果弹窗引导前往与 PC 相同的下载链接并展示提取码。Android 包命名约定：alist `/{remote}/DNF蚊子腿小助手_Android_v{version}_by风之凌殇.apk`，GitHub Release asset `djc_helper_mobile.apk`。
- **二维码导入配置**：
  - PC 端 `ConfigQrDialog`：将完整配置与默认配置差异裁剪为 JSON → zlib → base64url，前缀 `DJCCFG1:`；payload ≤1600 字符时直接把内容放入单个二维码（无需同一局域网），否则启动临时 `ThreadingHTTPServer`（随机 token，关闭窗口即停止），二维码为 `djcconfig://<lan_ip>:<port>/<token>`，手机扫码后通过局域网 GET 拉取配置。
  - 手机端 `QrImportPage`（`mobile_scanner` 相机扫描）→ 确认 → `config.importFromQr` 支持 `DJCCFG1:` 直接 payload、`djcconfig://` 局域网地址及 http(s) 地址；合并回默认完整配置后校验、原子保存并重载，返回账号数量与名称。
  - 安全提示：二维码内容可能包含账号密码/登录票据/临时访问令牌，禁止截图外传。PC 端依赖 `qrcode==7.4.2` 并自动安装 `pypng`/`typing-extensions` 等依赖。
- **后台运行与定时**：
  - `DjcRunService` 前台服务：运行时显示常驻通知（含「停止」动作，经 `MainActivity.dispatchStopRun` → Flutter `runtime.stop`）、持有 `PARTIAL_WAKE_LOCK`（10h 上限），运行结束/停止后移除通知。
  - 定时任务：支持多条「时间 + 星期」；`AlarmManager.setExactAndAllowWhileIdle`，无精确闹钟权限时降级为 `setAndAllowWhileIdle` 并引导开启系统精确闹钟设置；使用 `PendingIntent.getActivity` 拉起 `MainActivity` 并传入 `djc_scheduled_run` 标记，Flutter 就绪后自动切到运行页并调用 `runtime.start`。`PendingIntent.getActivity` 在 Android 14+ 通过 `ActivityOptions.setPendingIntentCreatorBackgroundActivityStartMode` 显式选择启用（API 34+ `ALLOWED`，API 36+ `ALLOW_ALWAYS`）。
  - 后台拉起界面的系统限制：Android 14+ 默认拦截后台通过 PendingIntent 启动 Activity（logcat：`Background activity launch blocked`），需同时满足系统豁免条件；清单已声明 `SYSTEM_ALERT_WINDOW`，用户授予「显示在其他应用上层」后由系统以 `BAL_ALLOW_SAW_PERMISSION` 允许定时闹钟从后台/息屏拉起 `MainActivity`。
  - 每次启动 App 以及定时触发后都会重新计算并注册下一次闹钟（一次性闹钟重排）；`BootReceiver` 监听 `BOOT_COMPLETED` / `MY_PACKAGE_REPLACED` / `TIME_SET` / `TIMEZONE_CHANGED` 仅重新注册定时，不做开机自启运行。
  - 权限引导：通知权限、精确闹钟权限、忽略电池优化（`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`）、显示在其他应用上层（`Settings.canDrawOverlays` / `ACTION_MANAGE_OVERLAY_PERMISSION`）及「后台运行权限设置」入口（打开系统应用详情页，失败回退 MIUI 权限编辑页）。
- **隐私与配置读写**：`allowBackup=false` + `dataExtractionRules` / `fullBackupContent` 排除敏感数据；日志转发去除 ANSI 转义并脱敏敏感字段；三类写路径由 `bootstrap` 安装 `db_lock.install_db_locks`（DBInterface 原子写+锁、`util.with_cache` 锁外网络/锁内合并、`urls.py` 直接写替换为原子临时文件+`os.replace`）。使用/付费统计按 PC 口径上报：`patch_usage_count` 保留 PC `increase_counter`（GA4/GA4 v4）并用 REST API 实现 LeanCloud CounterClass 读写（避免引入 leancloud SDK 的 gevent 等移动端不可用依赖）；`_run_accounts` 上报 `_report_usage_info_mobile`（通过 Flutter 传入的 `DJC_MOBILE_PLATFORM` 把 `run_system` 上报为 Android/iOS 而非 Linux）/`try_report_pay_info`/`run/begin`/`run/end`/耗时/并发配置，`run_forever` 上报 `open_by=mobile`。

### 14.2 真机与离线验证记录（Xiaomi 15 Ultra / Android 17 / arm64-v8a）

- **构建与运行**：`bash mobile_app/build/build_android.sh` 可生成 debug APK 并覆盖安装；App 启动后 Python 运行时正常就绪，配置/日志页可正常渲染。
- **配置与二维码**：`config.save` 落盘正常（含补全/动态字段剥离/原子写）；`config.importFromQr` 实测从 PC 临时局域网服务导入完整 11 账号配置成功（约 0.4s，返回 11 个账号名），直连 `DJCCFG1:` payload 导入 1 个测试账号成功。离线验证 `config_qr`：真实 11 账号配置 payload 长度 9350 字符、roundtrip 账号名一致、无动态字段、LAN 服务 200/错误 token 404；`qrcode` 矩阵生成：直连 88 字符 45 模块、LAN URL 37 模块、1600 字符 129 模块（未在真实 PyQt 窗口运行配置工具，因本机缺少 PyQt 运行环境，但编码/服务/矩阵逻辑均已验证）。
- **登录 8 模式（小号六号，账密模式）**：
  - `normal`：`apps_p_skey` 长度 44（`p_skey` 走显式目标域名补齐）；`qzone`：`p_skey` 44；`club_vip`：`p_skey` 44（通过显式 CookieManager URL 读取修复中间页跳转问题）。
  - `xinyue`：`xinyue_openid/xinyue_access_token` 32/32；`djc`：`common_openid/common_access_token` 32/32；`jinggai`：`common_openid/common_access_token` 32/32；`iwan`：`iwan_openid/iwan_access_token` 32/32；`supercore`：`common_openid/common_access_token` 32/32。
  - 验证码/短信安全验证提示卡片可在 WebView 上方正确显示；`微信/手Q` 等不支持模式跳过逻辑已覆盖。
  - 一键登录：真机验证可拉起手机 QQ 授权页、应用内回调链路可通过 `djcmobile://` 回到 WebView；但本机 QQ 实际授权后以默认浏览器打开 `https://ssl.ptlogin2.qq.com/jump` 导致无法自动完成，故默认关闭。
- **后台服务与定时（真机）**：
  - 前台服务：运行测试账号时 `DjcRunService` 为 `isForeground=true`，通知栏显示常驻通知；App 内「停止」可在约 1s 内中断等待中的登录（日志出现 `已停止登录`），服务与通知随即清除。
  - 精确闹钟：`setExactAndAllowWhileIdle` 注册成功（`exactAllowReason=permission`）；App 处于前台时到点自动拉起运行页、启动前台服务并写入运行日志；触发后自动重排下一次闹钟（验证从当日 18:48 重排到次日 18:48）。
  - 通知栏「停止」动作使用 `PendingIntent.getService(ACTION_STOP)`，与 App 内停止共用 `runtime.stop` 链路；MIUI 通知卡片默认折叠操作按钮，本次真机通过 App 内「停止」完成停止链路验证（通知动作本身待 MIUI 手动展开/后续复测）。
  - **后台/息屏定时（已复测通过）**：授予「显示在其他应用上层」并在 MIUI 开启自启动、省电策略「无限制」后，App 退回后台且息屏时，精确闹钟到点触发——logcat 出现 `START u0 {act=com.djchelper.action.SCHEDULED_RUN ...} (realCallingUid=1000) (BAL_ALLOW_SAW_PERMISSION)`，未再出现 `Background activity launch blocked`；App 自动切到运行页、启动 `DjcRunService` 前台服务（`isForeground=true`、通知栏常驻通知）并执行 `runtime.start`（运行日志出现「开始运行小助手...」与登录流程），随后通过 App 内「停止」中断等待中的登录且服务/通知清除正常。
  - **MIUI 调度现象**：未做 MIUI 权限配置时，GreezeManager 会冻结后台应用并把精确闹钟推迟（logcat：`triggerQuickFreezeMode ... reason=quit`、`FZ uid ... reason=tobg success`、`cached alarm!`，`dumpsys alarm` 曾出现 `whenElapsed +364天`）；完成上述权限配置后仍观察到 MIUI 对一次性精确闹钟存在提前约 1 分钟或延后约 3 分钟的调度行为（`origWhen` 与 `whenElapsed` 存在偏差），但均能自动拉起运行。其他国产 ROM 也可能有类似后台限制，App 内已提供对应权限引导与说明。
- **最终回归（最新 `config.toml.local`：仅启用大号「风之凌殇」与小号七号，其余 9 个禁用）**：
  - 用最新 `config.toml.local` 与默认 `config.toml` 合并生成手机配置并推送到设备；账号页显示 11 个账号，仅大号与小号七号为「已启用」。
  - 修复两处实测暴露的问题后完成两轮完整运行，结果均为 `ok=true, account_count=2, ok_accounts=2, stopped=false`，两个账号各 10 个活动全部 `ok=true`：① 去掉 `taskAffinity=""` 并把 `MainActivity` 改为 `singleTask`——此前从桌面图标或 `am start` 等入口会新建任务/Activity 实例，在同一进程内再次初始化 FlutterEngine/Python 运行时，导致正在运行的任务因 `utils/reference_data` 相对路径失效而失败；改后桌面/`am start` 均复用同一任务与实例（验证 taskId、pid、Python 日志文件均不变）。② `HostServer` 的 `ui.alert` 改为入队即返回——此前 Python 等待弹窗关闭（最长 600s），后台/定时运行无人点「知道了」会卡住活动线程；改后弹窗停留期间运行日志仍持续推进。第二轮完整运行耗时约 4 分钟（首轮约 9 分钟，含弹窗阻塞等待）。
- **自动更新链路（真机验证，真实下载待发布 Android 安装包资源）**：
  - `update.autoCheck`（trigger=start）：当前配置 `check_update_on_start/end=false` 时返回 `skipped: true, reason: check_disabled`，不会触发下载。
  - `update.downloadApk`（latestVersion=22.17.3）：真机依次尝试 GitHub 16 个镜像（`releases/download/v22.17.3/djc_helper_mobile.apk` 404）→ alist（`object not found`），返回明确错误「下载新版本 APK 失败：github: 所有镜像都下载失败；alist: alist download failed, code=500, message=object not found」。原因：当前 GitHub release v22.17.3 仅含 `djc_helper.7z`，alist 根目录暂无 Android 安装包（约定名 `/DNF蚊子腿小助手_Android_v{version}_by风之凌殇.apk` 与 `djc_helper_mobile.apk`）。
  - FileProvider + 系统安装器链路：新增调试命令 `debug.installApk`（经宿主 `native.installApk` 分发到 `NativeBridge.installApk`）。未授予「安装未知应用」时返回 `ok=false` 并跳转系统 `ManageExternalSourcesActivity` 授权页；通过 `appops set ... REQUEST_INSTALL_PACKAGES allow` 授权后，对推送至 `cache/apk_update/test.apk` 的测试 APK 调用返回 `ok=true`，顶部 Activity 为 `com.miui.packageinstaller/com.miui.packageInstaller.ui.InstallPrepareAlertActivity`，界面显示「DNF蚊子腿小助手 正尝试安装应用 … 取消/继续」（随后点取消，未实际安装）。
  - 待正式发布 Android 安装包资源后，补做真实下载 + 安装完成端到端回归。
- **离线/桌面验证**：
  - 三类写路径在桌面隔离 `bootstrap()` 环境并发验证：`with_cache` 20 个并发 key 无丢失且 DB JSON 合法；`DBInterface.update` 40 次并发递增总计 40；`urls.open` 并发原子写最终内容完整、无 `.tmp` 残留。
  - `update.check` 桌面联调成功返回当前/最新版本与网盘链接，真机手动检查更新可用（GitHub 解析失败时回退 Gitee 版本号）；`update.autoCheck` 无账号时跳过（`no_accounts`）。真机自动更新验证见上方「自动更新链路」小节。
  - `sync_core.py` 闭包自检通过（40 个模块）。

### 14.3 遗留与后续

1. 后台/息屏定时已按上述权限配置复测通过；其他国产 ROM 的后台权限引导后续按需补充。
2. 设备当前使用最新 `config.toml.local`（仅启用大号与小号七号）并已完成 2/2 账号 10 活动全通过回归；后续如需回归全部账号，可在 `config.toml.local` 中重新启用后复测。
3. 自动更新：已在真机验证 `update.autoCheck` 跳过逻辑、`update.downloadApk` 双源失败兜底文案、FileProvider 拉起系统安装器（`InstallPrepareAlertActivity`）；真实下载安装需在 alist/GitHub 发布 Android 安装包资源后复测。
4. iOS 适配：已完成工程脚手架、平台隔离与 iPad 真机侧载验证（见 §15）；免费 Apple ID 7 天需重签。
5. 一键登录后续探索（若要让用户默认用于自动登录，需要处理 QQ 回调落到浏览器的问题或引导将本应用设为默认浏览器）。

## 15. iOS（P3）适配与真机验证（2026-12-27 ~ 12-28）

> 开发机为 Windows：iOS 构建由 GitHub Actions macOS runner 产出未签名 IPA，Windows 上用 Sideloadly + 免费 Apple ID 重签名并通过 USB 侧载到 iPad 真机；本节记录代码准备、侧载步骤与真机回归结果。

### 15.1 已完成（工程、平台隔离与构建）

- **工程脚手架**：通过 `flutter create --platforms=ios --org com.djchelper .` 在 `mobile_app/flutter/ios/` 生成 Runner 工程（Bundle ID `com.djchelper.djcHelperMobile`，`IPHONEOS_DEPLOYMENT_TARGET = 15.0`，满足 `serious_python` iOS 15.0 要求）；`.metadata` 增加 ios 平台记录，`analysis_options.yaml` 排除 `ios/**`。
- **平台隔离（Dart）**：
  - `python_runtime.dart`：iOS 使用 `getApplicationSupportDirectory()` 作为可写数据目录（不放 Documents，避免暴露在「文件」App）；Android 保持 `getApplicationDocumentsDirectory()`。
  - `other_tab.dart`：iOS 隐藏「后台运行与定时」卡片，改为提示「iOS 受系统后台限制，暂不支持后台常驻与定时自动运行」；手动检查更新在 iOS 隐藏「下载并安装新版本」按钮（仅保留前往下载页面）。
  - `auto_update.dart`：Android 的 DLC 用户自动下载并拉起 APK 安装；iOS 的 DLC 用户与所有非 DLC 用户都会在启动/结束按 `update.autoCheck` 结果弹出「发现新版本」对话框并可前往下载页（iOS 不自动安装）。
  - 其余登录 WebView、CookieManager（`flutter_inappwebview`）、二维码扫描（`mobile_scanner`）、配置/付费/公告等页面代码跨平台复用；无原生处理器的方法通道在 iOS 会走 Dart 侧兜底默认值。
- **原生通道对齐（`ios/Runner/AppDelegate.swift`）**：按 Flutter 3.50 `FlutterImplicitEngineDelegate` + `applicationRegistrar.messenger()` 注册与 Android 一致的 `com.djchelper/native` / `com.djchelper/onekey` 通道：
  - `startForegroundService`/`stopForegroundService` → 申请 `UIApplication.beginBackgroundTask` 后台执行时间并在运行期间 `isIdleTimerDisabled = true` 保持亮屏（对齐 Android 前台服务/常亮思路）；
  - 通知权限 → `UNUserNotificationCenter` 查询/申请；
  - 定时相关（`getSchedules`/`saveSchedules`/`canScheduleExactAlarms`）→ 返回空/不支持（iOS 侧 UI 已隐藏定时卡片）；
  - `canInstallPackages`/`installApk`/`openBackgroundSettings` → `false`，`isIgnoringBatteryOptimizations`/`canDrawOverlays` → `true`（安全默认值，不误导界面）；
  - `com.djchelper/onekey` 已接入 QQ 一键登录回跳：`AppDelegate.handleOneKeyCallback` 识别 `djcmobile://` 与 `https://ssl.ptlogin2.qq.com/jump`，冷启动先缓存供 `getInitialCallbackUrl` 取走，运行中由 `SceneDelegate`（`willConnectTo` / `openURLContexts`）转发给 Flutter；iOS 还需真机验证 iOS 版 QQ 是否遵守 `schemacallback`，不支持时 30 秒后自动回退账密。
- **Info.plist**：`CFBundleDisplayName=DNF蚊子腿小助手`、`NSCameraUsageDescription`（二维码扫描）、`NSAppTransportSecurity.NSAllowsArbitraryLoads=true`、`CFBundleURLTypes` 注册 `djcmobile` 回调 scheme、`LSApplicationQueriesSchemes`（mqq/mqqapi/mqqopensdkapi/mqqwpa/wtloginmqq/qq，供外部拉起 QQ）。
- **构建脚本与 CI**：`mobile_app/build/build_ios.sh`（macOS 用）：`sync_core.py` → `serious_python:main package ../python -p iOS`（`SERIOUS_PYTHON_VERSION=3.12`、`SERIOUS_PYTHON_BUNDLE_ID=com.djchelper.djcHelperMobile`、独立 `build/site-packages-ios` 与 `build/serious_app_ios` 目录）→ `flutter build ios --debug --no-codesign` / `--unsigned-ipa`（release 未签名，按 `version.py` 的 `now_version` 写入 `--build-name` 与递增 `--build-number`，打包 `build/ios/ipa_unsigned/djc_helper_mobile_unsigned.ipa`）/ `--ipa`（需签名）。原 `.github/workflows/ios_unsigned_build.yml` 已并入 `.github/workflows/mobile_app_ci.yml` 的 `ios-unsigned-ipa` job（见 §16.2），产物名保持 `djc_helper_mobile_ios_unsigned`，供 Windows 上 AltStore/Sideloadly 重签名后侧载到 iPad。

### 15.2 真机侧载与回归记录（iPad / iPadOS 27.2.1，2026-12-28）

- **构建产物**：推送 `workbuddy/mobile-feasibility` 触发 iOS 构建（当时为 `Build iOS Unsigned IPA`，现已并入 `Mobile App CI` 的 `ios-unsigned-ipa` job；`macos-latest` + Python 3.12 + Flutter 3.50.4），成功产出 artifact `djc_helper_mobile_ios_unsigned`（约 25.6MB zip，解压得 `djc_helper_mobile_unsigned.ipa` 约 26.6MB，bundle id `com.djchelper.djcHelperMobile`，当时版本 0.1.0 build 1，含 `serious_python_darwin` Python 3.12 bundle；后续构建脚本已把版本对齐 `version.py`）。
- **Windows 侧载环境（踩坑记录）**：
  - iTunes 12.13.12.3 静默安装（`iTunes64Setup.exe /quiet /norestart`）只装了 iTunes 本体，`Apple Mobile Device Service` 与设备驱动缺失；需从 `iTunes64Setup.exe` 内嵌 CAB（`expand -F:*`）解出 `AppleMobileDeviceSupport64.msi` 并以 `msiexec /i ... /qn` 补装后，服务与 `Apple Mobile Device USB Device` 才正常出现。
  - iCloudSetup（7.21.0.23）静默安装因自定义动作 `RuniCloudUpgrade`（`iCloud.exe /upgrade`）返回 1722 失败；从 `iCloudSetup.exe` 内嵌 CAB 解出 MSI 后依次安装 `AppleApplicationSupport64.msi`、`AppleApplicationSupport.msi`（32 位，关键）、`Bonjour64.msi`、`iCloud64.msi` 成功（返回 3010，需重启生效）。
  - Sideloadly v0.80（`SideloadlySetup64.exe /S`，安装到 `%LOCALAPPDATA%\Sideloadly`）以管理员 UAC 启动在本机会秒退，普通权限启动正常；随后选择 `djc_helper_mobile_unsigned.ipa`、设备识别为 `风之凌殇的iPad (27.2.1) 00008110-00064CA60103801E @USB`，填写 Apple ID、输入密码与双重认证验证码后上传安装成功（Sideloadly `installations.db`：`DNF蚊子腿小助手` 0.1.0，签名后 bundle id `com.djchelper.djcHelperMobile.LBZ977R3PX`，Team ID `LBZ977R3PX`，`last_error` 为空）。
  - iPad 端需「设置 → 通用 → VPN与设备管理 → 开发者 App」信任证书，并在「设置 → 隐私与安全性 → 开发者模式」开启后重启（iPadOS 16+ 必需）。
- **真机回归**：
  - 首次启动：弹出本地网络与通知权限（允许），界面正常显示、标签切换正常，状态栏显示「Python 就绪」。
  - 扫码导入配置：PC 配置工具（隔离目录，最新 `config.toml.local`，仅启用 `风之凌殇` 与 `小号七号`）点击「手机扫码导入配置」，因配置较大走临时局域网服务（`192.168.3.65:7009`，页面显示「手机已拉取配置」）；iPad「配置 → 账号 → 扫码导入配置」相机扫码成功，11 个账号与启用状态正确显示，公共配置/付费相关/其他功能标签页渲染正常。
  - 完整运行：点击「运行小助手」，期间正常弹出 QQ 登录页并完成人机验证（与 Android 一致）；运行结果 `ok=True, account_count=2, ok_accounts=['小号七号', '风之凌殇'], failed_accounts=[]`，两个账号全部活动成功；`修行奖励领取-*` 返回 1003「抱歉，奖励已领取」为重复领取的正常提示。
  - 日志页：默认自动跟随最新日志，上翻暂停、滑回底部恢复；右下角跳到最上/最下按钮正常。
  - 其他功能页：显示版本 v22.17.3 2026.12.26；后台运行与定时正确显示 iOS 系统限制提示；「检查更新」仅提示前往下载页面手动更新，不提供 App 内安装。

### 15.3 已知限制与后续

1. 免费 Apple ID 签名 7 天有效，到期需重新用 Sideloadly 签名安装（目前未配置 AltStore 自动续签）；长期免重签需付费开发者账号（TestFlight / Ad Hoc）。
2. iOS 无后台常驻/定时运行；运行期间仅通过 `beginBackgroundTask` 申请有限后台时间，息屏或切后台任务可能被系统挂起，需保持 App 在前台（界面已有提示）；后续如需后台可评估 BGTaskScheduler，但无法长时间运行。
3. 自动更新在 iOS 不支持应用内下载安装：DLC 与非 DLC 用户启动/结束都会弹「发现新版本」并引导前往下载页，由用户自行重签侧载。
4. iOS 一键登录已注册 `djcmobile` 回调 scheme 并在 `SceneDelegate`/`AppDelegate` 实现回跳转发（冷启动经 `pendingCallbackUrl` + `getInitialCallbackUrl`，运行中经 `onOneKeyCallback`，Flutter 侧对冷启动回调做了待 WebView 就绪后补发）；仍需在 iPhone 真机验证 iOS 版 QQ 是否遵守 `schemacallback`，不支持时按设计回退账密/扫码。WebView 登录/扫码已真机可用。

## 16. 分发策略与 CI 自动化（2026-12-28）

### 16.1 分发策略（最终结论）

- **Android**：`package.yml` 在 GitHub Release 发布已用 release keystore 签名的 `djc_helper_mobile.apk`（下载即可安装、可覆盖升级）；同时保留自架网盘 / QQ 群文件分发，alist 文件名保持 `DNF蚊子腿小助手_Android_v{version}_by风之凌殇.apk`（与 App 内自动更新约定一致）。APK 版本号取自 `version.py` 的 `now_version`（与 App 内更新比较一致）：`versionName=22.17.3`，`versionCode=major*1000000+minor*1000+patch`（如 `22017003`，单调递增）。
- **Android 正式打包**：
  - `build_android.sh --release` / `build_android.bat --release`：只打 `arm64-v8a`（`--target-platform android-arm64`），输出 `djc_helper_mobile.apk` + alist 约定命名副本；默认（`--debug`）行为保持不变。
  - release 签名由 `mobile_app/build/resolve_android_signing.py` 统一解析，优先级：① 环境变量 `ANDROID_KEYSTORE_PATH` / `ANDROID_KEYSTORE_PASSWORD` / `ANDROID_KEY_ALIAS` / `ANDROID_KEY_PASSWORD`（CI 使用 GitHub secrets）→ ② `mobile_app/flutter/android/key.properties`（本地可选，gitignored）→ ③ **后台私有仓库 `djc_helper_backend` 的 `android_signing/`**（`djc_helper_release.jks` + `key.properties`，唯一保存地）。后台仓库通过 `DJC_HELPER_BACKEND_DIR` 或自动查找（主仓库/worktree 主仓库同级 `../djc_helper_backend`）定位；`build_android.sh --release` / `build_android.bat --release` 导出对应环境变量传给 Gradle；未找到时 `--release` 直接报错。CI 的 4 个同名 secrets 是后台仓库签名数据的副本，更换密钥时需同步更新。
  - 本地 `_release.py`：在 PC 打包后调用 `build_android.sh --release` 构建 Android release APK，把 `DNF蚊子腿小助手_Android_v{version}_by风之凌殇.apk` 上传 alist（按前缀清理旧版本）并备份到 `_upload_files`；**不接入 iOS 构建**（本机无 macOS/Xcode 环境）。
- **iOS**：不做正式分发、不购买苹果开发者账号。GitHub Release 提供未签名 `djc_helper_mobile_unsigned.ipa` 与自签名安装说明 `djc_helper_mobile_ios_INSTALL.md`（仓库内为 `mobile_app/IOS_INSTALL.md`）：用户自行在 Windows/macOS 用 Sideloadly/AltStore + 自己的 Apple ID 重签名并 USB 侧载（免费 Apple ID 7 天有效，需信任开发者证书 + 开启开发者模式）。`_release.py` 不构建 iOS。

### 16.2 GitHub Actions 自动化

- **`package.yml`**（tag `v*` 推送 / 手动触发）：
  - 原有 `build`（Windows，PC 版）逻辑不变；
  - 新增 `build-android`（ubuntu-latest，Java 17 + Android SDK + Flutter 3.50.4）：读取 secrets 还原 keystore → `build_android.sh --release` → 上传 artifact 与 GitHub Release asset `djc_helper_mobile.apk`；
  - 新增 `build-ios`（macos-latest，Python 3.12 + Flutter 3.50.4）：`build_ios.sh --unsigned-ipa` → 上传 artifact 与 GitHub Release assets `djc_helper_mobile_unsigned.ipa`、`djc_helper_mobile_ios_INSTALL.md`；
  - 两个新 job 均 `needs: build`（等 PC job 建好 Release 后再追加资产，避免并发创建 Release）；Release 上传步骤仅在 tag 触发时执行，手动触发只产出 artifact。
- **`mobile_app_ci.yml`**（替换原 `ios_unsigned_build.yml`；push `workbuddy/mobile-feasibility` 且 `mobile_app/**` 或 workflow 变更、pull_request、手动触发）：
  - `flutter-test`（ubuntu-latest）：`flutter pub get` + `flutter analyze` + `flutter test`（纯 Dart/Widget 测试；修复失效模板 `test/widget_test.dart`，新增 ConfigPage 加载/标签/「保存并运行」回调等用例）；
  - `android-build-smoke`（ubuntu-24.04 + Enable KVM）：`build_android.sh --debug` → 校验 APK 含 arm64-v8a/x86_64 `libpython3.12.so` → 上传 `djc_helper_mobile_android_debug` artifact → `reactivecircus/android-emulator-runner@v2`（x86_64 API 34，KVM）执行 `android_smoke_test.sh` 运行 `integration_test/app_smoke_test.dart`：启动 App → 等待「Python 就绪」→ 等待配置页加载（`共 0 个账号`）→ 校验标签与运行日志页 → 点击「保存并运行」校验无账号预期提示；
  - `ios-unsigned-ipa`（macos-latest，单个 macOS job 顺序执行）：`build_ios.sh --unsigned-ipa` 并上传 `djc_helper_mobile_ios_unsigned` artifact → 再运行 `ios_smoke_test.sh` 在 iOS Simulator 跑同一 `app_smoke_test.dart`（原 `ios-simulator-smoke` job 已合并，降低 macOS runner 并发排队导致取消的概率）。
- **不放进 CI 的验证**：真实账号登录（QQ 扫码/账密、人机验证、短信验证）、活动完整运行与领奖依赖腾讯接口与人工操作，不适合自动化；真机回归仍按 §15.2 方式在本地 Sideloadly 安装后人工验证。CI 冒烟只验证安装/启动/Python 运行时/配置页/「保存并运行」本地闭环（无账号预期提示），不访问业务接口、不携带真实配置。

### 16.3 本地验证与 CI 实跑记录（2026-12-28）

- **本地验证（Windows）**：`flutter analyze` 无问题、`flutter test` 2 个 Widget 用例通过；`build_android.sh --debug` 与 `--release` 均构建成功。release APK 为 60.4MB，`versionName=22.17.3`、`versionCode=22017003`，`apksigner verify` 通过；产物 `djc_helper_mobile.apk` 与 `DNF蚊子腿小助手_Android_v22.17.3_by风之凌殇.apk` 已生成（当前仍含 3 个 ABI，serious_python 插件自带多 ABI 预编译库）。
- **release 签名**：签名数据统一保存在后台私有仓库 `djc_helper_backend/android_signing/`（`djc_helper_release.jks`、`key.properties`、`README.md`，commit `26f9b7a6`）；本地重复副本已清除，`build_android.sh --release` 自动解析后台仓库路径构建（签名校验通过，证书 SHA-256 `7a32d812…`）。CI 继续使用 4 个 GitHub Actions secrets 副本（`ANDROID_KEYSTORE_BASE64` / `ANDROID_KEYSTORE_PASSWORD` / `ANDROID_KEY_ALIAS` / `ANDROID_KEY_PASSWORD`）。真机验证：卸载调试版后在小米 15 Ultra 安装 release APK（`versionName=22.17.3`、`versionCode=22017003`），首次启动到「Python 就绪」、配置页正常显示 0 账号。
- **CI 实跑**（commit `b0623016`，run `52156285773`）：`flutter-test`、`android-build-smoke`（ubuntu-24.04 + KVM 模拟器跑通集成冒烟）、`ios-unsigned-ipa`（未签名 IPA 构建 + iOS 模拟器冒烟，经重跑后）均通过；`Lint And Test` 通过。
- **CI 踩坑与修正**：
  - `android-actions/setup-android@v3` 会尝试安装已下线的 `tools` 包导致失败 → 改用 runner 预装 `sdkmanager` 显式安装 platforms/build-tools/ndk/cmake；
  - ubuntu-latest（26.04）无硬件加速导致模拟器拒绝 `-accel off` 启动 → `android-build-smoke` 固定 `ubuntu-24.04` 并加 Enable KVM 步骤；
  - `macos-latest` 偶发排队 15 分钟被自动取消 → iOS 两个 job 合并为一个；仍被取消时对单个 job 重新运行即可；
  - iOS `UNUserNotificationCenter.requestAuthorization` 弹窗会阻塞 `await` → 运行开始时的通知权限请求改为非阻塞；
  - 集成测试修正：等待配置页加载完成（`共 0 个账号`）、日志页不再断言被懒加载滚出屏幕的首条日志；
  - `analysis_options.yaml` 修正为合法 YAML；`ConfigPage` 的 `IndexedStack` 隐藏标签页加 `TickerMode(enabled:)`，避免隐藏页动画导致 `pumpAndSettle` 超时。

## 17. PC 对齐收尾与已知差异（2026-12-28）

- **提示文案适配移动端**：运行开始时后台线程展示移动端版首次使用须知（使用须知/skey 隐私说明、教程引导、自动登录须知，各一次）；`_show_extra_infos_mobile` 替换 PC `show_extra_infos`（保留活动信息与未来常规活动预估，`show_tips` 改为移动端文案，不再出现下载 chrome/autojs、PC 配置工具按钮位置等 PC 专属内容）；补并发提示（并发配置一次性提示、活动级并行每月副作用提醒、运行超过 10 分钟且未同时开启两项并发时每周「用时过久」提示）与 `show_buy_info` 每周「新增付费方案」提示；公共配置「其他」暴露 `enable_alipay_redpacket_v3`，本地与云端开关均开启时每周首次运行弹带图红包提示。
- **自动更新口径**：见 §14.1 自动更新（启动 DLC 只看 `auto_update_on_start`；结束 Android DLC 跳过、非 DLC 与 iOS DLC 看 `check_update_on_end`；iOS 只 `should_notify`）。
- **配置页**：底部保存条改为「保存配置」+「保存并运行」；`config.importFromQr` 覆盖配置前也会自动备份到 `config_backups/`。
- **桥接安全**：Dart `HostServer` 每次启动生成随机令牌并经 `DJC_BRIDGE_TOKEN` 传给 Python，两侧 loopback 请求都校验 `X-DJC-Token`（缺失/不匹配 403）；`debug.*` 命令在 release 也保留注册并通过同一令牌保护，`runPendingDebugTasks` 只读内部文档目录 `pending_tasks.json`（结果 `debug_result.json`）并写私有 `debug_bridge.json`；排查仅 release 出现的问题用 `bash mobile_app/build/build_android.sh --debuggable-release`（纯 AOT release + release 签名 + 仅清单写 `android:debuggable=true`，不碰 `buildType.isDebuggable` 以免 Flutter `buildModeFor` 切 JIT debug），产物 `djc_helper_mobile_debuggable.apk` 可同签名覆盖安装保留数据，配合 `run-as` 与 `debug_bridge.json` 直连桥接诊断。
- **统计与异常**：`DJC_MOBILE_PLATFORM`（android/ios）传给 Python，`_report_usage_info_mobile` 让 `run_system` 上报 Android/iOS；`runtime.start` 顶层未捕获异常额外弹「运行出错」提示框（脱敏后的 traceback 摘要）。
- **保持不移植/固定项**：公共配置「登录」区仍只暴露一键登录开关（`common.login.enable_auto_click_avatar_in_auto_login`），PC 其余 login 超时/重试/iframe/滑块自动处理字段不映射（移动端固定 300s 扫码/账密等待、30s 一键登录等待、2s 打开页面等待；滑块/选图/短信只做人工提示）；隐藏的 `majieluo*`/`sailiyam*`/`drift*`/`huya_cookie*`/`take_award_34c*` 等配置经核对活动代码已无读取或被注释；手机端仅支持扫码导入配置，不提供手机端生成配置二维码；`guanjia`/`wegame`/`by_hand`、`enable_multiprocessing_login`、PC 专属配置与 Windows 工具按既定限制不迁移。
- **待验证**：本轮改动后需重打包 Android release APK 做启动/配置页/桥接鉴权真机回归；iOS 原生一键登录回调（`SceneDelegate`/`AppDelegate`/`Info.plist`）尚未经 macOS CI 编译与 iPhone 真机验证；本地分支领先远端 18+ 提交，推送后 CI 才会覆盖近期改动。

## 18. Android 体验反馈清单落地记录（2026-12-31）

> 按用户长反馈清单逐组讨论、确认方案后在 Android 先实现并真机验证；iOS 专属项（灵动岛 Live Activities、推送等）留待 Android 全量收尾后统一处理。

- **第 1~4 组**（提交 `8b630a74` 及之前）：一键登录独立开关与跳回引导、登录场景提示与「回到登录页」、日志简洁色条/前缀切换/Chrome 手势全屏、概览单处数据抽取+原生卡片与汇总弹窗、统一底部操作条（保存配置/保存并运行/停止运行）、两行标题（版本/日期/作者/颜文字）、品牌启动封面、居中轻提示、重跑清日志。
- **第 5 组**（`99064099`）：账号列表 PC 两行格式（已启用仅名称、未启用「名称（未启用）」、第二行「QQ号（账密/一键）」）+ 顶部「启用 X/Y 个账号」；公共配置「登录」区置顶；权限状态卡片已开启项整行可点跳系统设置；首次启动扫码导入引导（一次）；首次运行完成后 Android 权限提醒（一次）；移动端首次使用须知统一「手机 QQ 一键登录」口径。
- **第 6 组**（`16234ca1`）：弹窗正文链接可点 +「打开网页」按钮；购买确认 3 秒倒计时；运行结果由 JSON 改为日志流内 `RunResultCard` 结构化卡片 + 摘要行。
- **第 7 组**（`29d60937`、`2189a8ab`、`33c2877d`）：外观改三档分段胶囊（跟随系统/浅色/深色，默认跟随系统）；PC 示例型文案迁为 `placeholder` 仅空值时浅灰显示，说明型保留 helper。
- **第 8 组**（`a13a10bf`）与图标（`d53039b9`）：返回键改为最小化到后台（`moveTaskToBack`，根治旧版返回退出后重开卡启动页）；全局 Chrome 式滚动隐藏顶部标题栏/底部操作条/底部 Tab（内层 Tab 与日志工具行保留）；配置基线对比 dirty 标记与「放弃修改」；公共配置/账号详情折叠块吸顶；应用图标替换为 PC 角色 AI 高清重绘 + 淡蓝底板（Android 自适应/legacy、iOS 全尺寸、启动封面）。
- **第 9 组（本轮）**：
  - **运行中实时通知/超级岛**：Android 16+ 标准 Live Updates（`POST_PROMOTED_NOTIFICATIONS` + `ProgressStyle` + `setRequestPromotedOngoing` + `setShortCriticalText`）；澎湃 OS 4 真机 `dumpsys notification` 已见 `flags=...|PROMOTED_ONGOING`，状态栏超级岛显示应用图标胶囊；运行中按阶段显示准备/登录 x/y/账号 x/y·账号名·活动 a/b：活动名/收尾，带原生已用时计时与「停止」。旧 Android 退化为普通进度通知。未使用任何厂商私有协议/白名单。
  - **完成通知**：收尾先原位展示完成态约 2.5 秒（岛上有结束态），再移除常驻通知；定时触发或 App 退到后台时投递独立结果通知（静音默认重要度、非 ongoing、autoCancel=false），真机确认需用户手动划掉，且点击可深链打开对应运行详情；前台手动运行不重复发系统通知。
  - **运行记录**：本地 `run_history/` 保留最近 30 次（定时/手动都记，含来源、定时标签、状态、账号成功/失败数、耗时、结果数据与完整日志快照），新增「运行记录」列表（全部/定时/手动筛选）与详情页（元信息 + `RunResultCard` + 当时日志），入口在「后台运行与定时」顶部与日志页工具行；通知点击直达详情。
  - **验证**：Flutter `analyze` 0 问题、32 项单测通过；真机（Xiaomi 15 Ultra / Android 17 / 澎湃 OS 4.0.5，`--debuggable-release`）验证定时触发运行、通知进度刷新、结果通知保留与划掉、通知点击深链详情、运行记录列表/筛选/详情；模拟定时触发使用真实定时 id，历史标签正确显示「定时 · 每天 10:30」。

### 18.1 登录回归修复与通知小图标替换（2026-12-31 晚）

- **一键开关默认值回归**：commit `85f0422a` 曾把本机独立一键开关默认改为开启，导致 `auto_login`（账密自动登录）每次先拉起手机 QQ 授权页 `QuickLoginAuthorityActivity`；该页的「同意」必须用户手动点击（之前真机验证中的“自动完成”是测试脚本用 adb 代点），30 秒超时后虽已回退账密登录成功，但 QQ 授权页仍留在前台，用户看到的就是“卡在同意页不动”。已恢复：本机一键开关默认 `False`（`app_settings.dart` / `qq_login._should_try_one_key`），保持关闭时账密自动登录直接走 WebView 自动填表（实测 12s 完成、全程无 QQ 页）；开启开关或选择「一键登录」模式时仍需在 QQ 页手动点「同意」，30 秒超时自动回退。
- **超时/停止自动切回 App**：新增 `ui.bringToFront` → `NativeBridge.bringAppToFront` → `MainActivity.bringAppToFront`（使用带 `setPendingIntentCreatorBackgroundActivityStartMode(ALLOW_ALWAYS)` 的 `PendingIntent` 发送，避免 Android 14+ BAL 拦截；`AppTask.moveToFront` 在本机后台不可靠）；`qq_login._try_mobile_one_key` 在等待超时或异常/停止时调用，实测 QQ 页停留 30s 后 33.4s 自动回到 App 并由账密兜底成功（总 44s），不再卡住。旧版遗留：`debug.bringToFront` 可通过 Python 桥接直接验证切前台链路。
- **通知栏/超级岛小图标**：旧的白色铃铛矢量 `ic_stat_djc.xml` 替换为由应用图标角色生成的单色剪影 PNG（`drawable-{mdpi..xxxhdpi}/ic_stat_djc.png`，24–96px；白底透明，把深色描边/眼睛/嘴转为透明镂空，深色岛上能看出角色眼睛与微笑）；通知栏/常驻实时通知/结果通知共用，真机通知卡片已确认显示角色图标；生成脚本在 `D:/_dev/make_stat_icon.ps1`（源图 `mobile_app/build/icons/app_icon_foreground_1024.png`）。
- **真机验证**：开关关闭时 `debug.login(auto_login)` 12s 完成无 QQ 页；开关开启时 3.6s 进 QQ 页 → 33.4s 自动切回 App → 44.1s 账密兜底成功；完整手动运行（开关关闭）3 分 29 秒 10/10 成功，通知文案实时刷新为「账号 1/1 · 风之凌殇 · 活动 2/10：DNF地下城与勇士心悦特权专区」，通知栏卡片显示新角色图标、进度条与停止按钮。

### 18.2 QQ 授权页「同意」自动点击（2027-01-01）

- **需求**：用户要求像 PC 版一样自动点掉 QQ 授权页的「同意」（该页必须人工确认，是全自动登录唯一的人工断点）。
- **实现**：Android 无障碍服务 `DjcAutoClickService`（AccessibilityService，对齐 PC `enable_auto_click_avatar_in_auto_login` 的自动授权体验）：
  - 服务配置 `res/xml/djc_auto_click_service_config.xml` 限制 `packageNames=com.tencent.mobileqq`，只收 QQ 窗口事件，不收集不存储屏幕内容；
  - **时间窗口机制**：`qq_login._enable_consent_auto_click` 在发起一键登录前经 `ui.enableConsentAutoClick` → `MainActivity` 设置静态 `consentWindowUntil`（约 45 秒，重试时刷新）；窗口外任何事件直接忽略，杜绝误点；
  - 窗口内监听 `com.tencent.open.agent.QuickLoginAuthorityActivity`（真机确认的完整组件名）窗口/内容事件，`findAccessibilityNodeInfosByText("同意")` 后**精确匹配 text/contentDescription 均为「同意」**（真机 dump：Button clickable=true；该页另有「取消/切换账号」），节点不可点沿父链找 clickable，找不到按钮 400ms 重试至多 15 次；点击成功即停，QQ 页自行跳转回 App。
  - 用户开启入口：`其他功能 → 权限 → QQ 授权页自动点击`（`openAccessibilitySettings` 跳系统无障碍设置；`isAccessibilityServiceEnabled` 用 `ENABLED_ACCESSIBILITY_SERVICES` 检测）；一键开关说明与登录日志提示均已更新。
- **真机验证**（Xiaomi 15 Ultra / Android 17 / 澎湃 OS 4.0.5）：
  - adb 写 `enabled_accessibility_services` + `accessibility_enabled` 首次被系统忽略，重写后生效，`dumpsys accessibility` 确认 `Bound services:{Service[label=小助手·QQ授权页自动点击...]}`，logcat `DjcAutoClick: service connected`；
  - App 权限卡片正确显示「QQ 授权页自动点击已开启」；
  - `debug.login` 端到端 ×2（大号 11.9s / 二号账号 14.4s）：QQ 当前对两账号均处于**免确认状态**（此前手动同意过），授权页不再出现、直接回跳拿票——全自动链路整体打通；「授权页出现 → 服务自动点同意」分支因 QQ 免确认暂未自然触发，节点匹配逻辑已按真机 dump 校验，待 QQ 授权记录过期后由日志 `DjcAutoClick` 自然验证。

### 18.3 iOS 灵动岛 Live Activities（2027-01-01）

- **需求**：对齐 Android 超级岛体验——iOS 16.1+ 灵动岛/锁屏展示运行状态（账号 x/y · 当前活动 · 进度 · 已用时），运行结束切完成态，定时/后台结束时另发结果通知（点击打开运行详情）。
- **实现**：
  - **Widget Extension**：`add_ios_widget_extension.py`（幂等）向 `Runner.xcodeproj/project.pbxproj` 注入 `DjcRunWidget` app-extension target（pbxproj 各 section 补齐 + Runner 的 Embed App Extensions phase 与 target 依赖 + `-weak_framework ActivityKit`）。改动 extension 结构（新增 swift/资源/构建设置）时改脚本重跑，不要手改 pbxproj（下次重跑脚本会因幂等跳过而丢失手改）。
  - **共享属性**：`ios/DjcRunWidget/DjcRunAttributes.swift` 同时编入 Runner 与 Extension（ContentState: statusText/shortText/progress/updatedAt；startedAt 计时器）。
  - **岛 UI**：`DjcRunLiveActivity.swift`——DynamicIsland compact（figure.run + shortText）/expanded（标题 + 已用时计时器 + 状态文案 + 进度条）/minimal + 锁屏视图；`widgetURL = djcmobile://run` 点击回 App（复用既有 scheme）。
  - **Runner 管理**：`DjcLiveActivityManager.swift`（iOS 16.2+；`Activity.request(content:)` API；finish 先完成态保留 2.5s 再 `.after` 移除，对齐 Android 完成态展示；`notifyResult` 时发本地结果通知，userInfo 带 `djc_run_record_id`，`AppDelegate` 的 `UNUserNotificationCenterDelegate.didReceive` 点击后经 `consumeOpenRunHistory` 通知 Flutter 打开运行详情）。
  - **通道复用**：Dart 零改动——`updateRunNotification`/`markRunStopping`/`finishRunService` 三个 MethodChannel 方法 iOS 侧映射到 manager；progress/max 归一为千分比。
- **系统要求**：iOS 16.2+ 且系统设置开启 Live Activities；15 及以下静默跳过（weak_framework 保证低版本正常启动）。免签侧载（Sideloadly）环境 Live Activities 可用（无需专用 entitlement）。
- **验证**：Dart analyze/test 全绿；iOS 编译依赖 CI（本地 Windows 无法 xcodebuild），push 后以 `mobile_app_ci.yml` 的 unsigned-ipa 构建结果为准。
