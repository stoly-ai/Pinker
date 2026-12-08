# Pinker（PixelPet）功能改动说明 — Agent 交接文档

本文档汇总了在 `PixelPet-v0.4.0-m3-handoff` 基线之上完成的全部功能新增、Bug 修复、UI 升级与打包产出，便于其他 Agent 快速理解架构边界、文件改动与后续开发注意事项。

---

## 1. 仓库与分支状态

- **工作目录**：`/Users/fx/Desktop/像素宠物/PixelPet-v0.4.0-m3-handoff/PixelPet`
- **当前分支**：`feat/plugin-screen-translate`（从 `develop` 切出；**当前改动在工作区尚未 `git commit`**）
- **改动规模**：修改已有文件 **11 个**（`+1008 / -48`），新增源码与测试文件 **20 个**
- **架构约束遵守**：
  - 未修改已冻结的 `Sources/SharedProtocols/`
  - 未修改 `PixelPet.xcodeproj`（工程启用 `PBXFileSystemSynchronizedRootGroup`，新增 `.swift` 文件自动纳入编译目标）
- **构建状态**：已通过 Xcode（Swift 6.0 / macOS 14.0+ / `arm64`）`build-for-testing` 与 `Release` 构建验证，零编译错误。

---

## 2. 核心功能与改动总览

### 2.1 插件系统底座（`Sources/Plugins/Core/`）
为宿主应用建立进程内 Swift 原生插件框架，解耦插件逻辑与宿主 UI / 状态机：
- **协议与元数据（`PluginProtocol.swift`）**：定义 `PixelPetPlugin`、`PluginManifest`、`PluginPermission`（`.screenRecording` / `.accessibility`，含授权检测与系统设置跳转）以及 `PluginHotkey`（含默认 `.optionS`）。
- **全局热键中心（`GlobalHotKeyCenter.swift`）**：基于 Carbon `RegisterEventHotKey` 实现 `CarbonHotKeyCenter`（遵循 `HotKeyRegistering` 协议便于单测 Mock），**无需辅助功能权限**即可注册全局快捷键。
- **宿主桥接上下文（`PluginHostContext.swift`）**：通过 `PluginHostHooks` 向插件暴露最小必要能力——弹出/更新插件气泡、展示划词快捷问题面板、设置桌宠忙碌/失败态、挂载文件拖入回调、无痕流式调用云端模型（`streamLLM`，**不经过 `MemoryCapture`，不污染记忆本**）以及命名空间 `UserDefaults` 读写。
- **插件管理器（`PluginManager.swift`）**：`@MainActor @Observable`，负责插件注册、启停状态持久化、自定义快捷键持久化与跨插件快捷键冲突检测；隐身模式（`focusHidden`）或系统暂停（`systemPaused`）时自动屏蔽触发。
- **管理入口**：
  - 在「记忆本与设置」窗口左侧新增 **「插件」** 分栏（`PluginsSettingsView.swift`），支持插件开关、快捷键录制与恢复默认、权限检测与跳转、以及「立即体验」。
  - 在顶部 `MenuBarExtra` 中动态展示已启用插件的快捷触发菜单项。

### 2.2 三个内置插件

1. **划区英译中（`Sources/Plugins/ScreenTranslate/`）**
   - **默认快捷键**：`⌥S`（可在插件设置页自定义或恢复默认）
   - **所需权限**：屏幕录制（`NSScreenCaptureUsageDescription`）
   - **数据流**：全局热键 / 菜单触发 → 多屏半透明框选遮罩（`ScreenSelectionOverlayController`，支持 Retina 缩放、`Esc`/右键取消）→ `ScreenCaptureKit`（`SCScreenshotManager`，自动排除自身进程窗口）区域截屏 → Apple `Vision` 本地离线 OCR（`VNRecognizeTextRequest` + `OCRTextNormalizer` 英文断词换行合并）→ 复用当前云端模型无痕流式英译中（`LLMTranslationService`，纯准确简体中文译文，无角色扮演口吻）→ 实时输出到头顶 `BubbleHUDPanel`（支持「复制」「原文/收起」及继续追问）。

