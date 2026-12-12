# hotd0g-tcc

用 **[hotd0g](https://github.com/lostfnm/hotd0g)**（iOS 15.0 – 27.3 沙盒逃逸）做两件事的 iOS App，源码级可编译、可直接在 GitHub Actions 上出 IPA：

1. **权限管理** —— 直接改写 `/private/var/mobile/Library/TCC/TCC.db`，给任意已安装 App 打开/关闭 15 项系统权限（相机、麦克风、相册、定位、通讯录、日历……），不用点系统弹窗。
2. **状态栏图标显隐** —— 把 SpringBoard 的状态栏图标 PNG 缓存换成同尺寸全透明图，实现 Wi-Fi / 信号 / 电池 / 飞行模式等图标的隐藏，可一键还原。

全部逻辑是 hotd0g 那条 `resolveBookmarkData:` 漏洞链的直接应用：伪造 bookmark → `FPSandboxingURLWrapper.scope` → `sandbox_extension_consume()` → 权限落到本进程 → 之后普通 `open()/write()` 就能读写 `/private/var/mobile/Library`。

---

## 1. 漏洞原理（为什么能写 TCC.db）

| 环节 | 内容 |
| --- | --- |
| 服务 | `com.apple.siri.VoiceShortcuts.xpc`（siriactionsd） |
| 协议 | `VCVoiceShortcutManagerXPCInterface` |
| 方法 | `-[VCVoiceShortcutManagerAccessWrapper resolveBookmarkData:completion:]` |
| 缺陷 | 少了 `allowFileBookmarksAccess` 校验（同类 `resolveFilePath:workflowID:completion:` 有），且对 `fp:` 标识符的 blob 不做校验 |
| 利用 | bookmark 里 key `0x2070` 的 `fp:/<blob>/<provider>/<domain>/<item>` 可控：`PhotosFileProvider` 用 `../../../../` 相对穿越，`LocalStorage` 用 `fid=<inode>` 精确指向任意 inode |
| 结果 | 回来的是 `FPSandboxingURLWrapper`，`scope` 是沙盒扩展 token；`sandbox_extension_consume()` 后本进程获得该路径读/写权限 |

`Vendor/Hotd0gShim.{h,m}` 是上游 PoC（GPLv3）原样 vendor 进来的，负责连接、伪造 bookmark、解 inode、消费 scope。上游只给了**读**原语（`hd_read`），本工程在 `Sources/HDExtra.m` 里补了同一路径下的**写**原语（`hd_write` / `hd_readall` / `hd_unlink` / `hd_grant_rw` / respring）。

---

## 2. 工程结构

```
project.yml                       xcodegen 工程描述（不手写 pbxproj）
Sources/
  main.m / AppDelegate.{h,m}      legacy AppDelegate 启动
  RootViewController.{h,m}        主界面：目标 App、权限开关、状态栏、操作
  LogViewController.{h,m}         运行日志（shim 的 L() 也接进这条通道）
  HDLog.{h,m}                     全局日志缓冲 + 通知
  HDExtra.{h,m}                   写原语 / 整文件读写 / 双路授权 / respring / App 扫描
  HDTCC.{h,m}                     TCC.db 读写：动态列 INSERT OR REPLACE、离线回写、备份还原
  HDStatusBar.{h,m}               状态栏 PNG 扫描、透明图生成、备份还原、respring
  Info.plist                      无 SceneManifest（走 legacy 窗口）
Vendor/
  Hotd0gShim.{h,m}                上游 hotd0g PoC（GPLv3）
Support/
  Hotd0gTCC.entitlements          TrollStore 变体用的 entitlements
.github/workflows/build.yml       macOS runner：xcodegen → xcodebuild → 组 IPA → ldid
scripts/build-local.sh            macOS 本地一键出包
```

### TCC.db 写入策略

`access` 表的列在不同 iOS 版本上会增减，所以不用固定 SQL：

1. `PRAGMA table_info(access)` 读出真实列集合；
2. 每列按语义填字面量（`auth_value` = `2` 允许 / `0` 拒绝、`auth_reason` = 2、`indirect_object_identifier` = `'UNUSED'`、`client_type` = 0……），未知但有默认值的列填 `NULL`，未知的**必填**列则直接放弃写入并在日志里说明；
3. 能直接打开库 → `INSERT OR REPLACE` + `PRAGMA wal_checkpoint(TRUNCATE)`；
4. 打不开（典型是被 TCC 自身保护）→ **离线模式**：整文件读到 App 容器 → 在副本上改 → 删掉 `-wal/-shm` → 整文件写回。

每次写入前自动把原库备份到 `Documents/HDTCCBackups/tcc-<时间戳>.db`。

### 状态栏隐藏策略

- 目标目录：`/private/var/mobile/Library/Caches/com.apple.UIStatusBar`、`…/com.apple.springboard`（递归 4 层）；
- 按文件名关键字匹配：`wifi cellular signal airplane bluetooth battery location alarm orientationlock rotationlock`；
- 读 PNG 的 IHDR 拿真实像素尺寸（`@2x/@3x` 各自正确），用 CoreGraphics 生成**同尺寸全透明 PNG** 覆盖；
- 原图先备份到 `Documents/StatusBarBackup/`，并写 `map.plist`，可一键还原；
- 应用 / 还原后自动 `killall -9 SpringBoard`（`posix_spawn` 走 `/usr/bin/killall`，失败则 `sysctl` 找 pid 再 `kill`）。

---

## 3. 编译

### 3.1 GitHub Actions（推荐）

把整个目录推到一个仓库，Actions 会自动跑 `build-ipa`：

```bash
git init && git add -A && git commit -m "hotd0g tcc"
git branch -M main
git remote add origin https://github.com/<你的账号>/hotd0g-tcc.git
git push -u origin main
```

跑完在 **Actions → build-ipa → Artifacts** 里拿：

- `Hotd0gTCC-ipa` → `Hotd0gTCC-unsigned.ipa`（自签用）、`Hotd0gTCC-trollstore.ipa`（已带 entitlements 的 ldid 签名）
- `build-log` → 完整 `xcodebuild.log`

流程：`brew install xcodegen` → `xcodegen generate` → `xcodebuild -target Hotd0gTCC -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO ARCHS=arm64` → 组 `Payload/` 打包 → ldid 签名出 TrollStore 变体。想改 bundle id 就改 `project.yml` 里的 `PRODUCT_BUNDLE_IDENTIFIER`。

### 3.2 本地 macOS

```bash
brew install xcodegen
./scripts/build-local.sh          # 产物在 out/
```

或者开 Xcode 直接跑：`xcodegen generate && open Hotd0gTCC.xcodeproj`，签名选自己的开发者证书即可（普通 sideload 也能跑，只是 `no-container`/`platform-application` 这类 entitlements 需要 TrollStore 或自签工具保留）。

---

## 4. 使用

1. 用 **TrollStore** 装 `Hotd0gTCC-trollstore.ipa`（或 TrollStore 里直接装 unsigned 那个），需要 TrollStore 的 fakesign 才有 `platform-application` 等 entitlements；
2. 打开 App，等顶部出现 `设备 … / iOS … / TCC.db 可写：…`；
3. **权限管理**：点「App」→ 选目标 App（或右上角手动输入 Bundle ID）→ 打开/关闭权限开关 → 点「应用权限」→ 自动写库 + 提示；
4. **状态栏**：点「状态栏图标」→ 勾选要隐藏的项 → 点「隐藏选中的状态栏图标」→ 自动 respring；点「还原全部状态栏图标」恢复；
5. 任何一步的细节都在「日志」里，日志页右上角可导出。

> 权限写入后必须重启 SpringBoard（App 里点「重启 SpringBoard」），否则 tccd 用的还是内存里的旧决策。

---

## 5. 边界与已知限制

- **系统版本**：漏洞窗口是 iOS 15.0 – 27.3(RC)，超出范围 `hd_connect()` 会失败，App 里会显示「TCC.db 可写：否」，写操作全部走离线回写或直接失败；
- **TCC.db 可能整库被保护**：这时靠离线回写；如果连读都读不到，`hd_fid_grant` 的 inode 自举可能在某层被拦，日志会打印具体 `errno`；
- **状态栏图标路径随版本变化**：目录/文件名换了就扫不到，日志里「命中 0 个图标」即为此情况，改 `HDStatusBar.m` 里的关键字即可；
- **不要频繁整库回写**：离线模式是「读整库 → 改 → 覆盖」，与 tccd 并发写有风险，所以每次写前都备份，写后立刻 respring 让 tccd 重读；拷贝时会连 `TCC.db-wal` 一起搬进容器副本，让 sqlite 先把已提交的 WAL 帧重放再改，回写前 checkpoint 成单文件，尽量减少丢事务；
- **tccd 有内存缓存**：`killall SpringBoard` 能成功是因为 SpringBoard 和 App 同为 `mobile` uid；`tccd` 是 `root`/`_tccd`，从 App 里杀不掉。所以写完 TCC 后 respring，个别 App 仍按旧决策就重启一次设备再验；
- **App 自身沙盒**：备份/日志写在 App 自己的 Documents 里，卸载即丢；
- 仅用于自己的设备与授权的测试环境。

## 6. 许可

`Vendor/Hotd0gShim.{h,m}` 来自 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g)，GPLv3；本工程整体同样以 **GPLv3** 发布，见 `LICENSE`。
