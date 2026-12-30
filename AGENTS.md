# djc_helper_public 维护指南

## 源码入口

桌面三个可执行程序的入口都在仓库根目录，构建映射见 `_build.py` 的 `build_configs`。

- 主程序从 `main.py` 进入 `main_def.py` 的 `run`，活动逻辑在 `djc_helper.py` 的 `DjcHelper`。
- 配置工具从 `config_ui.py` 的 `main` 进入。
- 自动更新器入口是 `auto_updater.py`。
- 移动端（Android/iOS）Flutter 壳入口是 `mobile_app/flutter/lib/main.dart`；内嵌 Python 入口是 `mobile_app/python/main.py`，依次走 `mobile_adapter.bootstrap` 与 `runtime.run_forever`。
- `mobile_app/python/_core/` 是 `mobile_app/build/sync_core.py` 从仓库根目录同步生成的副本（已 gitignore），**不要直接改动**；改核心逻辑要改根目录 PC 文件后重新同步/构建，同步脚本会做顶层 import 闭包自检。

## 活动维护

- 新增或恢复活动时，从 `DjcHelper.get_activity_funcs_to_run` 核对 `free_activities` 或 `payed_activities` 的注册。超快速模式由 `main_def.run` 传递方法名，`run_act` 按名调用。
- 有开关时，对照活动方法读取的字段、`config.py` 的 `FunctionSwitchesConfig` 默认值和 `config_ui.py` 的 `FunctionSwitchesConfigUi` 分组；活动开关分组表在 `activity_switches.py`，由 PC 配置工具与移动端共用，不要只改其中一端。
- **概览单处数据来源（PC 与移动端共用）**：账号概览列规格 `main_def.SAS_COLUMN_SPECS`（含 PC 列名列宽、手机分组 `group`、手机补全标签 `mobile_label`）与 `collect_sas_rows`；活动概览 `DjcHelper.collect_activity_summary_items`；常规活动预估 `main_def.collect_following_regular_activity_expected`；付费购买记录折叠规则 `BuyInfo.get_display_records` 与说明 `notes_description`。改字段/列顺序只改这些规格或 collect 函数——PC `sas`/`show_activities_summary`/`show_following_regular_activity_expected_info`/`BuyInfo.description` 仍用原 `tableify` 打印（已与旧版逐字比对一致）。移动端 `_run_accounts`/`_run_post_steps`/`_show_extra_infos_mobile`/`_show_pay_info_mobile` 不要改回直接调用上述文本打印函数，统一用 `runtime.py` 的 `_show_*_card_mobile` 经 `runtime.card` 发结构化 JSON（datetime 必须转 `str`）给 Flutter 原生渲染；`util.show_head_line` 在 `platform.patch_util_platform_funcs` 已 patch 为 `runtime.section` 事件（bootstrap 第 3 步先于业务 import，所有 `from util import show_head_line` 自动绑定手机版）。
- 概览按注册名查 `urls.py` 的 `act_name_to_url` 和 `not_ams_activities`。未命中时间信息时，AMS/IDE 活动可通过同名方法加 `_op` 查询。延期先确认实际时间来源。
- 下线前逐个确认已过期，再核对 `expired_activities`、界面过期分组和链接。查长期下线的实现时再看 `djc_helper_tomb.py`、`urls_tomb.py`。
- 移动端复用 `free_activities`/`payed_activities` 与 `run_act`，活动方法本身通常无需区分平台；但 PC 端 `main.py` 里新增的**全局启动/收尾步骤**不会自动出现在移动端，必须同步核对 `mobile_adapter/runtime.py` 的 `_ensure_login`、`_run_accounts`、`_run_post_steps` 与 `_show_startup_prompts_async`。

## 配置读写

