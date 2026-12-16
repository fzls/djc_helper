# djc_helper_public 维护指南

## 源码入口

三个可执行程序的入口都在仓库根目录，构建映射见 `_build.py` 的 `build_configs`。

- 主程序从 `main.py` 进入 `main_def.py` 的 `run`，活动逻辑在 `djc_helper.py` 的 `DjcHelper`。
- 配置工具从 `config_ui.py` 的 `main` 进入。
- 自动更新器入口是 `auto_updater.py`。

## 活动维护

- 新增或恢复活动时，从 `DjcHelper.get_activity_funcs_to_run` 核对 `free_activities` 或 `payed_activities` 的注册。超快速模式由 `main_def.run` 传递方法名，`run_act` 按名调用。
- 有开关时，对照活动方法读取的字段、`config.py` 的 `FunctionSwitchesConfig` 默认值和 `config_ui.py` 的 `FunctionSwitchesConfigUi` 分组。
- 概览按注册名查 `urls.py` 的 `act_name_to_url` 和 `not_ams_activities`。未命中时间信息时，AMS/IDE 活动可通过同名方法加 `_op` 查询。延期先确认实际时间来源。
- 下线前逐个确认已过期，再核对 `expired_activities`、界面过期分组和链接。查长期下线的实现时再看 `djc_helper_tomb.py`、`urls_tomb.py`。

## 配置读写

- `config.py` 的 `load_config` 默认依次加载 `config.toml`、可选的 `config.toml.local`，再应用 `util.get_config_from_env` 选出的首个非空 `DJC_HELPER_CONFIG_*` 配置，Docker 也走这条路径。字段合并和列表重建见 `data_struct.ConfigInterface.auto_update_config`。
- 云配置由 `config_cloud.py` 的 `load_config_cloud` 单独加载，先读下载目录中的 `config.cloud.toml`，再尝试异步更新供下次使用。
- 配置工具会将合并结果写回受 Git 跟踪、随包发布的 `config.toml`。用脱敏的临时副本验证保存，隔离本地覆盖文件和环境配置，避免把真实账号或凭据写进提交和发布包。

## 开发与验证

- 保持 Python 3.8 兼容，具体版本见 `.python-version`（当前 3.8.7）。Windows 开发用 `.venv_dev` 和 `requirements_dev.txt`，构建用 `.venv` 和 `requirements.txt`。
- Linux 运行和开发分别用 `requirements_linux.txt`、`requirements_linux_dev.txt`，Docker 用 `requirements_docker.txt`。共享运行和开发依赖分别在 `requirements_z_base.txt`、`requirements_z_dev_base.txt`。升级前核对 pywin32、leancloud 等依赖旁的打包兼容说明。
- 先用开发环境的 `python -m pytest -q` 指定根目录下相关的 `test_*.py` 文件。涉及持久化时在隔离副本中运行，例如 `test_first_run.py` 会写入 `.db_v2`，`test_main_def.py` 会重置测试记录。
- 完整检查见 `.github/workflows/pytest.yml` 和 `tox.ini`。`tox -e lint` 会按 `.pre-commit-config.yaml` 对全部跟踪文件运行钩子，可能自动改写文件。运行前后对照 Git 状态和差异，避免混入无关修改。

## 文档与发布

- 先改根目录 `README.MD`、`CHANGELOG.MD`。发布时 `_commit_new_version.py` 会覆盖 `docs/README.md`、`docs/CHANGELOG.md`。需提前更新网站时只复制对应文件，直接运行该脚本会暂存整个 `docs/` 并创建提交。
- 发布前核对 `version.py` 的 `now_version`、`ver_time` 与更新日志首个 `# v版本号 年.月.日` 标题，确保发布输入和标签对应同一版本。手填版本不会同步改变补丁和提交所用的版本号。
- `_gen_changelog_for_github_release.py` 提取首个版本段。`update.py` 会解析更新日志的版本日期、顶部「更新公告」及 README 中的「链接: … 提取码: …」行。改版式时验证这些字段仍可提取。
- 日常验包用临时目录核对清单。`_build.py` 会清空非空的本地 `test.py` 并更新构建环境，`_package.py` 会重建同版本发布目录。仅在明确发布时运行 `_release.py`，它还会提交、上传、重建标签并推送。
- `AGENTS.md` 仅供仓库维护，不能进入发布包、增量补丁、Docker 镜像或源码归档。改打包范围时核对 `_package.py` 的文件清单和整目录复制项、`.dockerignore`、`.gitattributes`。
