# PixelPet（暂定名）— macOS 开源 AI 像素桌宠 V1.1 产品需求与技术架构方案

> **版本**：V1.1（吸收架构审核意见、用户交互拍板与 GitHub 开源选型后的定稿版）  
> **目标平台**：macOS 14+（Apple Silicon 优先，兼容 Intel；**非沙盒应用，不上架 Mac App Store**）  
> **技术栈**：纯原生 Swift + SwiftUI + AppKit + `CALayer` 像素帧渲染 + `GRDB.swift`  
> **产品定位**：开源、非商业化、纯本地优先、低频更新的轻量 Demo 级 AI 像素伴侣与桌面小工具箱  

---

## 1. 产品定位、开源底线与版本边界

### 1.1 核心价值三角
1. **AI 记忆陪伴（情绪价值）**：按全局快捷键随时语音或文字聊天；记住用户说过的每一句话，当天对话即可实时回忆，空闲时将想法、规划与生活片段沉淀为可读的本地长期记忆。
2. **游戏感互动、侧边偷看与情境伴随（活人感）**：砍掉饱腹度/生病/等级等数值养成；点击桌宠直接互动，工作/看视频/听歌时切换伴随状态，闲置时触发随机生活态；嫌挡视野时拖到屏幕边缘，它会躲进侧边并**偶尔探出头或两只小手观察用户**。
3. **确定性轻量工具箱**：用自然语言或语音顺手完成整理桌面、记笔记、窗口分屏，强制安全边界与可撤销设计。

### 1.2 开源产品铁律（精确口径）
- **1 个 Key 开箱即用**：用户只需填入 **1 个大模型对话 API Key**（或免 Key 直连本地 Ollama）即可跑通全套核心功能——这 1 个 Key 仅用于大模型对话；语音识别与语音播报默认全走 macOS 本机免费能力，中文检索默认走本地 SQLite 全文索引（无需单独配置 Embedding 接口，DeepSeek 等无 Embedding 服务的模型也能完整使用）。
- **零权限、零 Key 冷启动**：首次打开不弹权限墙、不逼用户填 Key，桌宠立刻出现在桌面并可点击互动与拖边躲藏；仅在首次聊天时引导配模型，仅在首次触发对应功能时按需申请系统权限。
- **数据完全本地透明可控**：明文记忆以人类可读的 Markdown / JSONL 存储，默认脱离 iCloud 防止索引损坏与无意识云上传，零遥测；SQLite 仅为可随时删除重建的本地索引缓存。

### 1.3 版本路线图与 V1 瘦身红线

| 阶段 | 核心交付 | 本期明确不做 |
| :--- | :--- | :--- |
| **V1（精简闭环 Demo）** | 紧凑透明桌宠悬浮窗（点击互动 + 侧边躲藏与探头）、7 组核心动作、兼容开源 Petdex 宠物包、5 级状态仲裁 + 闲置随机态、零截屏情境伴随、快捷键流式语音/文字对话（支持可插拔开源离线语音）、本地 Markdown 记忆 + 双列中文 FTS5 实时检索（含当日原话）+ 可控睡眠整理、记忆本、三大安全工具（按类型整理桌面 / 记信息 / 4 种高频分屏） | 不做数值养成；不做 Windows/Linux；不做逐像素鼠标穿透；不做按月整理桌面与四宫格复杂分屏；不做向量检索；不做内置像素画板与 AI 生成整套动画；不购买 Apple 公证与自动更新 |
| **V2（进阶能力与创作工坊）** | 本地语义向量检索（可选混合 RRF）、内置 32×32/64×64 像素画板、AI 辅助生成单帧造型与换装配色（借鉴开源精灵生成工作流）、按月整理桌面与自定义分屏预设 | — |
| **V3（社区扩展）** | 多角色人格切换、更多社区宠物包生态联动 | — |

### 1.4 借鉴与复用的 GitHub 开源生态