2. **划词问 Pinker（`Sources/Plugins/AskPinker/`）**
   - **触发方式**：全局鼠标划词 / 双击选词自动触发（亦可从菜单栏手动触发，无选区时回退读取剪贴板）
   - **所需权限**：辅助功能（`AXUIElement` 读取 `kAXSelectedTextAttribute`，不污染剪贴板）
   - **交互流**：松手后在鼠标下方淡出不抢焦点的毛玻璃胶囊 **`✨ 问问 Pinker`**（`AskPinkerPillPanel`）→ 点击后打开 Pinker 头顶气泡，顶部展示划选引用卡片（可展开原文），输入框上方横向等宽排列 **3 个固定快捷按钮**：**「翻译」「解释」「扩展」**（`QuickPromptGenerator`），下方自动聚焦输入框支持自由提问 → 点击按钮或回车后流式回答。

3. **Pinker 暂存架 / Drop Shelf（`Sources/Plugins/DropShelf/`）**
   - **默认快捷键**：`⌥D`（或直接拖放文件到角色身上自动唤起）
   - **所需权限**：零额外权限
   - **功能**：在 `PetOverlayPanel` 注册 `.fileURL` 拖入支持，文件拖到角色身上即可存入 `DropShelfStore`（仅存 `URL` 引用、去重、不占硬盘、支持检测原文件是否失效），自动弹出毛玻璃浮窗 `DropShelfPanel`，支持单项拖出、**「全部拖出」**到微信/邮件/Finder、定位原文件与一键清空。

### 2.3 Bug 修复：桌宠四周透明空白区域遮挡底层点击
- **根因**：`PetOverlayPanel` 使用 `CALayer` 渲染且 `ignoresMouseEvents` 长期为 `false`，WindowServer 将整个透明矩形窗口视为命中区域；`PetPointerView.hitTest(_:)` 返回 `nil` 时点击被吞掉而无法穿透到底层窗口。
- **方案**：
  - `PixelSpriteLayerView.swift`：新增按帧缓存的单通道 `AlphaMask`（`[UInt8]`，O(1) 内存查表替代每次新建 `CGContext` 裁图），并在切帧完成时回调 `onFrameDisplayed`。
  - `PetOverlayPanel.swift`：改为窗口级动态 `ignoresMouseEvents` 穿透（默认 `true`），通过 **四重触发** 同步状态：① 全局/本地 `mouseMoved`（及 `leftMouseDragged` 以支持文件拖入）监听；② 窗口位移与切帧回调；③ 120ms 低频轻量兜底心跳；④ `mouseDown` ~ `mouseUp`/`cancelGesture` 期间的**手势保护锁**（防止拖拽/摸头中途脱手）。在 `XCTest` 环境下自动禁用全局监听与心跳。

### 2.4 聊天气泡 UI 升级（`BubbleHUDPanel.swift`）
- 升级为 **苹果液态玻璃风格**：宽度收窄至 `254pt`、圆角 `22pt`、开启悬浮阴影并叠加自适应深/浅色模式的高光细描边（`GlassBorderView`）。
- 新增组件：
  - 顶部插件栏 + 迷你玻璃按钮 `GlassMiniPillButton`（原文/收起、复制/已复制）
  - 划选引用卡片（带左侧强调色竖条）
  - 横向三枚玻璃胶囊快捷按钮 `GlassActionChip`（带 SF Symbol 图标与悬停/按压态）
  - 胶囊化输入框与占位提示文案

### 2.5 应用与角色展示名称更新为 Pinker
- 将用户可见的角色默认名、引导页文案、气泡输入标签、设置页按钮及菜单栏无障碍标签统一更新为 **Pinker**。
- **兼容策略**：保留底层 Bundle ID、本地记忆目录（`~/Library/Application Support/PixelPet/`）与系统钥匙串（Keychain）条目路径不变，确保老用户的 API Key 与记忆本数据零丢失。

---