- `config.py` 的 `load_config` 默认依次加载 `config.toml`、可选的 `config.toml.local`，再应用 `util.get_config_from_env` 选出的首个非空 `DJC_HELPER_CONFIG_*` 配置，Docker 也走这条路径。字段合并和列表重建见 `data_struct.ConfigInterface.auto_update_config`。
- 云配置由 `config_cloud.py` 的 `load_config_cloud` 单独加载，先读下载目录中的 `config.cloud.toml`，再尝试异步更新供下次使用。
- 配置工具会将合并结果写回受 Git 跟踪、随包发布的 `config.toml`。用脱敏的临时副本验证保存，隔离本地覆盖文件和环境配置，避免把真实账号或凭据写进提交和发布包。
- 移动端配置保存在 `DJC_MOBILE_DATA_DIR`（Android 为应用文档目录下的 `djc_helper_data`，iOS 为 Application Support），首次启动由 `mobile_app/flutter/assets/config.mobile.template.toml` seed 出 `config.toml`，可通过 PC 配置工具二维码导入（`config_qr.py`）。配置保存前、扫码导入覆盖前都会备份到 `config_backups/`（保留最近 10 份；`config.toml` 缺失时从最新备份恢复）；「其他功能 → 配置备份管理」支持立即备份与恢复任意备份（恢复前会先自动备份当前配置并重新加载）。
- 主题等本机 UI 偏好保存在应用数据目录的 `ui_settings.json`，不写入 `config.toml`，不随配置二维码导入导出。

## 移动端（Android / iOS）

### 结构与边界

- `mobile_app/python/mobile_adapter/`：`bootstrap.py` 控制 stub/目录/patch/注入顺序；`platform.py` 替换平台函数、脱敏与日志桥接；`runtime.py` 负责运行编排及配置/付费/公告/更新/调试命令；`qq_login.py` 是独立顶层登录实现（契约与 PC `LoginResult`/`QQLogin` 一致）；`browser.py` 封装全屏 WebView；`stubs.py`、`db_lock.py`、`bridge.py` 处理桌面依赖 stub、DB/文件原子写与 Python↔Flutter 本地 HTTP JSON-RPC（两侧请求必须带 `X-DJC-Token`，令牌由 Flutter 每次启动随机生成并经 `DJC_BRIDGE_TOKEN` 传入，不匹配返回 403）。
- `mobile_app/flutter/lib/`：`main.dart`（亮/暗主题、全屏 WebView、验证提示、日志页）；`bridge/host_server.dart`（Dart 宿主 RPC、日志缓冲与 ANSI 原样转发）、`bridge/python_runtime.dart`、`bridge/auto_update.dart`、`bridge/native_bridge.dart`；`ui/*` 对应 PC 配置工具各 Tab；`util/ansi_text.dart`（ANSI→TextSpan 与 light/dark 两套调色板）、`util/app_settings.dart`（本机偏好，`mobile_one_key_login_enabled` 与主题等合并写回 `ui_settings.json`）、`ui/overview_cards.dart`（`SectionHeaderBar` 分节标题条与 `OverviewCard` 四类概览卡片，日志流混排 `LogItem` 与工具行「概览(N)」汇总弹窗复用同一组件；告警字段 `warn` 强制 `colorScheme.error` 忽略内嵌 ANSI 颜色）。
- 共享给移动端的 PC 侧模块：`activity_switches.py`、`config_defaults.py`、`config_qr.py`，以及 `config_ui.py` 对 `activity_switches` 的 import。新增共享字段/默认值要同时核对 PC 与移动端展示。

### 运行与流程约定（须与 PC 打包版保持一致）

