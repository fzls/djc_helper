# 移动端方案第四轮审核结论（针对 DESIGN.md v4）

## 总结论

**v4 已无阻塞级架构问题，可以进入 P0 可行性验证。** 上一轮提出的契约字段、`by_hand` 取舍、10 模式降级策略、QQ App 拉起/回跳、`dart_bridge` 双向调用、首启模板安全、DB 三类写路径补丁等均已吸收，且对代码的引用（`djc_helper.py:244-249/290/297/2530/11845/11860`、`main_def.py:248`、`config_ui.py:2315`、`util.py:1359-1413`、`urls.py:663-684/719-736`）核对无误。以下是 P0/P1 落地时仍需注意的点，不阻塞进入 P0。

## 一、已核对确认没问题的部分

- `LoginResult` 字段与默认值、无参构造、`guanjia_skey_version = 0` 已与 PC `qq_login.py:70-119` 对齐。
- `QQLogin` 构造兼容 `QQLogin(cfg, window_index=...)` 与 `QQLogin(cfg)`，`login/qr_login` 关键字调用兼容，`main_def.py:248` 的 `check_and_download_chrome_ahead()` 已加 no-op，`by_hand` 已明确不支持并给迁移/保护方案。
- `sys.modules["qq_login"]` 同契约注入后，`djc_helper.py` / `main_def.py` 的 `from qq_login import ...` 可命中移动实现，PC `qq_login.py` 不再进入运行时。
- 依赖闭包 44 个本地模块、`utils/reference_data/`、`config.example.toml` 清洗 seed、去掉 selenium 改 stub、`serious_python` 的 `-r -r -r` 写法和 Android `minSdk 23+`（无需那串 Gradle native 配置）均已核实。
- 三类写路径（`DBInterface`、`util.with_cache`、`urls.py` 直接写）已给出不串行化网络的锁/原子写方案。

## 二、P0 门槛（方案已列，建议明确“不通过不进入 P1”）

1. **10 种登录模式实测表 + 降级结论**：现有代码只有 4 种模式真正调用过 `get_login_url`（`normal/qzone/club_vip/wegame`）；其余 6 种（`xinyue/guanjia/iwan/supercore/jinggai/djc`）必须实测出顶层 URL/OAuth → 目标域名 → Cookie → `LoginResult` 字段表。验证失败的模式按方案降级（活动页人工登录后采 Cookie，或要求切 `qr_login`），不得对外承诺 10 模式全自动。
2. **`dart_bridge` Dart→Python 方向**：当前方案是“Python 报 ready 后阻塞等命令队列；若不支持反向调用，则 Python 短轮询 Dart 命令队列”。P0 要验证真实速度/阻塞表现，并确认 Flutter 点“运行”后 Python 能收到 `runtime.start`、期间 Python 调 Dart（`browser.*`/`config.*`/`ui.*`）不死锁。
3. **WebView 拉起 QQ App**：验证 `mqq://`/自定义 scheme 在 `shouldOverrideUrlLoading` 中拦截并打开手机 QQ、授权后回到 App 恢复 WebView 状态；Android 11+ `<queries>` 和 iOS `LSApplicationQueriesSchemes` 一并验证。
4. **移动 wheel 与运行环境**：`pycryptodome` 无 Android/iOS 3.12 wheel 时，兼容 shim 的实际范围要覆盖 `data_struct.py` 的 AES-ECB（加解密）和 `sign.py` 的 RSA PKCS1_v1_5 公钥加密；`cryptography` 也需验证目标 ABI wheel。`multiprocessing` 只验证 import，不 spawn。

## 三、仍需处理的落地细节

1. **运行入口的配置一致性**：协议里 `runtime.start(accounts)` 由 Dart 传账号列表，但 Python 实际配置来自 `config.toml`。如果用户改了表单未保存就点运行，会出现“Flutter 传的账号”和“Python 读的配置”不一致。建议二选一：运行前强制/自动保存配置并在 UI 提示；或改为 `runtime.start()` 无参、由 Python 重新读取已保存的 `config.toml`。另外 v1 标称单账号，配置界面应限制/提示只保留一个有效账号，避免列表里多账号被静默忽略。
2. **敏感数据与系统备份**：既然承诺“账号密码、Cookie、skey 不出设备”，需要防 OS 自动备份：
   - Android 设 `android:allowBackup="false"`（API 31+ 同时配 `dataExtractionRules`/`fullBackupContent`），避免 config.toml、WebView Cookie、`.db_v2/.cached` 被系统云备份。
   - iOS 对沙盒内配置文件、`.cached`、`.db_v2` 设置 `isExcludedFromBackup = true`。
   - PC 代码中有 `print_cookie()` 等 debug 日志会打印 cookie 值；手机端日志会落文件/转发 UI，正式包应提高敏感日志过滤（或运行时屏蔽 cookie/skey/password 的日志输出）。
