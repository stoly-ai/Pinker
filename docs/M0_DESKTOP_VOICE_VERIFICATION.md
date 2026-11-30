# PixelPet M0 桌面与语音实机验证

验证日期 2026-11-28。环境为 Apple Silicon、macOS 27.2.1（26B131）、Xcode 27.2（27B52）、Swift 6.4.2。使用本机非沙盒 Debug 构建，分支为 `feat/t02-t03-m0-desktop-voice-poc`，基线为 `develop` 的 `0b6d822`。

## 已在本机自动实测项

```sh
xcodebuild -project PixelPet.xcodeproj -scheme PixelPet -destination 'platform=macOS,arch=arm64' -derivedDataPath DerivedData -clonedSourcePackagesDirPath DerivedData/SourcePackages build test -quiet
```

命令退出码为 0。测试结果包记录 13 项通过、0 项失败、0 项跳过，其中 M0 相关测试 12 项，原有 GRDB 冒烟测试 1 项。常规构建与单测无需处理系统授权弹窗。

| 验证项 | 本机结果 |
| --- | --- |
| 悬浮窗与 Space 配置 | `.accessory` 策略下，128×128 pt 透明无边框悬浮窗可显示，保持非 key，PixelPet 未成为活动应用。单测校验浮动层级、`.canJoinAllSpaces` 和 `.fullScreenAuxiliary`。配置通过，跨全屏空间实际显示待肉眼确认。 |
| 输入面板 | 运行中 HUD 成为 key，原生输入视图成为第一响应者。系统前台应用始终保持原应用，PixelPet 收到 0 次 AppKit 激活通知。HUD 持有键盘焦点时 `NSApplication.isActive` 暂为 true，关闭后转回 false。单测验证接受第一下点击、Return 提交、Esc 清空而不提交。真实中文输入法候选和键盘焦点归还留给手测。 |
| `sharingType` | `.readOnly → .none` 生效。同一窗口设为 `.none` 后直接写回 `.readOnly`，读取仍为 `.none`。PoC 检查回读值，必要时以同位置、同可见状态的新窗口恢复，通过回归测试。截图与录屏内容尚未肉眼对照。 |
| Carbon 快捷键 | 真实注册、注销并重新注册 `⌃⌥Space` 和 `⌃⌥K` 均成功。同进程重复注册两组组合键均返回 `eventHotKeyExistsErr`（-9878）。预占第二组快捷键时，注册失败会释放第一组。注入 Carbon Pressed 和 Released 事件验证了重复按下过滤、无配对释放过滤、外部签名忽略及按键状态隔离。实体键盘长按和是否向前台应用漏键待手测。 |
| 本地签名 | 钥匙串只读查询得到 0 张同名证书、0 个有效签名身份。现有 Debug App 为 ad-hoc 签名，严格签名校验通过，Xcode 在此签名模式下关闭 Hardened Runtime。签名脚本通过 Bash 语法检查，源 Info.plist 与 entitlements 通过 plist 校验。菜单栏标记、麦克风与语音识别用途说明、音频输入 entitlement 均存在，工程关闭 App 沙盒。脚本中构建阶段使用固定 bundle ID 和证书约束签名要求。跨构建 TCC 保留仍待批准后实测。 |

### 中文离线语音

| 路径 | 实测状态 | 转写结果 |
| --- | --- | --- |
| macOS 26+ `SpeechAnalyzer` / `SpeechTranscriber` | 硬件可用，匹配 `zh_CN`，`AssetInventory` 返回 `.supported`，模型尚未安装。本地文件转写使用原生模块，麦克风权限与旧版语音授权均未决定。 | 未开始转写，无准确率、首字或总耗时。 |
| macOS 14–15 回退 `SFSpeechRecognizer(locale: "zh-CN")` | 在本机 27.2.1 实测 `isAvailable = true`、`supportsOnDeviceRecognition = true`、语音授权未决定。旧 API 的这两个标志不足以确认中文听写资源已安装，实际资源可用性要由授权后的强制离线任务验证。 | 未开始转写，无准确率、首字或总耗时。尚未在 macOS 14 或 15 实机复测。 |

