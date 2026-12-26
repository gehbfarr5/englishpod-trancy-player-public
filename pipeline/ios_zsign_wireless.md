# EnglishPod Mac 端 zsign + devicectl 自动化签名、无线升级与换证恢复手册

本工具（`pipeline/ios_zsign_wireless.py`）沉淀了 2026-12-21 在 iPhone 17（iOS 27.2.1）上实测通过的 `zsign + devicectl` 原位覆盖升级流程，同时保留原有标准 Xcode 预检入口 `pipeline/ios_wireless.py`。

## 安全与约束

- 绝不通过命令行参数传递证书口令（仅支持 `--password-fd`、macOS 钥匙串条目 `--password-keychain-service`、`EP_P12_PASSWORD` 环境变量或交互式隐藏输入）。
- 解密后的私钥仅通过匿名管道 `/dev/fd/0` 传给 `zsign`，绝不写入磁盘或暴露在进程参数中。
- 默认只读，绝不卸载应用、绝不清空数据、绝不自动重试失败的安装；日志自动脱敏设备标识、Team、完整 App ID 与同步凭据。

## 一、日常构建、本地签名与 Wi-Fi 原位升级

### 1. 本地签名 + ZIP 权限修复 + Apple 严格验签

基于已有未签名 IPA 签名（也可加 `--build` 自动执行 `flutter build ios --release --no-codesign`）：

```sh
python3 -B pipeline/ios_zsign_wireless.py sign \
  --unsigned-ipa outputs/EnglishPod-1.0.45-b46-unsigned.ipa \
  --p12 "$EP_SIGNING_DIR/signing.p12" \
  --profile "$EP_SIGNING_DIR/profile.mobileprovision" \
  --output "$HOME/Library/Application Support/EnglishPod/LocalVerification/EnglishPod-1.0.45-b46-signed.ipa"
```

该步骤自动完成：
1. 内存解析 `.p12` 并核对私钥/证书配对、有效期、`CODE_SIGNING` EKU 与描述文件授权；
2. 校验证书描述文件 CMS 签名链（Apple 系统根证书）；
3. 调用 `zsign` 本地签名，再按未签名源包还原全部 ZIP Unix 执行权限位并逐字节校验；
4. 解包验证主程序 `arm64` + 执行位、`Runner.app` 及 3 个 Framework 的 `codesign --verify --deep --strict`、XML/DER 权限签名槽非零以及非签名资源 0 变更；如传入 `--baseline-ipa` 还会核对旧版 Designated Requirement。

### 2. Wi-Fi 真机只读预检

```sh
python3 -B pipeline/ios_zsign_wireless.py check \
  --ipa "$HOME/Library/Application Support/EnglishPod/LocalVerification/EnglishPod-1.0.43-b44-signed.ipa"
```

输出结果分为四级：
- `IN_PLACE_STANDARD`：描述文件覆盖原 Bundle ID 且与现装身份一致，可直接原位升级。
- `IN_PLACE_EXPLICIT_EXCEPTION`：商家显式描述文件 App ID 后缀与原 Bundle ID 不同，但完整 `application-identifier`、Team、钥匙串组、应用组及全部权限与机上现装原版完全一致；需显式传入 `--allow-explicit-appid-exception` 才允许升级。
- `BLOCKED_PREREQUISITE`：签名身份兼容，但前置条件未满足（例如目标版本/构建号未高于机上现装版本、描述文件过期或未包含当前设备等），拒绝安装。
- `CERT_ROTATION_REQUIRED`：发生换证/换 Team/换 App ID/钥匙串组变更等跨身份变化，强制 `BLOCKED` 禁止原位覆盖，引导执行下方换证恢复流程。

### 3. 单次 Wi-Fi 原位覆盖安装与自动回读

```sh
python3 -B pipeline/ios_zsign_wireless.py upgrade \
  --ipa "$HOME/Library/Application Support/EnglishPod/LocalVerification/EnglishPod-1.0.43-b44-signed.ipa" \
  --allow-explicit-appid-exception
```

流程保障：
1. 若设备存在本地学习进度，安装前自动在 `~/Library/Application Support/EnglishPod/ProgressBackups/` 生成 `0600` 脱敏备份；
2. 仅发起 **1 次** `xcrun devicectl device install app`；若失败立即停止并回读确认原版与偏好完好；
3. 成功后通过 `devicectl` + `libimobiledevice` 双重回读版本号、构建号、完整签名身份与全部权限，并比对安装前后偏好文件哈希；
4. 检查锁屏状态（`lockState`）：已解锁则自动启动并验证存活，锁屏则提示解锁后手动核验。

---

## 二、未来更换证书时的兼容性检查与进度无损恢复方案

当未来商家续签或更换 Apple 证书/描述文件时，先运行 `check` 命令分诊：

### 场景 A：同身份续签（Team 与完整 `application-identifier` 不变）
`check` 输出 `IN_PLACE_STANDARD` 或 `IN_PLACE_EXPLICIT_EXCEPTION`。直接按日常流程 `sign` + `upgrade` 原位覆盖即可，应用容器与同步状态零损耗。

### 场景 B：跨身份换证（`check` 输出 `CERT_ROTATION_REQUIRED`）
iOS（Apple TN2319）禁止 `TeamIdentifier` 或完整 `application-identifier` 不同的新包原位覆盖旧包。按以下受控步骤零丢失迁移：

1. **备份与核对未上传变更（卸载旧版前必须执行）**
   - 运行 `python3 -B pipeline/ios_zsign_wireless.py backup-progress`；
   - 脚本仅提取学习进度与外观键（`flutter.ep_study_progress_v1`、`flutter.ep_last_lesson_id`、`flutter.user_theme_preference`），绝不落盘同步密钥与配对票据，写入 `0600` 私有备份并自动回读校验；
   - 同时确认输出中的 `sync` 状态：若已加入同步组，尽量在旧版前台同步至 `dirty_lessons=0` 且 `dirty_last_opened=False`。
2. **人工替换证书版本**
   - 用新证书通过 `sign` 签出新 IPA（须为 `1.0.42+`，已包含首次配对不以空进度覆盖远端进度的修复）；
   - 由机主手动卸载旧证书版，并通过 `devicectl` 安装新证书版。
3. **无损恢复学习进度（二选一，均经过验证）**
   - **方式 1（已加入多端同步组，推荐）**：直接打开新装的 EnglishPod，在 Progress Sync 页面输入另一台设备（如鸿蒙端）的配对码，系统会自动拉取远端全部学习进度且不覆盖历史记录。
   - **方式 2（离线本地恢复，不依赖远端同步组）**：确保新装的 EnglishPod **未在前台运行**（已上滑关闭或刚装完尚未启动），运行：
     ```sh
     python3 -B pipeline/ios_zsign_wireless.py restore-progress \
       --backup "$HOME/Library/Application Support/EnglishPod/ProgressBackups/<备份文件>.plist"
     ```
     脚本会检查应用未运行、确认不误覆盖已有新进度，将学习进度键合并写回 `Library/Preferences/com.jin.englishpod.trancyplayer.plist` 并立即回读校验。完成后启动应用即可看到恢复后的学习进度。
