# PixelPet V1 任务拆解与并行分工清单

> 对应方案：[V1.1 产品需求与技术架构方案](pixel-pet-v1.1-prd-tech-spec.md)  
> 协作模式：4 个 BOT 协作（`AI 产品规划` 总控 + `Swift 桌面与交互开发` 与 `AI 记忆与核心引擎` 双线并行 + `审核优化` 跨厂商交叉审核）  
> 共享代码路径：`/Users/fx/OpenBot/Shared/PixelPet`

---

## 一、模块职责边界（防止双线改崩同一文件）

- **`Swift 桌面与交互开发` 负责目录**：
  - `project.yml` / `PixelPet.xcodeproj`、`Config/`、`Resources/`
  - `Sources/App/`、`Sources/UI/`、`Sources/StateMachine/`、`Sources/Perception/`、`Sources/Voice/`
  - `Sources/Tools/WindowArranger.swift`、`Sources/Tools/NoteRecorderTool.swift`（界面侧）
  - `Tests/StateArbiterTests.swift`
- **`AI 记忆与核心引擎` 负责目录**：
  - `Sources/Brain/`、`Sources/Memory/`
  - `Sources/Tools/ToolRegistry.swift`、`Sources/Tools/DesktopOrganizer.swift`
  - `Tests/TokenizerAndRecallGoldenTests.swift`、`Tests/DesktopOrganizerTransactionTests.swift`
- **共享接口目录（仅在 T01 由总控与双线共同确认后冻结，后续变更须先发通知）**：
  - `Sources/SharedProtocols/`（定义 `MemoryStoreProtocol`、`LLMClientProtocol`、`ToolExecutorProtocol`、`PetStateEvent` 等跨模块协议）

---

## 二、17 项小任务清单

### 阶段 0：工程骨架与 M0 实机验证（先踩平系统坑，防止返工）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T01** | `[ ]` | 建仓、工程骨架与模块协议冻结 | Swift 桌面与交互开发（AI 产品规划把关） | GPT-6.2-Sol (`medium`) | 空白非沙盒 macOS App 可通过 `xcodebuild` 编译、接入 `GRDB.swift`、备好固定本地自签名脚本、冻结 `Sources/SharedProtocols/` 接口（注：本机暂未装 `xcodegen`，可安装或直接维护 `.xcodeproj`） |
| **T02** | `[ ]` | M0 窗口、输入法与快捷键实机验证 | Swift 桌面与交互开发 | GPT-6.2-Sol (`high`) | 实测 `PetOverlayPanel` 在普通/全屏/多屏下不抢焦点及 `sharingType` 效果；实测不激活输入面板中文输入法、`Enter`/`Esc`；实测 `⌃⌥Space`/`⌃⌥K` 按住释放与冲突检测；实测固定自签名连续构建 2 次 TCC 权限保留情况，输出验证记录 |
| **T03** | `[ ]` | M0 语音识别与音频进程感知实机验证 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 实测本机 `SFSpeechRecognizer`（及若为 macOS 26 测 `SpeechAnalyzer`）中文离线表现；实测 `kAudioHardwarePropertyProcessObjectList` 是否触发系统音频录制权限弹窗，定下音频感知策略 |
| **T04** | `[ ]` | M0 中文双列检索黄金集测试 *（与 T02/T03 并行）* | AI 记忆与核心引擎 | Composer 2.5 / GPT-6.2-Sol | 构建 50–100 条日常中文黄金测试集，实测 `NLTokenizer + Bigram` 双列 FTS5 与 `-bm25` 排序命中率并纳入 `swift test` |

### 阶段 1：核心骨架双线并行开发（M1 + M2a）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T05** | `[ ]` | 桌宠悬浮窗 + `CALayer` 渲染 + 宠物包加载器 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 兼容 Petdex（`pet.json` + 精灵表）与 `manifest.json` 双模加载、支持左右镜像、拦截 `../` 路径穿越与大图尺寸超限、内置 1 套 7 动作原创占位精灵图 |
| **T06** | `[ ]` | 点击互动 + 贴边躲藏与随机探头 | Swift 桌面与交互开发 | Composer 2.5 / GPT-6.2-Sol | 左键短按随机反应、长按拖动、按住头部摸头；拖至侧边吸附躲藏、3–6 分钟随机探头扒边观察 3–5 秒、点击蹦回桌面；补外接屏断开防越界、锁屏/熄屏暂停与 `SMAppService` 开机自启 |
| **T07** | `[ ]` | 5 级状态仲裁器 + 轻量情境感知 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 进 20s / 出 5s 非对称防抖、P1 结束恢复被打断前的状态、闲置摇骰子；`NSWorkspace` 通知替代轮询 + 仅内存浏览器标题匹配（绝不落盘）+ 菜单栏彻底隐身/无痕开关；通过 `StateArbiterTests` |
| **T08** | `[ ]` | 统一大模型网关 + 意图路由 *（与 T05–T07 并行）* | AI 记忆与核心引擎 | Composer 2.5 | OpenAI 兼容 + 本地 Ollama 流式 SSE、剥离推理模型 `reasoning_content`、自动探测 `localhost:11434`、轻量本地意图路由（闲聊不挂 Tool Schema） |
| **T09** | `[ ]` | Markdown 记忆存储 + 双列索引同步 *（与 T05–T07 并行）* | AI 记忆与核心引擎 | GPT-6.2-Sol (`medium`) | `Memory/` 与 `Runtime/` 路径隔离、原子写入、`sessions/` 按一问一答切块实时入双列 FTS5（当日可搜）、10 轮/30 分钟短期上下文、显式词本地快速落卡、`FSEvents` 监听 Obsidian 外部修改 |