- **付费口径**：`platform.patch_util_platform_funcs` 把 `util.run_from_src` 固定为 `False`，因为移动端以 `main.py` 启动会让 `sys.argv[0]` 以 `.py` 结尾，从而被误判为源码运行而全部放行。不要移除此补丁；免费用户只跑免费活动，付费活动仅在 `BuyInfo.is_active()` 生效时加入。
- **启动预检**：`_ensure_login` 负责缓存/扫码/账密登录，并执行 `fetch_pskey`、`check_skey_expired`、`get_bind_role_list`；`_run_accounts` 检测重复 QQ（按 `disable_clear_login_status_when_duplicate_login` 决定清登录态中止或仅提示）。`_check_djc_role_binding` 是移动端改写版（只提示，不能照搬 PC 的 `while True + pause()` 阻塞循环）。
- **运行前**：`show_buy_info` → `sas`（账号概览）→ `try_join_xinyue_team`（固定队/自动匹配）→ `show_activities_summary`；**运行后**：`_run_post_steps` 依次处理编年史补领、`try_take_xinyue_team_award`、`auto_send_cards`、`_show_extra_infos_mobile`（活动信息 + 未来常规活动预估 + 移动端版小提示，**不要**改回 PC `show_extra_infos`，其 `show_tips` 文案含 chrome/autojs/PC 配置工具位置等手机端不存在的内容）、`_show_pay_info_mobile`（付费信息、到期弹窗与每周「新增付费方案」提示）、`show_recommend_reward_tips`、`sas`、`show_lottery_status`。这些 PC 辅助函数通过 `_make_compat_cfg` 的副本调用：其中强制关闭 `enable_multiprocessing`/`enable_super_fast_mode`，避免误走 PC 多进程池分支。
- **并发模型**：登录阶段共享一块 WebView，由 `_LOGIN_LOCK` 串行；登录完成后按 PC 公共配置三字段决定执行方式：`enable_multiprocessing` 关闭=串行；开启且 `enable_super_fast_mode` 关闭=账号级并发（账号内活动串行）；两者都开=所有「账号 × 活动」任务提交线程池（`ThreadPoolExecutor`，上限取 `cfg.get_pool_size()`，规则同 PC `multiprocessing_pool_size`：0=核数、-1=1/2、-2=1/4、-3=按模式、正整数=固定值）。每个任务是独立的账号/配置深拷贝，不要依赖共享可变状态；停止事件 `_STOP_EVENT` 由各任务开头检查。`_show_parallel_tips` 输出并发配置一次性提示与活动级并行每月副作用提醒，`_show_duration_hints` 在运行超过 10 分钟且未同时开启两项并发时每周提示「用时过久」。
- **启动提示与杂务**：运行开始时触发 `try_migrate_db` 与日志目录清理；后台线程展示移动端版首次使用须知（使用须知/教程引导/自动登录须知，各一次）、支付宝红包每周带图提示（`enable_alipay_redpacket_v3` 与云端 `enable_alipay_redpacket` 均开启时，经 `ui.alert` 的 `image` 字段展示 Flutter asset）、PC 同款公告、首次新版本内容、版本过旧提醒。`update.autoCheck` 需 Flutter 传 `platform`（android/ios）：启动时 DLC 用户只看 `auto_update_on_start` 并自动下载安装（Android，不受 `check_update_on_start` 限制），非 DLC 按 `check_update_on_start` 提示；结束时 Android 的 DLC 跳过（`dlc_no_end_update`），非 DLC 与 iOS 的 DLC 按 `check_update_on_end` 提示；iOS 只返回 `should_notify` 不返回 `should_download`。云配置 `try_auto_update_ignore_permission.can_ignore(now_version, now)` 命中时优先于以上开关/DLC 权限强制检查更新。`cmd_runtime_start` 的顶层未捕获异常除写日志外会弹「运行出错」提示框（traceback 经脱敏截断）。
- **登录能力**：支持 normal/xinyue/qzone/club_vip/iwan/supercore/djc/jinggai 八种登录态；`guanjia`/`wegame` 移动端标记不支持并返回空结果（当前相关活动已过期）；`by_hand` 自动迁移为 `qr_login`。移动端登录方式下拉只显示两项：`auto_login` 显示「账密自动登录」（读本机独立开关决定是否先试一键授权，失败/未开启回退账密），`qr_login` 在手机上显示「一键登录」（始终先尝试手机 QQ 一键授权，有账密回退账密、无密码转手动网页；底层值仍为 `qr_login` 以与 PC 配置语义兼容）。**一键授权开关存本机 `ui_settings.json` 的 `mobile_one_key_login_enabled`（默认 True，界面在公共配置「登录」区）**，不复用 PC `common.login.enable_auto_click_avatar_in_auto_login`；Python 侧 `qq_login._should_try_one_key` 直接读取该 JSON（路径为 `dirname(DJC_MOBILE_DATA_DIR)/ui_settings.json`），Flutter `AppSettings` 保存时必须合并写回避免覆盖 `theme` 等键。一键回跳在小米/澎湃 OS 上经 `https://ssl.ptlogin2.qq.com/jump` 路由回本 App（Manifest 已声明该 host/path 的 intent-filter，`extractCallbackUrl` 已识别）：需在系统「默认打开」页选「在此应用内」并通过「添加链接」勾选 `ssl.ptlogin2.qq.com`（Android 12+ 单域名放行，无需设默认浏览器），并允许 MIUI 唤醒确认（小助手打开 QQ、QQ 打开小助手均点「始终允许」）；Android 11 及以下为「打开方式」选择框选本 App 并点「始终」。Android 由 `AndroidManifest` 注册 `djcmobile` scheme + `MainActivity.onNewIntent` 转发；iOS 由 `Info.plist` 的 `CFBundleURLTypes` 注册 `djcmobile`，`SceneDelegate` 把 `willConnectTo`/`openURLContexts` 交给 `AppDelegate.handleOneKeyCallback`（冷启动缓存待 `getInitialCallbackUrl` 取走，运行中走 `onOneKeyCallback`；Flutter `main.dart` 对冷启动回调做了待 WebView 就绪补发）。iOS 版 QQ 是否遵守 `schemacallback` 仍需真机验证。滑块、选图、短信验证只通过 `ui.hint` / 全屏 WebView 提示人工完成，不做自动识别。登录轮询读 `skey/uin` 显式用 `browser.get_cookies("https://qq.com/")`（不依赖当前页 URL，避免跳到空白/错误页读不到票据）；拿到 `skey` 立即 `browser.hide()` 切回 App，后台采集 `p_skey`（`vuserid` 已废弃只顺读不阻塞）；WebView 可见时系统返回键只把登录页隐藏到后台（`main.dart` `PopScope`）。落盘日志 `runtime_log.txt` 启动时轮转为 `runtime_log.prev.txt` 保留上次现场，`onReceivedError` 只记主文档错误避免子资源报错刷屏。PC 公共配置的其余 `common.login` 字段（各阶段超时、慢速重试等待、滑块自动处理、Chrome/iframe 相关）在移动端 WebView 登录里没有对应阶段，**保持隐藏且不读取**；移动端固定 300 秒轮询上限、30 秒一键登录等待、打开页面 2 秒等待，不要在界面暴露改了不起作用的登录字段。

