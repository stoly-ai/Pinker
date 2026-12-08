# PixelPet（Pinker）V1 任务拆解与并行分工清单

> 对应方案：[V1.1 产品需求与技术架构方案](pixel-pet-v1.1-prd-tech-spec.md)  
> 协作模式：4 个 BOT 协作（`AI 产品规划` 总控 + `Swift 桌面与交互开发` 与 `AI 记忆与核心引擎` 双线并行 + `审核优化` 跨厂商交叉审核）  
> 共享代码路径：`/Users/fx/OpenBot/Shared/PixelPet`

---

## 一、模块职责边界（防止双线改崩同一文件）

- **`Swift 桌面与交互开发` 负责目录**：
  - `project.yml` / `PixelPet.xcodeproj`、`Config/`、`Resources/`
  - `Sources/App/`、`Sources/UI/`、`Sources/Plugins/`、`Sources/StateMachine/`、`Sources/Perception/`、`Sources/Voice/`
  - `Sources/Tools/WindowArranger.swift`、`Sources/Tools/NoteRecorderTool.swift`（界面侧）
  - `Tests/StateArbiterTests.swift` 及插件/穿透/桌面交互单测
- **`AI 记忆与核心引擎` 负责目录**：
  - `Sources/Brain/`、`Sources/Memory/`
  - `Sources/Tools/ToolRegistry.swift`、`Sources/Tools/DesktopOrganizer.swift`
  - `Tests/TokenizerAndRecallGoldenTests.swift`、`Tests/DesktopOrganizerTransactionTests.swift`
- **共享接口目录（仅在 T01 由总控与双线共同确认后冻结，后续变更须先发通知）**：
  - `Sources/SharedProtocols/`（定义 `MemoryStoreProtocol`、`LLMClientProtocol`、`ToolExecutorProtocol`、`PetStateEvent` 等跨模块协议）

---

## 二、任务清单与完成状态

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
| **T05** | `[x]` | 桌宠悬浮窗 + `CALayer` 渲染 + 宠物包加载器 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 兼容 Petdex（`pet.json` + 精灵表 8×9/8×11）与 `manifest.json` 双模加载、支持左右镜像、拦截 `../`/符号链接逃逸与大图尺寸超限，已升级为 Bocchi v2 17 动作序列包（PR #7 / #15 已审合入） |
| **T06** | `[x]` | 点击互动 + 桌面召唤与边界兜底 | Swift 桌面与交互开发 | Composer 2.5 / GPT-6.2-Sol | 左键短按挥手、长按拖动、按住头部摸头、Finder 桌面空白处双击召唤赶路；外接屏断开防越界、锁屏/熄屏暂停与 `SMAppService` 开机自启（PR #7 / #15 / #17 已审合入；已取消侧边躲藏） |
| **T07** | `[x]` | 5 级状态仲裁器 + 轻量情境感知 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 五大情境统一 10+4 伴随节奏、浏览器站点尾段分类 + 发声兜底 + 会议避让、后台音乐感知 + 菜单栏彻底隐身/无痕开关（PR #7 / #20 / #24 已审合入） |
| **T08** | `[x]` | 统一大模型网关 + 意图路由 *（与 T05–T07 并行）* | AI 记忆与核心引擎 | Composer 2.5 | OpenAI 兼容流式 SSE、剥离推理模型 `reasoning_content`、截断/内容过滤拦截工具调用、全路径脱敏、无痕编排骨架（PR #8 / #23 已审合入；已移除本地 Ollama 统一云端配置） |
| **T09** | `[x]` | Markdown 记忆存储 + 双列索引同步 *（与 T05–T07 并行）* | AI 记忆与核心引擎 | GPT-6.2-Sol (`medium`) | `Memory/` 与 `Runtime/` 隔离、根目录句柄无符号链接跟随、原子写入、`sessions/` 当日实时入双列 FTS5、全无感三栏结构化记忆引擎与 `FSEvents` 监听（PR #8 / #18 已审合入） |