## 3. 新增文件清单（20 个）

| 路径 | 职责说明 |
| :--- | :--- |
| `Sources/Plugins/Core/PluginProtocol.swift` | 插件协议 `PixelPetPlugin`、`PluginManifest`、`PluginPermission`、`PluginHotkey` |
| `Sources/Plugins/Core/GlobalHotKeyCenter.swift` | 基于 Carbon 的全局热键注册中心 `CarbonHotKeyCenter` 及 `HotKeyRegistering` 协议 |
| `Sources/Plugins/Core/PluginHostContext.swift` | 宿主受控桥接上下文 `PluginHostContext` 与 `PluginHostHooks` |
| `Sources/Plugins/Core/PluginManager.swift` | 插件注册、启停与热键持久化、冲突检测、触发分发 |
| `Sources/Plugins/ScreenTranslate/ScreenSelectionOverlay.swift` | 多屏全屏半透明框选遮罩与 Retina 坐标转换 |
| `Sources/Plugins/ScreenTranslate/ScreenCaptureOCR.swift` | `ScreenCaptureKit` 截屏、`Vision` 本地 OCR 与 `OCRTextNormalizer` |
| `Sources/Plugins/ScreenTranslate/TranslationService.swift` | 英译中 System Prompt 构造与流式翻译服务 `LLMTranslationService` |
| `Sources/Plugins/ScreenTranslate/ScreenTranslatePlugin.swift` | 划区英译中插件主体（默认 `⌥S`） |
| `Sources/Plugins/AskPinker/QuickPromptGenerator.swift` | 固定 3 个快捷问题（「翻译」「解释」「扩展」）与回答 Prompt 构造 |
| `Sources/Plugins/AskPinker/SelectionTextMonitor.swift` | 基于 Accessibility 的全局划词监听器 `AccessibilitySelectionMonitor` |
| `Sources/Plugins/AskPinker/AskPinkerPillPanel.swift` | 划词后在鼠标下方弹出的毛玻璃胶囊「✨ 问问 Pinker」 |
| `Sources/Plugins/AskPinker/AskPinkerPlugin.swift` | 划词问 Pinker 插件主体与流式回答编排 |
| `Sources/Plugins/DropShelf/DropShelfStore.swift` | 暂存架文件引用数据模型 `DropShelfStore` / `ShelfItem` |
| `Sources/Plugins/DropShelf/DropShelfPanel.swift` | 毛玻璃暂存架抽屉浮窗，支持单项/全部拖出、定位、清空 |
| `Sources/Plugins/DropShelf/DropShelfPlugin.swift` | Pinker 暂存架插件主体（默认 `⌥D` + 角色拖入） |
| `Sources/UI/Management/PluginsSettingsView.swift` | 「记忆本与设置 → 插件」页面（开关、录键、权限检测、立即体验） |
| `Tests/PluginSystemTests.swift` | 插件注册、启停持久化、热键冲突检测、隐身/暂停拦截单测 |
| `Tests/ScreenTranslatePluginTests.swift` | OCR 断词合并、Prompt 校验、选区→OCR→流式译文全链路及异常单测 |
| `Tests/PetMousePassthroughTests.swift` | 透明空白穿透、角色本体捕获、拖拽手势锁保护单测 |
| `Tests/AskPinkerAndDropShelfTests.swift` | 固定三按钮、划词流式回答、暂存架增删查验及气泡快捷点击单测 |

---

## 4. 修改的已有文件清单（11 个）