### UI 约定

- 默认浅色主题，`其他功能 → 外观 → 深色模式` 可切换并持久化到 `ui_settings.json`；`MaterialApp` 同时提供 `theme`/`darkTheme`。新增页面/控件用 `Theme.of(context).colorScheme`（如 `onSurfaceVariant`/`outline`/`dividerColor`），不要硬编码 `Colors.black54`/白/黑边框。
- 日志页跟随主题：`util/ansi_text.dart` 的 `AnsiPalette.light/dark` 两套配色；Python 侧 `_BridgeLogHandler` 复用 PC `consoleLogFormatter`（保留 ANSI），`platform.sanitize(keep_ansi=True)` 用于日志/print，`ui.alert`/`ui.hint` 继续去 ANSI；`runtime_log.txt` 落盘去掉 ANSI。移动端日志列表默认「简洁模式」（`parseCompactLogLine` 左侧级别色条 + 正文，点击行弹详情显示带前缀原文并支持去 ANSI 复制），日志页顶部工具行右侧「前缀:关/开」切换完整前缀；日志页 **Chrome 手势：手指往上划看内容**（`scrollDelta>0` 或底部 `OverscrollNotification`）触发 `host.logFullscreen`（收起 AppBar、顶部工具行、底部操作条与底栏，`SafeArea(top:)` 避免压状态栏），**手指下拉**退出恢复；仅响应手动触摸（`dragDetails != null`）且手指按下立即停自动跟随，返回键在全屏时优先退出全屏。改脱敏规则（`skey`/`p_skey`/`password`/`access_token`/`qc_k`/`cookies`）时保留 keep_ansi 场景下不吞掉重置码、且不泄漏凭据。
- 账号删除入口在账号详情页底部「危险操作」区（带二次确认），账号列表不直接放删除图标以免误触。底部操作条在主框架统一（`_MainTabs` + `ui/save_run_bottom_bar.dart`，位于底部两个 Tab 之上；`ConfigPage` 用 `showBottomBar: false` 交给外层）：未运行时两个 Tab 均为 `[保存配置][保存并运行]`（运行前先自动保存并切到运行页），运行中左键原位变红「停止运行」、右键禁用「运行中...」。保存成功/运行前自动保存/点停止等轻提示统一用 `ui/center_toast.dart` 的 `showCenterToast`（屏幕正中浮出约 1.8 秒、`IgnorePointer` 不挡操作），不要用底部 SnackBar 挡 Tab。每次运行开始先 `host.clearLogs()` 清空上一轮界面日志与概览卡片汇总（落盘 `runtime_log.txt` 保留历史并追加一行分隔标记）。标题栏两行：首行「DNF蚊子腿小助手」（无「移动端」后缀），副行 `v{version} {ver_time} by风之凌殇 {randomFace}`（来自 `config.meta`，颜文字调 `util.get_random_face()` 每次启动取一次并固定）；「其他功能」页不再放名称版本卡。Python 就绪前整页显示品牌启动封面 `_buildSplash`（`assets/app_icon.png` + 应用名 + 进度条 + 「正在初始化，请稍候…」，超 10 秒补提示，失败给重试按钮），不出现 Python/运行时字样。付费页「购买卡密」区只在卡密界面显示时渲染（对齐 PC `enable_card_secret` / `show_card_secret` 逻辑）；公共配置「其他」暴露 `enable_alipay_redpacket_v3`（每周红包带图提示开关）。
- 启动后全屏 WebView 承载登录/验证，验证提示卡片放在屏幕中上部居中，不遮挡题目；不要改成阻塞运行或自动识别验证码。