### 阶段 2：对话合龙、记忆本与设置界面（M2a 合龙 + M3）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T10** | `[x]` | 气泡输入联调 + 零 Key 冷启动引导 | Swift 桌面与交互开发 | Composer 2.5 | 已接通气泡输入、对话记忆编排与 `⌃⌥K` 呼出；首次零权限零 Key 启动可互动，首次聊天弹出厂商预设 + Base URL + 测试连接引导，API Key 写入系统钥匙串（PR #11 已审合入） |
| **T11** | `[x]` | 快捷键语音与口语播报基础链路 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | 已完成基础语音/快捷键探针与流式播报链路（PR #11 已审合入；后续按需拓展离线高拟真语音适配器） |
| **T12** | `[x]` | 可控睡眠整理引擎 *（与 T11 并行）* | AI 记忆与核心引擎 | GPT-6.2-Sol (`medium`) | 已完成增量水位线云端轻量补漏、同义合并（保留不同考点与复习进度）、一键撤销与 5 秒轻提示（PR #12 / #13 / #18 / #23 已审合入） |
| **T13** | `[x]` | 记忆本与设置诊断界面（M3 前端） | Swift 桌面与交互开发 | Composer 2.5 | 已完成左侧导航「记忆本 / 情境与工具 / 插件 / 模型与外观」、菜单栏二次元线稿图标、权限一键跳转与共享状态同步（PR #11 / #13 / #20 / #23 / #25 / #28 已审合入） |

### 阶段 2.5：插件系统、三大实用插件与体验升级（`v0.5.0-plugins`）

| 编号 | 状态 | 任务 | 负责 BOT | 说明 |
| :--- | :---: | :--- | :--- | :--- |
| **P01** | `[x]` | 插件系统底座 + 三大内置插件（划区英译中 / 划词问 Pinker / 暂存架） | 外部交接 + Swift 桌面与交互开发 + 审核优化 | 进程内原生插件框架、无痕 `streamStatelessLLM` 追问隔离、隐身/暂停统一中止收起、插件设置页权限同步刷新（PR #28 已审合入，258 项单测全绿） |
| **P02** | `[x]` | 像素级动态鼠标穿透 + 液态玻璃气泡 + Pinker 品牌统一 | 外部交接 + Swift 桌面与交互开发 + 审核优化 | 帧级 `AlphaMask` 穿透与窗口 resize 重居中、拖拽/摸头手势锁防卡死与 `deinit` 清理、254pt 液态玻璃气泡、改名 Pinker 并保留原数据/钥匙串路径兼容（PR #28 已审合入） |

### 阶段 3：三大安全工具、交叉审核与发布（M4）

| 编号 | 状态 | 任务 | 负责 BOT | 建议模型 | 验收标准 |
| :--- | :---: | :--- | :--- | :--- | :--- |
| **T14** | `[ ]` | 按类型整理桌面 + 事务撤销单测 | AI 记忆与核心引擎（核心）+ Swift 桌面与交互开发（弹窗） | GPT-6.2-Sol (`medium`) | `URLResourceValues` 过滤 iCloud/下载中/5 分钟内文件；Dry-Run 预览**仅允许点击确认**；事务撤销日志 + 撤销前哈希校验；通过中断与冲突回归单测 |
| **T15** | `[ ]` | 显式记信息 + 4 种窗口分屏 | Swift 桌面与交互开发 | GPT-6.2-Sol (`medium`) | `save_note` 防连击写笔记并秒入索引；`arrange_windows` 支持左半/右半/最大化/恢复 + AX/Cocoa 多屏负坐标换算 + 临时关闭 `AXEnhancedUserInterface` + 布局恢复 |
| **T16** | `[ ]` | 分阶段异构交叉代码审核 | 审核优化 | GPT-6.2-Astra (`high`) | 在 M0、M1+M2a、M2b+M3、插件升级、M4 等里程碑合入 `main` 前做独立审核与复跑验收 |
| **T17** | `[ ]` | 中英文 README、安装指南与 GitHub Releases 打包 | OpenCode 免费模型（文档）+ Swift 桌面与交互开发（打包） | DeepSeek V4.1 Flash Free | 输出中英文 README、首次「隐私与安全性 → 仍要打开」指引、开源协议，固定自签名打包发布并打 `v1.0.0` 标签 |

---

## 三、所有开发 BOT 通用交付铁律

1. **先查 GitHub 再造轮子**：实现小功能或系统技巧前，先核对已选开源参考（`openpets`、`agentpet`、`GRDB`、`betterwispr`、Rectangle 等）。
2. **先编译过单测再汇报**：任何代码提交前，必须在本机运行 `xcodebuild` / `swift test` 并确认通过，附简要结果。
3. **严禁越界修改目录**：双线并行时各自只改所属目录；需要改 `Sources/SharedProtocols/` 必须先协调。
4. **安全与隐私底线**：严禁将 API Key、用户聊天内容或浏览器标题写入日志或提交至 Git 仓库。
