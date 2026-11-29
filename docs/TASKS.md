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
| **T01** | `[x]` | 建仓、工程骨架与模块协议冻结 | Swift 桌面与交互开发（AI 产品规划把关） | GPT-6.2-Sol (`medium`) | 空白非沙盒 macOS App 可通过 `xcodebuild` 编译、接入 `GRDB.swift`、备好固定本地自签名脚本、冻结 `Sources/SharedProtocols/` 接口（PR #3 已合入 `develop`） |
| **T02** | `[x]` | M0 窗口、输入法与快捷键实机验证 | Swift 桌面与交互开发 | GPT-6.2-Sol (`high`) | 已完成不抢焦点面板/输入法/快捷键探针与回归测试（PR #4 已合入 `develop`）；V1 拍板录屏避让采用真实隐藏；固定自签名跨构建 TCC 验证待用户批准钥匙串操作后补测，实体鼠标拖动已在 T06 根治 |
| **T03** | `[x]` | M0 语音识别与音频进程感知实机验证 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 已完成离线语音探针与 Core Audio 进程探针及回归测试（PR #4 已合入 `develop`）；V1 拍板音频进程作辅助信号且自动降级；中文离线识别真实准确率待下载原生离线模型后在 T11 补测 |
| **T04** | `[x]` | M0 中文双列检索黄金集测试 *（与 T02/T03 并行）* | AI 记忆与核心引擎 | Composer 2.5 / GPT-6.2-Sol | 已构建 53 文档 / 78 查询黄金集，双列 FTS5 命中率 1.000（PR #5 已合入 `develop`）；V1 拍板采用纯 Swift 双列方案，暂不引入 C++ `simple` 扩展 |

### 阶段 1：核心骨架双线并行开发（M1 + M2a）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T05** | `[x]` | 桌宠悬浮窗 + `CALayer` 渲染 + 宠物包加载器 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 兼容 Petdex（`pet.json` + 精灵表 8×9/8×11）与 `manifest.json` 双模加载、支持左右镜像、拦截 `../`/符号链接逃逸与大图尺寸超限、内置 7 动作原创绿围巾小狐狸默认包（PR #7 已审合入 `develop`） |
| **T06** | `[x]` | 点击互动 + 贴边躲藏与随机探头 | Swift 桌面与交互开发 | Composer 2.5 / GPT-6.2-Sol | 左键短按随机反应、长按拖动（普通与全屏均已调通）、按住头部摸头；拖至侧边吸附躲藏、3–6 分钟随机探头扒边观察、点击蹦回桌面；补外接屏断开防越界、锁屏/熄屏暂停与 `SMAppService` 开机自启（PR #7 已审合入 `develop`） |
| **T07** | `[x]` | 5 级状态仲裁器 + 轻量情境感知 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 进 20s / 出 5s 非对称防抖、P1 结束恢复被打断前状态与过期 ID 拦截、闲置摇骰子；`NSWorkspace` 通知 + 仅内存浏览器标题匹配（绝不落盘）+ 菜单栏彻底隐身/无痕偏好开关；通过 `StateArbiterTests`（PR #7 已审合入 `develop`） |
| **T08** | `[x]` | 统一大模型网关 + 意图路由 *（与 T05–T07 并行）* | AI 记忆与核心引擎 | Composer 2.5 | OpenAI 兼容 + 本地 Ollama 流式 SSE、剥离推理模型 `reasoning_content`、截断/内容过滤拦截工具调用、全路径脱敏、模型列表校验、自动探测 `localhost:11434`、轻量本地意图路由与无痕编排骨架（PR #8 已审合入 `develop`） |
| **T09** | `[x]` | Markdown 记忆存储 + 双列索引同步 *（与 T05–T07 并行）* | AI 记忆与核心引擎 | GPT-6.2-Sol (`medium`) | `Memory/` 与 `Runtime/` 隔离、根目录句柄无符号链接跟随、原子写入、`sessions/` 当日实时入双列 FTS5、10 轮/2500 Token 短期上下文、显式词落卡、`MEMORY.md` 锁定区保护与冲突感知回滚、`FSEvents` 监听与防自写指纹（PR #8 已审合入 `develop`） |

### 阶段 2：对话合龙、语音闭环与记忆本（M2a 合龙 + M2b + M3）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T10** | `[x]` | 气泡输入联调 + 零 Key 冷启动引导 | Swift 桌面与交互开发 | Composer 2.5 | 已接通气泡输入、对话记忆编排与 `⌃⌥K` 呼出；首次零权限零 Key 启动可互动，首次聊天弹出厂商预设 + Base URL + 测试连接引导，API Key 按源隔离并写入系统钥匙串（PR #11 已审合入 `develop`） |
| **T11** | `[x]` | 快捷键流式语音闭环（M2b） | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 已完成 `⌃⌥Space` 按住说话、瞬间打断静音、开麦提示音/防吞首字缓冲、按轮次防串麦与彻底隐身丢弃、可插拔离线 STT、清洗 Markdown/emoji、首逗号切句 `AVSpeechSynthesizer` 播报（PR #11 已审合入 `develop`；真机麦克风与离线中文识别准确率待实机手测） |
| **T12** | `[x]` | 可控睡眠整理引擎 *（与 T11 并行）* | AI 记忆与核心引擎 | GPT-6.2-Sol (`medium`) | 已完成 `message_id` + 哈希水位线单事务增量提炼、中断计划恢复、删除与低置信取代进提案表、高置信更新记 `ai_change_log` 支持一键回滚、守护 `MEMORY.md` 用户锁定区与同锁冲突校验、可选日记与严控防跳转的仅本地 Ollama 整理开关（PR #12 & PR #13 已审合入 `develop`） |
| **T13** | `[x]` | 记忆本与设置诊断界面（M3 前端） | Swift 桌面与交互开发 | Composer 2.5 | 已完成记忆搜索/按字节保真编辑（同锁防覆盖）、变更提案审批、最近 AI 改动一键回滚、一键清空记忆、「现在整理」与待整理估算（防重入）、权限/快捷键冲突/ATS 与本地网络诊断灯（PR #11 & PR #13 已审合入 `develop`） |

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