| 文件路径 | 主要改动 |
| :--- | :--- |
| `Config/Info.plist` | 新增 `NSScreenCaptureUsageDescription` 屏幕录制权限中文说明 |
| `Sources/App/AppContainer.swift` | 新增 `streamStatelessLLM(_:)`，供插件无痕调用当前云端模型（不触发记忆捕捉） |
| `Sources/App/ChatExperience.swift` | 初始化 `PluginManager` 并注册 3 个内置插件；组装 `PluginHostHooks` 接通气泡、快捷问题、文件拖入与无痕模型调用；向管理窗口注入 `pluginManager` |
| `Sources/App/PetDesktopController.swift` | 默认 `petName` 由「后藤一里」改为 `"Pinker"`，内置皮肤安装时固定显示 `"Pinker"` |
| `Sources/App/PixelPetApp.swift` | 顶部菜单栏增加已启用插件快捷入口列表；无障碍标签改为 `"Pinker"` |
| `Sources/UI/Management/ManagementWindowController.swift` | `ManagementSection` 新增 `.plugins`（「插件」）分栏并接入 `PluginsSettingsView` |
| `Sources/UI/Management/SettingsView.swift` | 默认角色名与恢复默认角色按钮文案更新为 `Pinker` |
| `Sources/UI/Management/KeyOnboardingSheet.swift` | 首次引导页文案更新为 `Pinker` |
| `Sources/UI/Overlay/BubbleHUDPanel.swift` | 升级液态玻璃 UI（254pt 宽）、新增插件流式输出模式、划词引用预览、横向「翻译/解释/扩展」玻璃胶囊按钮与复制/原文切换 |
| `Sources/UI/Overlay/PetOverlayPanel.swift` | 实现像素级动态 `ignoresMouseEvents` 穿透与手势保护锁；注册 `.fileURL` 拖入并暴露 `onFilesDropped` |
| `Sources/UI/Overlay/PixelSpriteLayerView.swift` | 新增帧级 `AlphaMask` 缓存优化 `isOpaquePixel(at:)` 性能；新增 `onFrameDisplayed` 回调 |

---

## 5. 发布与演示产物（仓库外 `Release/` 目录）

位于 `/Users/fx/Desktop/像素宠物/PixelPet-v0.4.0-m3-handoff/Release/`（不进入 Git 源码仓库）：
- `Pinker-macOS-AppleSilicon.zip` / `Pinker-DMG-Contents/`：Apple Silicon (`arm64`) Release 独立版 `Pinker.app`（`ENABLE_DEBUG_DYLIB=NO`、Ad-hoc 签名、内嵌新 `AppIcon.icns`、无 `.xctest`、不含任何个人 API Key 或记忆数据）及 `Applications` 软链。
- `Pinker-AppIcon-1024.png`：1024×1024 樱花粉玻璃圆角角色头部图标。
- `给朋友的使用说明.txt`：未公证应用首次放行、API Key 配置与三大插件使用说明。
- `Pinker-Keynote.html`：单文件自包含 10 页白色极简发布会风格 HTML 演示文稿（支持左右半屏点击翻页、键盘翻页与 `F` 全屏）。

---

## 6. 编译与测试命令

在 `PixelPet/` 目录下执行：

```bash
# 全量编译 + 运行单元测试（含原有 236 项 + 新增 4 个测试文件）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project PixelPet.xcodeproj \
  -scheme PixelPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build test
```

> **受限沙盒环境构建提示**：如果在受限沙盒内执行 `xcodebuild build`，需加参数 `CFFIXED_USER_HOME="$HOME"`、`-IDEPackageSupportDisableManifestSandbox=YES`、`OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox'`。

---

## 7. 给下游 Agent 的注意事项

1. **尚未提交 Git**：当前所有改动保留在 `feat/plugin-screen-translate` 分支的工作区，合并或继续开发前请先确认是否需要先做一次提交。
2. **严守冻结边界**：`Sources/SharedProtocols/` 保持未改动；后续新增插件只需在 `Sources/Plugins/<PluginName>/` 下实现 `PixelPetPlugin` 并在 `ChatExperience.init` 注册即可。
3. **不要随意改动存储路径**：展示名已改为 Pinker，但底层 `Application Support/PixelPet` 与 Keychain service 名称未改，避免升级时导致用户原有记忆和 API Key 失效。
4. **权限提示**：`ScreenTranslatePlugin` 依赖屏幕录制权限，`AskPinkerPlugin` 依赖辅助功能权限，`DropShelfPlugin` 与 `CarbonHotKeyCenter` 均零额外权限。