| 能力域 | 参考 / 复用开源项目 | 协议 | 用途说明 |
| :--- | :--- | :---: | :--- |
| **原生状态机与手感** | [LorisYounger/VPet](https://github.com/LorisYounger/VPet) | Apache-2.0（代码） | 借鉴三段式动作（改为可选）与贴边互动思路；**不直接使用其美术资源** |
| **macOS Swift 桌宠与宠物包生态** | [crafter-station/petdex](https://github.com/crafter-station/petdex)、[alterhq/openpets](https://github.com/alterhq/openpets)、[ntd4996/agentpet](https://github.com/ntd4996/agentpet)、[Eyakub/Rallo](https://github.com/Eyakub/Rallo) | MIT | 直接兼容 Petdex 的 `pet.json + spritesheet` 宠物包标准；参考 `openpets` / `agentpet` 的纯 Swift 悬浮窗与切帧渲染 |
| **本地数据库与中文检索** | [groue/GRDB.swift](https://github.com/groue/GRDB.swift)（必选）、[wangfenjin/simple](https://github.com/wangfenjin/simple)（可选增强） | MIT / Dual(MIT, GPLv3) | `GRDB` 负责 SQLite + FTS5 索引；V1 用纯 Swift 双列分词保底，进阶可选 `simple` 获得结巴分词与拼音搜索 |
| **本地 Markdown 记忆架构** | [tigerless-labs/agent-memory](https://github.com/tigerless-labs/agent-memory)、[basicmachines-co/basic-memory](https://github.com/basicmachines-co/basic-memory)、[AgentGameLab/mneme](https://github.com/AgentGameLab/mneme) | MIT 等 | 借鉴 Markdown 真相 + 可重建索引、睡眠整理与中文降级召回设计 |
| **离线语音（进阶可扩展）** | [soniqo/speech-swift](https://github.com/soniqo/speech-swift)、[argmaxinc/argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift)、[k2-fsa/sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)、[opennookorg/betterwispr](https://github.com/opennookorg/betterwispr) | Apache-2.0 / MIT | 预留语音协议层，可一键升级本地 Qwen3-ASR / WhisperKit 与 Qwen3-TTS（`speech-swift` 支持国内镜像）；参考 `betterwispr` 的快捷键按住说话体验 |
| **macOS 窗口分屏实践** | Rectangle（开源窗口管理工具） | MIT | 借鉴多屏坐标换算、「设尺寸→设位置→再设尺寸」与临时关闭 `AXEnhancedUserInterface` |
| **像素角色生成参考（V2/做默认图）** | [Win-Hao/hatch-pet-claude](https://github.com/Win-Hao/hatch-pet-claude)、[GAlbanese09/spritebrew](https://github.com/GAlbanese09/spritebrew) | 开源 | 辅助生成符合宠物包格式的原创像素精灵图 |

---

## 2. 系统总体架构

```mermaid
flowchart TD
    subgraph UI["多窗口隔离层（AppKit + SwiftUI + CALayer）"]
        W1["紧凑桌宠窗（PetOverlayPanel / 不抢焦点 / 侧边躲藏探头）"]
        W2["气泡与不激活输入面板（BubbleHUDPanel / acceptsFirstMouse）"]
        W3["独立管理窗（记忆本 / 设置 / 工具预览，关闭即释放）"]
        MB["菜单栏托盘（彻底隐身 / 无痕模式 / 一键撤销）"]
    end

    subgraph Arbiter["行为状态机与仲裁层"]
        SM["5 级优先级仲裁 + 非对称防抖（进20s/出5s）+ 闲置随机与侧边探头调度"]
    end

    subgraph Sense["macOS 轻量感知层（零截屏）"]
        P1["NSWorkspace 应用切换通知（零轮询）"]
        P2["Accessibility 浏览器标题（仅内存匹配，不落盘）"]
        P3["空闲时长 + 音乐/影音规则 + 音频活跃（待M0实测）"]
    end

    subgraph Voice["流式语音管线（可插拔协议层）"]
        V1["全局快捷键 ⌃⌥Space 按住说话 + 自动打断静音 + 防吞首字缓冲"]
        V2["STT（macOS 26 SpeechAnalyzer / Apple Speech / 可选 WhisperKit·speech-swift）"]
        V3["清洗切句 TTS（默认系统 AVSpeechSynthesizer / 可选云端或本地 Qwen-TTS）"]
    end

    subgraph Brain["AI 编排与安全层"]
        Router["轻量意图路由（闲聊不挂工具 Schema）"]
        LLM["统一模型网关（OpenAI 兼容 / 本地 Ollama + 过滤 reasoning_content）"]
        Gate["安全闸门（桌面整理仅接受点击确认）"]
    end

    subgraph RAG["本地 RAG 记忆层（目录隔离 + 可重建索引）"]
        M1["明文记忆目录（Application Support 默认 / 可迁 Obsidian + FSEvents 监听）"]
        M2["本地隔离运行时（GRDB index.sqlite + 双列中文 FTS5 + 外部内容表）"]
        M3["短期多轮上下文 + 当日原话即时检索 + 显式词快速落卡"]
        M4["可控睡眠整理（增量 watermark / 变更提案 / 一键回滚 / MEMORY.md 锁定区）"]
    end

    subgraph Tools["纯 Swift 确定性工具箱"]
        T1["按类型整理桌面（Dry-Run 预览 + 事务 Undo 日志 + 跳过云端/下载中文件）"]
        T2["显式记录信息（写 notes/ Markdown + 秒入索引）"]
        T3["4 种窗口分屏（AXUIElement 多屏适配 + 布局恢复）"]
    end

    Sense --> SM --> W1
    W1 <--> Voice
    W2 <--> Brain
    Voice <--> Brain
    Brain <--> RAG
    Router --> LLM --> Gate --> Tools
    Brain --> SM
    MB --> SM
```

---

## 3. V1 产品功能与交互设计（PRD）

### 3.1 多窗口隔离设计（放弃复杂穿透，专注稳定手感）
1. **紧凑桌宠悬浮窗（`PetOverlayPanel`）**
   - 继承 `NSPanel`，样式 `.nonactivatingPanel` + `.borderless`，`isOpaque = false`，`backgroundColor = .clear`。
   - **不做逐像素鼠标穿透**：窗口尺寸紧凑贴合角色（如 128×128 pt，支持 2x/3x/4x 整数倍清晰缩放，`magnificationFilter = .nearest`）。点击方框内即与桌宠互动，方框外自然属于用户桌面与应用；因为 `.nonactivatingPanel`，点它逗它或拖到侧边都**不会抢走当前软件的打字焦点**。
   - 应用平时以 `.accessory`（无 Dock 图标、不占 `⌘Tab`）驻留；打开独立管理窗时临时切为 `.regular`，关窗后恢复 `.accessory`。
   - 全屏视频空间可见性（`.fullScreenAuxiliary` 与层级选择）及录屏避让（`sharingType`）在 **M0 实机验证**；若全屏 Space 存在系统限制，默认稳定支持普通桌面与伪全屏。
2. **气泡与快捷输入面板（`BubbleHUDPanel`）**
   - 贴合桌宠上方弹出，展示流式回复文字、工具预览确认按钮与状态提示；面板内按钮启用 `acceptsFirstMouse`，确保非激活态下单击即可生效。
   - **不激活 App 的输入面板**：按文字输入快捷键时，面板成为 key window 接收输入但不激活主应用（类似 Spotlight / Raycast 模式），彻底避开 macOS 14+ 归还焦点不可靠的问题；发完或按 `Esc` 直接关闭，原应用焦点无缝保留（中文输入法候选框在 **M0 实机验证**）。
3. **独立管理窗口（`ManagementWindow`）**
   - 含 3 个标签页：**记忆本**（浏览/搜索/编辑记忆、审核变更提案、查看并一键回滚最近 AI 改动）、**情境与工具**（应用/网站规则、快捷键冲突检测、撤销历史）、**模型与外观**（厂商预设 + Base URL + 测试连接 + 自动探测 `localhost:11434` 本地 Ollama、宠物包导入切换、系统权限与网络诊断灯）。
   - 关闭即释放视图，维持极低常驻内存。
4. **菜单栏常驻图标（`MenuBarExtra`）**
   - 一键切换**彻底隐身 / 专注模式**（开会、录屏、演示时桌宠完全隐藏且暂停一切感知与动画）。
   - 一键切换**无痕对话模式**（界面明确提示：「无痕模式下对话**不会写入本地记忆库**，但若使用云端模型，消息仍会发给对应模型商」）。
   - 快捷触发最近一次整理桌面/分屏的**一键撤销**，以及「在 Finder 中打开记忆目录」。

### 3.2 游戏感互动与侧边躲藏探头（核心情绪价值）
- **左键短按**：随机触发轻量反馈（歪头、挥手、冒简短表情/问候气泡），像游戏角色一样随点随回应。
- **左键长按（> 250ms）拖拽**：进入「被提起」动画自由移动，松手落地；**按住左键在头部区域来回划动**触发开心摸头反应（避免光标路过时误触发）。
- **拖到屏幕边缘躲藏 + 偶尔探头观察（SideHide & Peek）**：
  - 将桌宠拖至当前屏幕左/右边缘超出阈值松手后，播放「扒边躲藏」动作并自动吸附（避开屏幕最顶部/最底部高频按键区，仅沿侧边露出一小截耳朵或尾巴，尽量减少与滚动条冲突）。
  - 躲藏期间并非静止死物：每隔 **3–6 分钟随机**（或在检测到切换任务、开始播放视频/音乐时），悄悄**探出半个脑袋或两只小手扒着屏幕边缘观察用户 3–5 秒**再缩回去。
  - 点击露出的小边或探出的脑袋，桌宠立刻“蹦”回桌面恢复活跃；菜单栏仍保留「彻底隐身」作为强静默兜底。
- **桌面边界与异常兜底**：
  - 走路严格限制在所在屏幕 `NSScreen.visibleFrame` 内，全屏视频期间禁止乱走。
  - 外接显示器断开或分辨率变化时，自动将越界坐标拉回主屏可见区域；崩溃重启后恢复上次合法位置。
  - 监听系统锁屏、熄屏、屏保通知，期间暂停动画与感知轮询；设置页提供基于 `SMAppService` 的可选开机自启。

### 3.3 行为状态机与 5 级优先级仲裁

```mermaid
stateDiagram-v2
    direction LR
    [*] --> IdleRandom: 启动加载默认待机

    state "P4 闲置随机态" as IdleRandom {
        [*] --> Breathing: 默认呼吸
        Breathing --> Walk: 定时摇骰子
        Breathing --> Daydream: 发呆/打盹
        Walk --> Breathing
        Daydream --> Breathing
    }

    state "P3 情境伴随态（进20s / 出5s 防抖）" as ContextState {
        Working: 陪工作
        MediaCompanion: 看视频/吃零食/听歌
    }

    state "P2 物理与侧边态" as PhysicalState {
        TapReaction: 点击小反应/按住摸头
        Dragging: 被提起拖拽
        SideHide: 贴边躲藏
        SidePeek: 偶尔探头扒边偷看
        SideHide --> SidePeek: 随机间隔或状态变化
        SidePeek --> SideHide: 3~5秒后缩回
    }

    state "P1 AI 交互态（结束恢复被打断前的状态）" as AIState {
        Listening: 倾听录音中
        Thinking: 思考检索中
        Speaking: 说话播报中
        RunningTool: 执行工具中
    }

    IdleRandom --> ContextState: 情境持续稳定 20s
    ContextState --> IdleRandom: 信号消失 5s
    IdleRandom --> PhysicalState: 点击/拖拽/贴边
    ContextState --> PhysicalState: 点击/拖拽/贴边
    PhysicalState --> IdleRandom: 退出互动或点回桌面
    IdleRandom --> AIState: 快捷键对话
    ContextState --> AIState: 快捷键对话
    PhysicalState --> AIState: 快捷键对话
    AIState --> IdleRandom: 恢复原闲置态
    AIState --> ContextState: 恢复原情境态
    AIState --> PhysicalState: 恢复原侧边躲藏态
```

- **最高优先级 P0（彻底隐身 / 锁屏暂停）**：直接挂起 P1–P4，隐藏窗口并停用所有定时与轮询任务。
- **恢复原则**：P1（AI 交互态）结束后自动回到**被打断前的状态**（比如原本躲在侧边探个头说完话，说完乖乖缩回侧边）。
- **睡眠整理不独占 P3**：空闲插电触发的后台记忆整理作为异步任务运行；仅当桌宠处于 P4 闲置态时顺带展示打盹姿态，不打断用户当前工作伴随或互动。
- **渲染省电**：精灵本身仅 6–8 FPS，直接使用 `CALayer.contents` 切帧（比 SpriteKit 更轻），静止/锁屏时停止无效重绘。

### 3.4 macOS 轻量情境感知（零截屏 + 隐私红线）
1. **前台应用切换（零轮询）**：监听 `NSWorkspace.didActivateApplicationNotification` 事件通知，按可自定义规则匹配：
   - **工作类**：Xcode、VS Code、Cursor、Terminal、iTerm2、Warp、Notion、Obsidian、Pages、Numbers、Keynote、Word、Excel、飞书、钉钉、Figma 等。
   - **视频/音乐类**：IINA、VLC、QuickTime Player、哔哩哔哩、爱奇艺、腾讯视频、Apple Music、Spotify、网易云音乐、QQ 音乐、酷狗音乐等。
2. **浏览器窗口标题识别（按需低频）**：仅当前台为 Chrome / Safari / Arc / Edge / Firefox 且用户已授予辅助功能权限时，每 3 秒读取当前窗口 `kAXTitleAttribute` 匹配视频/音乐网站关键词（如 `bilibili`、`哔哩哔哩`、`YouTube`、`Netflix`、`爱奇艺`、`腾讯视频`、`Spotify`、`网易云`）。
   - **隐私红线**：窗口标题**仅在内存中做本地关键词比对**，绝不写入日志、绝不存入记忆库、绝不发送给大模型。未授权时静默降级为仅按应用名判断。
3. **键鼠空闲与音频活跃**：
   - 通过 `CGEventSource.secondsSinceLastEventType` 读取键鼠空闲秒数；浏览器命中视频关键词且空闲 > 30 秒时强化判定为观影伴随。
   - 桌宠自身 TTS 播报期间强制屏蔽音频检测；不采用易误判暂停播放器的设备级 `kAudioDevicePropertyDeviceIsRunningSomewhere`，也不触碰受限的私有 `MediaRemote`。是否启用 macOS 14.2+ Core Audio 按进程音频状态查询（`kAudioHardwarePropertyProcessObjectList`）待 **M0 实测权限要求**后决定，若需额外敏感权限则 V1 默认以“应用 + 标题 + 空闲”为主。

### 3.5 快捷键语音与文字对话（可插拔低延迟管线）
- **默认快捷键（避冲突）**：
  - 按住说话（Push-to-Talk）：**`⌃⌥Space`**（可自定义）。
  - 快捷文字输入：**`⌃⌥K`**（可自定义）。
  - 通过 Carbon `RegisterEventHotKey` 的 Pressed / Released 事件注册并消费按键（无需辅助功能权限，不向底层应用漏字符），过滤长按自动重复；设置页内置冲突检测与注册失败提示。
- **开麦防回声与防吞首字**：
  - 按下说话键瞬间立刻中断并静音当前 TTS 播报。
  - 针对 macOS 麦克风 300–500ms 冷启动易吞首字的问题，播放轻快「叮」提示音确认已开麦，并按需提供预录缓冲（参考 `betterwispr`）。
  - 检测到蓝牙耳机（如 AirPods）开麦时，在设置/首次提示中友好告知系统会自动切 HFP 导致背景音乐音质短暂下降。
- **可插拔语音识别（STT）与语音合成（TTS）**：
  - **V1 开箱默认（零额外 Key、零大体积下载）**：
    - **STT**：macOS 26+ 优先原生离线 `SpeechAnalyzer`（原生支持高质量长段中文）；macOS 14–15 使用 `SFSpeechRecognizer(locale: "zh-CN")`，强制优先离线识别（`requiresOnDeviceRecognition = true`）；若本机无离线语音包需回退云端识别，必须在界面明示“音频将发往苹果服务器且单次限约 1 分钟”并由用户勾选允许。
    - **TTS**：默认使用 macOS 原生 **`AVSpeechSynthesizer`**（完全离线、零隐私外泄、断网可用），设置页提供一键指引引导用户在「系统设置 → 辅助功能 → 朗读内容」下载苹果增强/高品质中文音色。
  - **进阶可选（接口预留，零侵入切换）**：
    - **云端兼容**：若用户所填 LLM 服务商支持 `/audio/speech` 或 `/audio/transcriptions`，可直接一键启用。
    - **开源本地高拟真语音（纯 Swift）**：预留协议适配器，支持接入 [soniqo/speech-swift](https://github.com/soniqo/speech-swift)（Qwen3-ASR / Qwen3-TTS / IndexTTS2，支持 `hf-mirror.com` 国内镜像）或 [argmaxinc/argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift)（WhisperKit + TTSKit），以及兼容 Intel Mac 的 [k2-fsa/sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)。**彻底移除不稳定的非官方 Edge-TTS。**
- **流式推理与口语切句**：
  - 接收 SSE 流式响应时，自动剥离推理模型的 `reasoning_content`（思考过程绝不朗读，仅在需要时折叠显示）。
  - 送入 TTS 前清洗 Markdown 符号、代码块与 emoji，并在系统提示词中引导桌宠用简短自然的口语回复。
  - **首句在第一个逗号/句号即切分送播**，后续按 `。！？；\n` 异步队列切句播放，目标首字出声 < 2 秒。

### 3.6 本地 RAG 记忆系统（目录隔离 + 当日可搜 + 防误删）

#### 存储路径安全分离
1. **明文记忆目录**（默认 `~/Library/Application Support/PixelPet/Memory/`，彻底避开 iCloud「桌面与文稿」同步冲突与首次 TCC 弹窗；设置页提供「在 Finder 中显示 / 用 Obsidian 打开 / 迁移目录」，若用户主动迁往 iCloud 路径则弹出同步与隐私警告）：
   ```text
   Memory/
   ├── MEMORY.md                        # 核心印象（分“用户钉住区”与“AI 摘要区”，上限 1500 字）
   ├── sessions/
   │   └── 2026-11-28.jsonl             # 按天归档全量原始对话（每条含唯一 message_id 与 session_id）
   ├── memories/
   │   ├── preferences/                 # 个人偏好（不随时间衰减）
   │   ├── plans/                       # 规划与待办
   │   ├── thoughts/                    # 想法与思考碎片
   │   └── life/                        # 生活记录与重要人/事（不随时间衰减）
   ├── notes/
   │   └── 2026-11-28-xxx.md            # 用户显式“帮我记一下”的高权重笔记
   └── journal/                         # 可选开关：桌宠每日简短日记
       └── 2026-11-28.md
   ```
2. **本地隔离运行时目录**（固定 `~/Library/Application Support/PixelPet/Runtime/`，永不随明文目录迁走、永不入云）：
   - `index.sqlite`（含 `-wal`/`-shm`，删掉可 100% 重建）
   - `desktop_undo_logs.json`（整理桌面事务型撤销日志）

#### 短期多轮上下文与“当日不失忆”闭环
- **短期会话切分**：单会话保留最近 **10 轮对话**（按 2500 Token 预算滑窗截断）；用户连续空闲 **30 分钟**自动开启新 `session_id`。
- **当日原话即时检索**：每轮对话实时以「一问一答（Turn）」为粒度写入 `sessions/` 并同步进 FTS5 索引；**当天及尚未经过睡眠整理的 `sessions/` 常规参与每次聊天的召回**（权重 0.6），彻底杜绝“上午聊过、下午换会话就忘了”。
- **显式指令零成本落卡**：本地轻量规则捕捉「记住 / 帮我记 / 我决定 / 我打算」等句式时，直接生成待归并的轻量记忆卡写入并入库（不额外花一次 LLM 调用），待睡眠整理时再润色合并。

#### 中文双列 FTS5 检索与修正后打分公式
- **双列中文索引（零 C++ 编译保底）**：每个文档切块生成两列——`tokenized_nl`（`NLTokenizer(.word)` 分词）与 `tokenized_bigram`（汉字相邻二元切分，彻底兜底二字词与新词如“桌宠”）；查询时两列取 `OR` 融合排序。`meta` 表记录 `tokenizer_version`，macOS 升级分词行为变化时自动重建索引。*(进阶可按需评估接入 [wangfenjin/simple](https://github.com/wangfenjin/simple) 增加拼音搜索。)*
- **修正打分方向与类型衰减**：SQLite FTS5 的 `bm25()` 返回**负数**（越小越相关），排序公式必须取反：
  `Score = -bm25(documents_fts) × weight(note=2.0, memory=1.2, recent_session=0.6) × decay(kind, age)`
  - `preference`、`life`、`note` 类型的 `decay` 固定为 **1.0（永不衰减）**；仅 `plan`、`thought`、`session` 随时间温和衰减。
  - 过滤 `invalid_at != null` 的已取代记忆；FTS5 表采用 **external content（外部内容表）**，避免正文存两份。
- **外部编辑同步与原子写入**：通过 `FSEvents` 监听明文记忆目录，用户在 Obsidian 或编辑器中手动改文件后自动增量更新索引；程序写 Markdown 一律采用“写临时文件再原子替换”，避免半截文件损坏。

#### 可控睡眠整理与隐私护栏
- **水位线防错位**：使用 `last_distilled_message_id` + 内容哈希替代行号，手动编辑文件不错位。
- **严禁静默删改记忆**：
  - 删除建议及低置信度的冲突取代（`supersede`）全部进入 `memory_proposals` 表，由用户在记忆本中点击批准后才生效。
  - 高置信同主题更新自动生效后，也会记入记忆本「最近 AI 改动」时间线，支持**一键回滚**。
  - `MEMORY.md` 顶部固定 `<!-- USER_PINNED_START --> ... <!-- USER_PINNED_END -->` 区块，AI 严禁改写用户亲自写下的内容。
- **成本与隐私透明**：首次开启睡眠整理时明示“将汇总发送哪些本地对话及预估 Token 消耗”，并提供**「仅用本地 Ollama 整理」**和**关闭开关**；默认关闭对话调试日志；设置页提供「一键清空所有记忆」与完整卸载清理路径说明。

### 3.7 确定性内置工具与安全闸门（V1 瘦身聚焦版）
- **意图路由**：日常闲聊绝不默认塞全套 Tool Schema；仅命中轻量本地触发词（如“整理桌面”“帮我记”“分屏”“左半屏”“恢复窗口”“撤销”）或用户在输入条点选快捷工具按钮时，才挂载对应精简工具定义。

| 工具名 | 风险等级 | V1 聚焦能力 | 安全与边界护栏 |
| :--- | :---: | :--- | :--- |
| **`organize_desktop`**（整理桌面） | 中（改文件） | 按**文件类型**归类 `~/Desktop`（图片 / 文档 / 压缩包 / 安装包 / 音视频 / 代码 / 其他） | ① 用 `URLResourceValues`（`isUbiquitousItem` / `ubiquitousItemDownloadingStatus`）识别并跳过 iCloud 云端占位项，同时跳过隐藏文件、软链接/替身、`.app`、下载中临时文件（`.crdownload`/`.download`/`.part`）、**最近 5 分钟内刚修改的文件**及既有目标目录；② 强制先 Dry-Run 预览移动清单，**仅接受鼠标点击「确认」按钮，禁止语音触发确认**；③ 重名自动加序号后缀；④ 事务型撤销日志（先落意图，逐文件记录 `moved`/`skipped`/`failed`）；撤销前校验文件仍在目标位且内容哈希未变，有冲突跳过并逐条报告 |
| **`save_note`**（记录信息） | 低（只增） | 整理标题、标签与正文写入 `notes/` 并秒入双列索引 | 自动防连击去重；气泡回显标题并提供「打开文件 / 删除」快捷按钮 |
| **`arrange_windows`**（窗口分屏） | 低（可逆） | V1 精简为高频 4 种：**左半屏、右半屏、最大化、恢复原布局**（相对 macOS 15+ 原生平铺的差异化价值在于**自然语言与语音顺手触发**） | 借鉴 Rectangle（MIT）：精确处理 AX（主屏左上原点）与 Cocoa（主屏左下原点）的多屏负坐标换算；按「设尺寸 → 设位置 → 再设尺寸」执行并临时关闭 `AXEnhancedUserInterface`；通过 `CGWindowList` 的 PID + bounds 匹配窗口，**绝不读取 `kCGWindowName`**（避免索要屏幕录制权限）；全屏或不可调整窗口友好提示 |

---

## 4. 关键数据规范、宠物包标准与工程目录

### 4.1 开放宠物包规范（兼容 Petdex + 扩展侧边探头）
为彻底解决独立开发的美术瓶颈并合规复用社区生态，V1 加载器**双模式兼容**：
1. **标准兼容模式（直接导入社区 Petdex / Codex Pets 宠物包）**：识别 `pet.json` + 8×9 或 8×11 `spritesheet.{png,webp}`，映射 `idle`、`running-left`、`running-right`、`waving`、`waiting`、`running` 等标准动作行。
2. **原生扩展模式（`manifest.json`，V1 原创默认角色格式）**：仅需 **7 组核心动作**，且 `start`/`end` 过渡帧全部**设为可选**（缺失直播 `loop`），支持 `flipHorizontal` 自动水平镜像（如向右走、右侧贴边探头直接镜像复用左侧图，省一半美术量）：
   - 7 组核心动作：`idle`（呼吸）、`walk`（走路）、`work`（陪工作）、`media`（吃零食/听歌）、`talk`（倾听/说话）、`drag`（被提起）、`side_peek`（贴边躲藏与探头）。
   - **版权红线**：内置默认角色必须为原创或明确可商用的 CC0/MIT 像素图，严禁直接搬运 VPet 或未逐一确认画师授权的第三方资源。
   - **不可信输入安全校验**：`manifest.json` 必须含 `schemaVersion`、`license`、锚点基线与缺失动作回退映射；加载时严格拦截 `../` 路径穿越，限制单图最大分辨率（如 ≤ 4096×4096）与帧数上限防恶意包打爆内存。

### 4.2 索引库表结构（`Runtime/index.sqlite`，GRDB 管理）
- `documents`：`id (PK), path, kind (memory|note|journal|session_turn), message_id, title, abstract, content_raw, weight, created_at, updated_at, invalid_at, content_hash`
- `documents_fts`（FTS5 外部内容表 `content='documents'`）：`tokenized_nl, tokenized_bigram, tags`
- `memory_proposals`：`id, action (delete|supersede|merge), target_doc_id, replacement_doc_id, reason, status (pending|approved|rejected), created_at`
- `ai_change_log`：`id, doc_id, action, snapshot_before, created_at, reverted`（支撑记忆本一键回滚）
- `meta`：`key, value`（记录 `last_distilled_message_id`、`last_distilled_hash`、`tokenizer_version`）

### 4.3 Swift 工程目录结构（Xcode 工程 / XcodeGen）
因需要完整的 `Info.plist` 权限说明与非沙盒 Hardened Runtime `entitlements`（含 `com.apple.security.device.audio-input`），工程定为 **`.xcodeproj`（推荐通过 `project.yml` + XcodeGen 生成）**，仅引入 1 个必选 SPM 依赖 **`GRDB.swift`**：

```text
PixelPet/
├── project.yml / PixelPet.xcodeproj
├── Config/
│   ├── Info.plist                        # 麦克风、语音识别、本地网络用途说明
│   └── PixelPet.entitlements             # 非沙盒 + audio-input 等权限声明
├── Sources/
│   ├── App/
│   │   ├── PixelPetApp.swift             # 入口、MenuBarExtra、.accessory/.regular 切换
│   │   ├── AppContainer.swift            # 依赖注入与路径管理（Memory vs Runtime 隔离）
│   │   └── SystemLifecycleObserver.swift # 锁屏/熄屏/显示器插拔监听、SMAppService 开机自启
│   ├── UI/
│   │   ├── Overlay/
│   │   │   ├── PetOverlayPanel.swift     # 紧凑非激活 NSPanel（无复杂像素穿透）
│   │   │   ├── PixelSpriteLayerView.swift# CALayer 最近邻换帧 + 短按/长按拖拽/按住摸头/侧边吸附
│   │   │   └── BubbleHUDPanel.swift      # 气泡 + 不激活 App 的快捷输入面板
│   │   └── Management/
│   │       ├── MemoryBookView.swift      # 记忆本、提案审批、最近 AI 改动一键回滚
│   │       ├── SettingsView.swift        # 厂商预设、Ollama 自动探测、快捷键检测、权限与网络诊断
│   │       └── KeyOnboardingSheet.swift  # 首次聊天按需弹出的轻量填 Key 引导
│   ├── StateMachine/
│   │   ├── PetStateArbiter.swift         # 5 级仲裁 + 进20s/出5s 防抖 + 恢复原态 + 侧边探头定时
│   │   └── PetPackLoader.swift           # Petdex + manifest.json 双模加载与路径/尺寸安全校验
│   ├── Perception/
│   │   ├── ContextMonitor.swift          # NSWorkspace 通知 + 仅内存浏览器标题匹配 + 空闲时长
│   │   └── AppContextRules.swift         # 工作/影音/音乐应用与站点默认规则
│   ├── Voice/
│   │   ├── HotkeyManager.swift           # Carbon RegisterEventHotKey（⌃⌥Space / ⌃⌥K + 冲突检测）
│   │   ├── SpeechToTextProvider.swift    # STT 协议：SpeechAnalyzer(26+) / SFSpeechRecognizer / 可扩展开源
│   │   └── StreamingTTSQueue.swift       # 清洗 Markdown/emoji + 首逗号切句 + 立即打断 + 可扩展开源
│   ├── Brain/
│   │   ├── LLMClient.swift               # OpenAI 兼容 + Ollama 流式 SSE + reasoning_content 过滤
│   │   ├── IntentRouter.swift            # 轻量本地意图路由与显式记忆词捕捉
│   │   └── ChatOrchestrator.swift        # 短期上下文、当日+长期记忆组装与工具闸门
│   ├── Memory/
│   │   ├── MarkdownMemoryStore.swift     # 原子写入、Frontmatter、MEMORY.md 锁定区、FSEvents 同步
│   │   ├── ChineseTokenizer.swift        # NLTokenizer + 汉字 Bigram 双列分词器
│   │   ├── MemoryIndexDB.swift           # GRDB + FTS5 外部内容表 + -bm25 修正排序
│   │   └── SleepConsolidator.swift       # message_id 水位线提炼、变更提案、可选日记与一键清空
│   └── Tools/
│       ├── ToolRegistry.swift            # 风险分级闸门（整理桌面禁止语音确认）
│       ├── DesktopOrganizer.swift        # URLResourceValues 过滤 + Dry-Run + 事务 Undo 引擎
│       ├── NoteRecorderTool.swift        # 显式记笔记工具
│       └── WindowArranger.swift          # AXUIElement 多屏坐标换算 + 4 种分屏 + 布局恢复
├── Resources/
│   └── Skins/DefaultPixelPet/            # 7 组原创核心动作精灵图与 manifest.json
└── Tests/
    ├── TokenizerAndRecallGoldenTests.swift  # 50~100 条中文召回黄金测试集
    ├── StateArbiterTests.swift              # 优先级仲裁、不对称防抖、原态恢复测试
    └── DesktopOrganizerTransactionTests.swift # 安全过滤、重名、中断与撤销校验测试
```

### 4.4 权限、网络诊断与 Demo 轻装发布
- **按需权限（均设状态灯，拒权不崩溃）**：麦克风与语音识别（首次按说话键时申请，拒绝降级纯文字）、辅助功能（首次触发分屏或开启浏览器标题识别时引导）、桌面目录访问（首次触发整理桌面时由系统弹出）、本地网络权限（连接局域网 Ollama 时在 macOS 15+ 提示诊断；自建 `http://` Base URL 在诊断页说明 ATS 配置）。
- **Demo 轻装发布（GitHub Releases）**：
  - 本项目定位开源 Demo、更新频率低，**不购买 Apple 付费开发者公证、不集成自动更新、不提交官方 Homebrew Cask**（Homebrew 官方已于 2026-09-01 起禁用未过 Gatekeeper 校验的 Cask）。
  - 编译发布时使用**固定本地自签名证书**，尽量保证偶尔更新版本后已授 TCC 权限不失效。
  - README 将「**系统设置 → 隐私与安全性 → 仍要打开**」作为首次运行主指引；`xattr -dr com.apple.quarantine` 仅作备选并明确注明其安全含义。

---

## 5. 校准后的开发里程碑与 M0 验证清单

### M0：核心底层技术实机验证（约 3–5 天，先踩平系统坑再铺业务）
在你的 Mac 上用最小 PoC 工程逐项跑通并记录实机结论：
1. **悬浮窗与录屏**：`.accessory` 模式下 `PetOverlayPanel` 在普通桌面、全屏 Safari/IINA 视频、台前调度、多显示器下的可见性与不抢焦点手感，以及 `sharingType` 对截图/录屏的避让效果。
2. **不激活输入面板**：不激活 App 的 `BubbleHUDPanel` 中，中文输入法候选框、`Enter` 发送与 `Esc` 关闭是否完全正常。
3. **全局快捷键**：`RegisterEventHotKey` 在本机系统上注册 `⌃⌥Space` / `⌃⌥K`（含 Pressed/Released 按住释放事件与冲突检测）的稳定性。
4. **权限跨构建保留**：使用固定自签名证书连续构建 2 次，验证辅助功能与麦克风 TCC 授权是否保持有效。
5. **语音识别实测**：测试本机 `SFSpeechRecognizer`（及若在 macOS 26 则测 `SpeechAnalyzer`）对 `zh-CN` 离线识别的可用性、是否依赖提前下载听写资源与真实首字延迟。
6. **音频进程感知实测**：验证 `kAudioHardwarePropertyProcessObjectList` 仅读取发声状态是否触发系统音频录制权限弹窗及其准确率；若需敏感权限则直接采用“应用 + 标题 + 空闲”方案。
7. **中文双列召回基线**：构造 50–100 条贴近日常聊天的中文黄金测试用例，实测 `NLTokenizer + Bigram` 双列 FTS5 与 `-bm25` 公式的召回命中率。

### M1：桌宠本体 + Petdex 宠物包 + 侧边探头 + 状态机
- 完成紧凑悬浮窗、`CALayer` 像素帧渲染、Petdex 与 `manifest.json` 双模加载（含安全校验与左右镜像）、点击反应、按住摸头、长按拖拽、**贴边躲藏与随机探头**。
- 完成 5 级仲裁器、进 20s / 出 5s 防抖、原态恢复、事件通知型情境感知、菜单栏隐身与系统锁屏/拔屏兜底。

### M2a：文字对话 + 冷启动引导 + 当日即时可搜记忆
- 完成零 Key 冷启动、首次聊天填 Key 引导（厂商预设 + 测试连接 + 自动探测 Ollama）、流式 SSE 与 `reasoning_content` 过滤。
- 完成 `Memory/` 与 `Runtime/` 路径隔离、短期 10 轮上下文、当日 `sessions/` 实时切块入双列 FTS5 索引与显式词快速落卡。

### M2b：快捷键流式语音闭环
- 接通 `⌃⌥Space` 按住说话、打断静音、开麦提示音/防吞首字缓冲、离线 STT、Markdown/emoji 清洗、首逗号切句 `AVSpeechSynthesizer` 播报，并预留 `speech-swift` / `argmax-oss-swift` 扩展协议接口。

### M3：可控睡眠整理 + 记忆本 + Obsidian 外部同步
- 完成基于 `message_id` 水位线的空闲整理、变更提案审批、最近 AI 改动一键回滚、`MEMORY.md` 用户锁定区、`FSEvents` 监听与一键清空记忆。

### M4：三大安全工具 + 单元测试 + GitHub Releases 发布
- 完成按类型整理桌面（含 `URLResourceValues` 过滤、仅点击确认、事务撤销与崩溃恢复测试）、显式记笔记、4 种多屏分屏与布局恢复。
- 跑通黄金召回测试、状态仲裁测试与整理桌面安全测试，输出中英文 README 与首次放行指引，打包发布至 GitHub Releases。