单独验证了 `say` 可用本机普通话音色 Tingting 生成合成句「你好，今天的天气很好。」。AIFF 为单声道、22,050 Hz、2.711 秒，测后已删除。具备离线条件时，探针才生成暂存音频并转写。计时从开始识别起算，首字取首条有内容的结果，完成时间取最终结果。字符准确率以去空白、去标点后的编辑距离计算。当前证据仅覆盖音频生成和两条识别路径的可用性检查。 [Apple 语音授权说明](https://developer.apple.com/documentation/Speech/asking-permission-to-use-speech-recognition) · [Apple 模型资源说明](https://developer.apple.com/documentation/speech/assetinventory)

PR #4 复审补测了 7 个用例。测试音合成限 10 秒，超时或取消时先请求子进程退出，250 毫秒后仍在运行则强制终止。等子进程退出后再清理临时目录，下一次检查可以重试。原生转写限 15 秒，分析成功收尾且结果流正常结束才输出准确率。替身验证了已经收到最终片段时的超时和取消，也覆盖了子进程失败及原生识别正常结束和报错。 [Swift Subprocess 清理顺序参考](https://github.com/swiftlang/swift-subprocess/blob/main/README.md)

### Core Audio 进程查询

在非沙盒 App 读取 `kAudioHardwarePropertyProcessObjectList`，用 PID 仅在内存中匹配本进程，同时读取 Bundle ID 是否存在、是否进行 I/O、是否活跃输出。用本进程低音量播放系统测试音做正对照。

| 采样阶段 | 进程对象数 | 活跃输出 | 活跃 I/O | 本进程输出 |
| --- | ---: | ---: | ---: | --- |
| 播放前 | 42 | 0 | 0 | 否 |
| 播放中 | 42 | 1 | 1 | 是 |
| 停止后 | 42 | 0 | 0 | 否 |

三次采样均有 39 个对象带非空 Bundle ID，PID 与 I/O 状态读取失败数均为 0。输出状态与受控测试音完全吻合，样本仅覆盖这次播放及停止。查询成功，代码只使用 Core Audio 属性读取，未创建音频捕获或请求录制权限。探针前后的系统日志窗口里有 5 条音频或屏幕录制权限服务记录，0 条提到 PixelPet。实测没有查到归因于 PixelPet 的权限请求，系统弹窗是否出现仍缺桌面观察。报告只记录聚合数量和本进程的布尔值。 [Apple Core Audio 进程属性](https://developer.apple.com/documentation/coreaudio/audiohardwareprocess)

## 发现的坑与 V1 建议

- **桌面与录屏**。保留 `.nonactivatingPanel`、普通桌面浮动层和 Space 配置。普通桌面与伪全屏作为稳定支持范围，真全屏、台前调度和双屏通过手测后再扩大承诺。苹果把 `.none` 列为旧行为，V1 的录屏或共享避让用菜单里的实际隐藏窗口。 [Apple 非激活面板](https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/nonactivatingpanel) · [Apple 窗口共享类型](https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum)
- **快捷键与开麦**。保留 Carbon 独占注册，设置页显示具体冲突并支持改键。M2b 先停止自身 TTS，再等待首个麦克风缓冲后提示可以说话，短缓存保住已经进来的音频，释放时收尾。这样可避免按键音提前提示，也便于处理蓝牙麦克风启动。M0 仅验证按键边沿，真实开麦和首音节要在 M2b 量测。
- **语音**。macOS 26+ 默认优先原生离线识别。模型缺失时引导用户主动下载，下载期间可继续打字。macOS 14–15 在首次使用时说明并请求语音权限，满足离线条件才以 `requiresOnDeviceRecognition = true` 运行。缺资源或拒权时提供纯文字入口。若以后提供 Apple 云端回退，发送音频前单独征得用户同意。
- **音频感知**。V1 采用 macOS 14.2+ Core Audio 进程查询作为辅助信号，发布前复核权限弹窗。仅在前台媒体规则命中时低频取样，桌宠自身播报时暂停，暂停、静音、后台播放都交由场景规则判断。系统版本不支持、查询失败、出现敏感权限要求或数据不稳定时，降级为应用切换、仅在内存匹配浏览器标题和空闲时长。没有辅助功能授权时只使用应用切换和空闲时长。输出活跃标记表示流在运行，听感本身需要其他证据。

### 开源参考

- **agentpet / openpets**。窗口借鉴 agentpet 的透明边框、浮动层级、跨 Space 与辅助全屏组合。OpenPets 查阅的是安装预览窗口，使用标准带标题栏 `NSWindow`，适用于 PixelPet 后续独立管理界面。 [agentpet 窗口控制器](https://github.com/ntd4996/agentpet/blob/5cfd24d73497dcdd96721b625906494c4a9a88f4/Sources/App/PetWindowController.swift#L223) · [OpenPets 安装预览窗口](https://github.com/alterhq/openpets/blob/6855f9daa95dcdb19fe6caf6b0a28e2e578bb5e0/Sources/OpenPetsMenuBar/OpenPetsInstallPreviewWindow.swift)
- **BetterWispr**。参考 Carbon Pressed 和 Released 回调、签名过滤与注销。录音流程参考其先缓冲直播采样、等待首个麦克风缓冲后才发就绪提示、结束时收完当前缓冲的顺序。 [快捷键实现](https://github.com/opennookorg/betterwispr/blob/097376c980fd34a6f457843fcc6a0b312ebe2627/Sources/BetterWispr/App/GlobalShortcut.swift) · [录音状态和就绪提示](https://github.com/opennookorg/betterwispr/blob/097376c980fd34a6f457843fcc6a0b312ebe2627/Sources/BetterWispr/App/AppModel.swift#L731) · [录音器](https://github.com/opennookorg/betterwispr/blob/097376c980fd34a6f457843fcc6a0b312ebe2627/Sources/BetterWisprCore/Audio/AudioRecorder.swift#L75)
- **Apple / CAAudioHardware**。语音按模型状态决定是否进入文件转写，完成输入后收集最终结果。音频借鉴从系统对象枚举进程对象，再逐个读取进程字段。 [Apple SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) · [CAAudioHardware 进程实现](https://github.com/sbooth/CAAudioHardware/blob/main/Sources/CAAudioHardware/AudioProcess.swift)

## 需用户配合的手测

### 约 1 分钟的桌面与音频检查

1. 在菜单栏打开 **PixelPet → M0 实机验证 → 显示桌宠悬浮窗**。让文本编辑器保持前台，点击或拖动桌宠后继续打字。切到 Safari 或播放器的真全屏，观察悬浮窗。在有台前调度和双屏时，再各试一次。
2. 选择 **开始快捷键验证并检查冲突**。在文本编辑器前台长按 `⌃⌥Space` 两秒再松开，菜单计数应各加 1，编辑器里没有多余字符。按 `⌃⌥K`，切到中文拼音，输入 `nihao` 并选词。组字中的 Return 或 Esc 应由输入法处理。候选确认后的 Return 应提交，清空候选后的 Esc 应关闭。关闭后继续在原编辑器打字。
3. 对比 **试验录屏避让（sharingType）** 开关前后的系统截图及实际录屏工具画面。选 **播放短测试音并检查音频进程**，看菜单是否显示「无 → 有 → 无」，同时观察有无系统音频录制权限弹窗。若弹窗出现，记录现象并按降级方案处理。

### 固定签名和 TCC 保留，需先获用户明确批准

本轮只读检查，未执行 `scripts/codesign-local.sh init`，未修改钥匙串。批准后，每次构建都打开同一路径下的 App：

1. 运行 `scripts/codesign-local.sh init`，再运行第 1 次 `scripts/codesign-local.sh build`。
2. 打开 `DerivedData/SignedBuild/Build/Products/Debug/PixelPet.app`。在「系统设置 → 隐私与安全性 → 辅助功能」手动授权该 App。在 M0 菜单点 **请求麦克风权限（签名手测）** 并选择允许。点击 **查看辅助功能和麦克风权限**，两项都应已授权。
3. 退出 App，运行第 2 次 `scripts/codesign-local.sh build`，重新打开同路径 App。点击 **查看辅助功能和麦克风权限**，核对两项仍已授权，检查两次构建打印的签名要求一致，并观察是否需要重新授权。实际构建时间另计。

### 中文离线转写复测

旧版路径可由用户点击 **请求旧版语音识别权限** 后，再选 **检查中文离线识别**。原生路径需先通过后续的模型下载入口安装 `zh_CN` 资源，再运行相同检查。文件探针无需开启麦克风，任何失败都保留纯文字路径。原生模型未安装与旧版授权未决定属于本轮已经确认的条件，首字、总耗时和准确率留待实际转写。

### 本机复跑

在指定工作区构建 Debug 后，可从同一 App 运行以下探针。窗口探针会短暂显示两扇窗口，音频探针会低音量播放短测试音。

> 历史记录：下列 `--m0-*` 调试入口已从正式 App 移除，不再用于日常构建。

```sh
probe=DerivedData/Build/Products/Debug/PixelPet.app/Contents/MacOS/PixelPet
"$probe" --m0-window
"$probe" --m0-speech
"$probe" --m0-audio
```

临时测试音已清理。统一日志只读查询通过管道汇总，未保存原始日志。Xcode 常规构建产物和测试结果留在已忽略的 `DerivedData/`。