## 开发与验证

- 保持 Python 3.8 兼容，具体版本见 `.python-version`（当前 3.8.7）。Windows 开发用 `.venv_dev` 和 `requirements_dev.txt`，构建用 `.venv` 和 `requirements.txt`。
- Linux 运行和开发分别用 `requirements_linux.txt`、`requirements_linux_dev.txt`，Docker 用 `requirements_docker.txt`。共享运行和开发依赖分别在 `requirements_z_base.txt`、`requirements_z_dev_base.txt`。升级前核对 pywin32、leancloud 等依赖旁的打包兼容说明。
- 先用开发环境的 `python -m pytest -q` 指定根目录下相关的 `test_*.py` 文件。涉及持久化时在隔离副本中运行，例如 `test_first_run.py` 会写入 `.db_v2`，`test_main_def.py` 会重置测试记录。
- 完整检查见 `.github/workflows/pytest.yml` 和 `tox.ini`。`tox -e lint` 会按 `.pre-commit-config.yaml` 对全部跟踪文件运行钩子，可能自动改写文件。运行前后对照 Git 状态和差异，避免混入无关修改。
- 移动端 Python 开发环境在 `mobile_app/python/.venv_mobile`（依赖见 `requirements_mobile.txt`、`pyproject.toml`；serious_python 6.2.0 + Python 3.12.16，注意 pycryptodome 需 3.23.0 等有移动 wheel 的版本）。Flutter SDK 路径见 `mobile_app/flutter/android/local.properties` 的 `flutter.sdk`；国内环境构建需设置 `PUB_HOSTED_URL=https://pub.flutter-io.cn`、`FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`，并复用 `~/.flet/cache/python-build/v3.12.16`、`~/.flet/cache/dart-bridge/v1.12.0`（`build_android.sh` 会自动检测）。
- 移动端验证顺序：`cd mobile_app/flutter && flutter analyze && flutter test`；改 Python 适配层先 `python -m py_compile` 相关文件；需真机验证时用 `bash mobile_app/build/build_android.sh --release` 重打包并 `adb install -r`（同签名可保留数据）。`mobile_app/build/android_smoke_test.sh`、`ios_smoke_test.sh` 与 `mobile_app/flutter/integration_test/app_smoke_test.dart` 供模拟器/CI 冒烟，**CI 不跑真实账号登录与活动**；集成测试断言避免依赖会被滚出屏幕的首条日志。
- 真机调试注意：正式 release 包不可 debuggable（`run-as` 失效），但本地桥接有 `X-DJC-Token` 鉴权，因此 `debug.*` 命令在 release 也注册；`runPendingDebugTasks` 只读应用内部文档目录的 `pending_tasks.json` 并把结果写入同目录 `debug_result.json`，同时在私有目录写 `debug_bridge.json`（含 Python 端口与令牌，供 `run-as` 脚本从电脑直连桥接实时诊断）。需要 `run-as` 调试 release 时，用 `bash mobile_app/build/build_android.sh --debuggable-release` 构建（纯 AOT release + release 签名 + 仅清单写 `android:debuggable=true`，产物 `djc_helper_mobile_debuggable.apk`，同签名覆盖安装保留数据；**不要**直接改 `buildType.isDebuggable=true`，否则 Flutter `buildModeFor` 会把 Dart 切回 JIT debug 编译且 Gradle 清单缓存易产出旧 APK）；需要 JIT debug 包也可用 `--debug-release-sign`（会走 `debuggable` 构建）。`pending_tasks.json` 只能通过 `run-as` 写入内部目录（app 进程无权限删除 `/data/local/tmp` 文件，不要往那里扫）。调试配置/凭据放仓库外临时文件（如 `D:/_dev/djc_mobile_config*.toml`），不要提交、不要粘进日志或提交记录；账号密码/skey/cookie/配置不出设备，但使用/付费统计按 PC 口径上报（GA4 走 PC `usage_count.increase_counter`，LeanCloud 计数由 `platform.patch_usage_count` 用 REST API 实现以避免引入 leancloud/gevent 移动端不可用依赖）；`_run_accounts` 调用 `_report_usage_info_mobile`（Flutter 通过 `DJC_MOBILE_PLATFORM` 传 android/ios，使 `run_system` 上报 Android/iOS 而不是 Linux）、`try_report_pay_info`、`run/begin`/`run/end`/耗时统计，`run_forever` 上报 `open_by=mobile`；调整隐私策略或桥接鉴权（`DJC_BRIDGE_TOKEN` / `X-DJC-Token`）时需同步这些位置。

