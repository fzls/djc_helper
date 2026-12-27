# iOS 版自行安装说明（未签名 IPA + Apple ID 自签名侧载）

> 适用版本：从 GitHub Actions（`package.yml` 的 Release 产物 `djc_helper_mobile_unsigned.ipa`，或 `Mobile App CI` 的 artifact `djc_helper_mobile_ios_unsigned`）下载的**未签名** iOS 安装包。
> iOS 系统强制要求代码签名，无法像 Android 那样下载后直接安装；本说明使用**免费的 Apple ID + 免费侧载工具**完成签名安装。
> 免费 Apple ID 签名**只有 7 天有效期**，到期后需重新签名安装；本 App **不支持后台常驻/定时运行**、**不支持 App 内自动更新**（检查更新仅提示前往下载页面）。

## 准备

1. **iPad / iPhone**：iOS / iPadOS 15 及以上。
2. **电脑**：
   - Windows：安装 **非 Microsoft Store 版**的 iTunes（提供苹果设备驱动）、iCloud、以及 [Sideloadly](https://sideloadly.io/)（免费侧载工具）。
   - macOS：可装 Xcode / AltStore / Sideloadly（任选）。
3. **数据线**：iPad 自带或支持数据传输的 USB-C 线（部分第三方线只能充电，不能传输数据）。
4. **Apple ID**：你自己的免费 Apple ID 即可（需要能接收双重认证验证码）。

### Windows 安装说明（实测踩坑记录）

1. 安装 iTunes（官网 64 位安装包）。若安装完成后 `服务` 中没有 `Apple Mobile Device Service`、连接 iPad 后设备管理器没有 `Apple Mobile Device USB Device`：
   - 说明只装了 iTunes 本体，需要补装 `Apple Mobile Device Support`：从 `iTunes64Setup.exe` 内嵌 CAB 解出 `AppleMobileDeviceSupport64.msi`，用 `msiexec /i AppleMobileDeviceSupport64.msi /qn` 安装。
2. 安装 iCloud 7.21（Sideloadly 依赖其组件）。若静默安装报错 1722（`RuniCloudUpgrade` / `iCloud.exe /upgrade`）：
   - 从 `iCloudSetup.exe` 内嵌 CAB 解出 MSI，按顺序安装 `AppleApplicationSupport64.msi` → `AppleApplicationSupport.msi`（32 位，关键）→ `Bonjour64.msi` → `iCloud64.msi`。
3. 安装 Sideloadly（`SideloadlySetup64.exe`，默认装到 `%LOCALAPPDATA%\Sideloadly`）。
   - 实测以管理员 UAC 启动时进程可能秒退，普通权限启动即可正常运行。

## 安装步骤

1. 下载 `djc_helper_mobile_unsigned.ipa` 并保存到电脑。
2. 用数据线连接 iPad 和电脑；iPad 解锁并弹出「要信任此电脑吗？」时点「信任」。
3. 打开 **Sideloadly**：
   - 左上角 IPA 图标选择下载的 `.ipa` 文件；
   - 「iDevice」确认识别到你的 iPad（例如 `xxx 的 iPad (27.2.1) ... @USB`）；
   - 「Apple ID」填写你的 Apple ID 邮箱；
   - 点击 **Start**。
4. 按弹窗提示输入 **Apple ID 密码**（只发给苹果服务器；**不能用 App 专用密码**），如账号开启双重认证，输入其他设备/短信收到的 6 位验证码。
5. 等待进度到 100% 并显示 IPA hash 即安装完成（免费签名后 Bundle ID 尾部会附加 Team ID 后缀，如 `com.djchelper.djcHelperMobile.XXXXXXXXXX`，属于正常现象）。
6. **在 iPad 上信任开发者证书**：设置 → 通用 → VPN 与设备管理 → 开发者 App → 点 `Apple Development: <你的 Apple ID>` → 点「信任」→ 再点「信任」。
7. **开启开发者模式**（iPadOS 16 及以上必须）：设置 → 隐私与安全性 → 滑到底部「开发者模式」→ 打开 → 按提示重启 iPad → 重启解锁后弹窗「打开开发者模式？」→ 点「打开」。
8. 回主屏幕打开「DNF蚊子腿小助手」：
   - 首次启动可能弹出「本地网络」权限（用于局域网扫码导入电脑配置）和「通知」权限，均建议允许；
   - 等待几秒，顶部状态变为「Python 就绪」后即可使用。

## 7 天限制与续期

- 免费 Apple ID 签名的 App 在 **7 天**后无法继续打开（提示「开发者证书已过期」或类似），需重新用 Sideloadly 安装一次（步骤同上；重新安装不会清除 App 数据，配置和登录态保留在设备上）。
- 可用 AltStore / SideStore 在同一 Wi-Fi 下通过电脑自动续签；或者自己每隔 7 天手动重签一次。
- 只有自己的 Apple ID 签名的 App 能在自己的设备上运行，无法把别人签好的 IPA 直接分享给其他用户安装（除非使用付费 Apple Developer Program 的 Ad Hoc / TestFlight）。

## 使用限制

- 不支持后台常驻与定时自动运行：运行任务时请保持 App 在前台（息屏或切后台后任务可能被系统暂停）。
- 不支持 App 内自动更新：可在「配置 → 其他功能 → 检查更新」查看新版本并前往下载页面，下载新 IPA 后重新用 Sideloadly 签名安装即可覆盖升级。
- 一键登录（拉起 QQ App）已注册 `djcmobile` 回调 scheme 并实现回跳转发，但 iOS 版手机 QQ 是否遵守 `schemacallback` 仍需真机验证；若不支持会自动回退账密/扫码登录。其余登录、活动运行、配置、扫码导入配置等功能与 Android 版一致。

## 常见问题

| 现象 | 处理 |
| --- | --- |
| 电脑识别不到 iPad | 换支持数据传输的 USB-C 线；iPad 解锁并点「信任」；确认 `Apple Mobile Device Service` 正在运行 |
| Sideloadly 提示无法找到设备/驱动 | 安装 Apple Mobile Device Support 并重启服务（或重启电脑） |
| 打开 App 提示「未受信任的开发者」 | 按步骤 6 信任开发者证书 |
| 打开 App 提示需要开启开发者模式 | 按步骤 7 开启并重启设备 |
| 安装后图标点开秒退/提示证书过期 | 免费签名 7 天过期，重新用 Sideloadly 安装 |
| 扫码导入配置失败 | 确认 iPad 与电脑连接同一 Wi-Fi/局域网，且允许了「本地网络」权限；电脑端配置工具二维码窗口不要关闭 |