### 阶段 2：对话合龙、语音闭环与记忆本（M2a 合龙 + M2b + M3）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T10** | `[ ]` | 气泡输入联调 + 零 Key 冷启动引导 | Swift 桌面与交互开发 | Composer 2.5 | 接通气泡输入与对话记忆引擎；首次零权限零 Key 启动可互动，首次聊天弹出厂商预设 + Base URL + 测试连接引导 |
| **T11** | `[ ]` | 快捷键流式语音闭环（M2b） | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | `⌃⌥Space` 按住说话、瞬间打断静音、开麦提示音/防吞首字缓冲、离线 STT、清洗 Markdown/emoji、首逗号切句 `AVSpeechSynthesizer` 播报，并预留 `speech-swift` / `argmax-oss-swift` 扩展协议 |
| **T12** | `[ ]` | 可控睡眠整理引擎 *（与 T11 并行）* | AI 记忆与核心引擎 | GPT-6.2-Sol (`medium`) | `message_id` + 哈希水位线增量提炼、删除与低置信取代进提案表、高置信更新记 `ai_change_log` 支持一键回滚、守护 `MEMORY.md` 用户锁定区、可选日记与仅本地 Ollama 整理开关 |
| **T13** | `[ ]` | 记忆本与设置诊断界面（M3 前端） | Swift 桌面与交互开发 | Composer 2.5 | 记忆搜索/编辑、变更提案审批、最近 AI 改动一键回滚、一键清空记忆、权限/快捷键冲突/ATS 与本地网络诊断灯 |

### 阶段 3：三大安全工具、交叉审核与发布（M4）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T14** | `[ ]` | 按类型整理桌面 + 事务撤销单测 | AI 记忆与核心引擎（核心）+ Swift 桌面与交互开发（弹窗） | GPT-6.2-Sol (`medium`) | `URLResourceValues` 过滤 iCloud/下载中/5 分钟内文件；Dry-Run 预览**仅允许点击确认**；事务撤销日志 + 撤销前哈希校验；通过中断与冲突回归单测 |
| **T15** | `[ ]` | 显式记信息 + 4 种窗口分屏 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | `save_note` 防连击写笔记并秒入索引；`arrange_windows` 支持左半/右半/最大化/恢复 + AX/Cocoa 多屏负坐标换算 + 临时关闭 `AXEnhancedUserInterface` + 布局恢复 |
| **T16** | `[ ]` | 分阶段异构交叉代码审核 | 审核优化 | Gemini 4 Neon / Claude Opus 5.5 (`high`) | 在 M0、M1+M2a、M2b+M3、M4 四个里程碑合入 `main` 前做独立审核，输出问题清单并验证修复 |
| **T17** | `[ ]` | 中英文 README、安装指南与 GitHub Releases 打包 | OpenCode 免费模型（文档）+ Swift 桌面与交互开发（打包） | DeepSeek V4.1 Flash Free | 输出中英文 README、首次「隐私与安全性 → 仍要打开」指引、开源协议，固定自签名打包发布并打 `v1.0.0` 标签 |

---

## 三、所有开发 BOT 通用交付铁律

1. **先查 GitHub 再造轮子**：实现小功能或系统技巧前，先核对已选开源参考（`openpets`、`agentpet`、`GRDB`、`betterwispr`、Rectangle 等）。
2. **先编译过单测再汇报**：任何代码提交前，必须在本机运行 `xcodebuild` / `swift test` 并确认通过，附简要结果。
3. **严禁越界修改目录**：双线并行时各自只改所属目录；需要改 `Sources/SharedProtocols/` 必须先协调。
4. **安全与隐私底线**：严禁将 API Key、用户聊天内容或浏览器标题写入日志或提交至 Git 仓库。