## 文档与发布

- 先改根目录 `README.MD`、`CHANGELOG.MD`。发布时 `_commit_new_version.py` 会覆盖 `docs/README.md`、`docs/CHANGELOG.md`。需提前更新网站时只复制对应文件，直接运行该脚本会暂存整个 `docs/` 并创建提交。
- 发布前核对 `version.py` 的 `now_version`、`ver_time` 与更新日志首个 `# v版本号 年.月.日` 标题，确保发布输入和标签对应同一版本。手填版本不会同步改变补丁和提交所用的版本号。移动端 Android 的 versionName/versionCode 由 `mobile_app/build/get_app_version.py` 从 `version.py` 推导，改版本时两端自动对齐。
- `_gen_changelog_for_github_release.py` 提取首个版本段。`update.py` 会解析更新日志的版本日期、顶部「更新公告」及 README 中的「链接: … 提取码: …」行。改版式时验证这些字段仍可提取。
- 日常验包用临时目录核对清单。`_build.py` 会清空非空的本地 `test.py` 并更新构建环境，`_package.py` 会重建同版本发布目录。仅在明确发布时运行 `_release.py`，它还会提交、上传、重建标签并推送。
- 移动端构建与分发：`bash mobile_app/build/build_android.sh [--debug|--release]`（release 仅 arm64-v8a，产物 `mobile_app/flutter/build/app/outputs/flutter-apk/djc_helper_mobile.apk` 及 `DNF蚊子腿小助手_Android_v{version}_by风之凌殇.apk`）；iOS 用 `build_ios.sh`（无签名 IPA，侧载见 `mobile_app/IOS_INSTALL.md`）。`.github/workflows/mobile_app_ci.yml` 跑 Flutter 测试、Android 模拟器冒烟（ubuntu-24.04 + KVM）与 iOS 无签名 IPA 冒烟；`.github/workflows/package.yml` 在 tag 发布时构建 Android/iOS 产物。
- Android release 签名：解析优先级为环境变量 → `mobile_app/flutter/android/key.properties`（本地临时）→ 后台私有仓库 `android_signing/`（唯一保存地，默认位于主仓库同级 `../djc_helper_backend`，可用 `DJC_HELPER_BACKEND_DIR` 覆盖，逻辑见 `mobile_app/build/resolve_android_signing.py`）。GitHub Actions 使用 4 个 secrets：`ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`；`key.properties` 与 `*.jks`/`*.keystore` 已 gitignore，绝不能提交。更换密钥时同步更新后台仓库与 GitHub secrets。
- 移动端设计/实现/限制/分发记录在 `mobile_app/DESIGN.md`（§14 实现范围与真机结果、§15 iOS、§16 分发与 CI），另有 `mobile_app/REVIEW.md`、`mobile_app/IOS_INSTALL.md`。改移动端架构、权限、签名、更新策略或已知平台限制时同步更新对应章节。
- `AGENTS.md` 仅供仓库维护，不能进入发布包、增量补丁、Docker 镜像或源码归档（已配置 `.gitattributes` export-ignore、`.dockerignore`）。改打包范围时核对 `_package.py` 的文件清单和整目录复制项、`.dockerignore`、`.gitattributes`；`mobile_app/python/_core/`、`.venv_mobile/`、`mobile_app/flutter/build/`、`_screenshots/`、`p0_report.json` 等构建产物已在 `.gitignore` 排除。