3. **`sync_core.py` 闭包自检的误报**：同步模块里存在函数内 PC-only 导入，例如 `util.py:393` 的 `from qt_wrapper import show_message`（在 `message_box` 的 Windows/Qt 分支内，不执行但 AST 能扫到）。闭包自检若扫描所有 `ast.Import/ImportFrom` 会误报缺 `qt_wrapper.py`；应只检查模块顶层 import，或维护“函数内可选导入”白名单。首启模板不要拷贝开发机 `config.toml`（当前工作树是默认占位值，但构建脚本必须从 `config.example.toml` 清洗生成并清空账号）。
4. **`install_db_locks()` 与补丁顺序**：§5.5 把 `install_db_locks()` 放在 `import mobile_adapter.qq_login` 之前；其中要 patch `urls.py` 直接写函数就需先 import `urls`（当前 `urls` 不依赖 `qq_login`，安全，但建议在 `db_lock` 中写清“patch 哪些模块/函数”，或延迟到 `urls` import 后再 patch）。`util.with_cache` 补丁注意缓存 miss 后锁内重新 load 合并本次 key 时保留旧异常保底值和 `CacheInfo._update_at` 语义。
5. **`selenium` stub 的最小结构**：`util.py:33` 是 `import selenium.common.exceptions`，`:106` 使用 `TimeoutException` 等；stub 要建立 `selenium`、`selenium.common`、`selenium.common.exceptions` 的模块层级与异常类属性，不能只放一个空模块。
6. **运行日志/输出体验**：PC 代码大量 `print`/`count_down` 带 `\r` 刷新，全部经 `runtime.print` 推给 Flutter 会导致高频消息；建议 Flutter 侧按行缓冲/节流刷新，并对单次运行日志做本地环形缓冲，避免长时间运行内存膨胀或 UI 卡顿。
7. **首启流程**：明确 `config.get` 在 seed 完成前返回空模板的调用约定（例如返回 `{account_configs: []}` 还是带完整默认字段的模板），以及首次 seed 的触发点（App 启动时 Python 初始化阶段）、seed 失败时的提示。

## 四、结论

- 方案文档层面 **通过**，可以按 §10 进入 P0。
- P0 结束必须产出：① 10 模式登录参数/降级表；② dart_bridge 双向调用闭环证明；③ 手机内 `import djc_helper → load_config → 跑 1 个免费活动` 记录；④ 三类写路径原子性验证结果。若 ① 或 ② 不通过，应先降级范围（例如只保证 `normal/qr_login` 或改为活动页人工交互模式），不要直接进入 P1/P2。

## 五、最终落地核对（2026-12-27，详见 DESIGN.md §14）

- **登录模式**：8 种支持模式（normal/xinyue/qzone/club_vip/iwan/supercore/djc/jinggai）均已真机验证账密登录成功；wegame/guanjia 标记不支持并跳过；一键登录保留但默认关闭（QQ 忽略 schemacallback 转默认浏览器）。
- **运行入口**：改为 `runtime.start()` 无参，Python 重读已保存 `config.toml`；App 运行前自动保存并阻止运行中保存/导入；采用多账号并发（ThreadPoolExecutor，账号间并发、同账号活动串行、登录全局串行）。
- **敏感数据与备份**：已配置 `allowBackup=false`、`dataExtractionRules`/`fullBackupContent`；日志转发脱敏并去除 ANSI；配置文件/登录票据不进入仓库。
- **闭包与 stub**：`sync_core.py` 仅做顶层 import 闭包自检（当前 40 模块通过）；selenium stub 含三级模块结构；pycryptodome 3.23.0。
- **三类写路径**：`db_lock.install_db_locks()` 已在 bootstrap 安装，并在桌面隔离 bootstrap 环境并发验证 `with_cache` / `DBInterface.update` / `urls.open` 原子性通过。
- **新增配套**：PC 二维码导出/移动端扫码导入（`config_qr.py`、`config_ui.py`、`qrcode==7.4.2`）；Android 前台服务/定时/自动更新检查/付费与其他功能页；已知限制（MIUI/HyperOS 后台冻结导致定时不触发）与后续项见 DESIGN.md §14.3。
