# PixelPet Git 分支管理与版本发布规范

## 1. 仓库与分支结构

- **远端仓库**：`https://github.com/stoly-ai/PixelPet`（开发期暂设为私有，V1 完成后由用户决定公开）
- **本地共享目录**：`/Users/fx/OpenBot/Shared/PixelPet`

| 分支 | 定位 | 保护与合入规则 |
| :--- | :--- | :--- |
| **`main`** | 稳定发布分支 | **禁止直接提交**；仅接受经过 `审核优化` Code Review 且编译/单测全绿的 `develop → main` PR；每次里程碑合入后打版本 Tag |
| **`develop`** | 日常开发集成分支 | 接收各个功能分支的 PR（推荐使用 Squash Merge 保持历史整洁） |
| **`feat/<task>-<slug>`** | 功能开发分支 | 从 `develop` 切出，对应 `TASKS.md` 中的单个任务，合入 `develop` 后删除 |
| **`fix/<slug>`** | 缺陷修复分支 | 从 `develop`（或紧急热修从 `main`）切出，修复并补单测后提 PR |
| **`docs/<slug>`** | 纯文档更新分支 | 文档、README、架构规范修订 |

### 任务分支命名示例
- `feat/t01-project-scaffold`
- `feat/t02-m0-desktop-poc`
- `feat/t04-m0-fts5-golden`
- `feat/t06-side-hide-peek`
- `feat/t09-markdown-memory-index`

---

## 2. 提交信息规范（Conventional Commits）

格式：`<type>(<scope>): <简明中文或英文说明>`

常用 `type`：
- `feat`：新功能（如 `feat(overlay): 实现侧边躲藏与随机探头动画`）
- `fix`：修 Bug（如 `fix(fts5): 修正 bm25 负数排序符号`）
- `test`：补充或调整测试
- `refactor`：重构（不改变外部行为）
- `docs`：文档更新
- `chore`：工程脚本、依赖或打包配置

---

## 3. 版本号与里程碑 Tag 规范（SemVer）

在 `main` 分支按里程碑打 Tag：
- `v0.1.0-m0`：M0 实机技术验证通过
- `v0.2.0-m1`：M1 桌宠本体、Petdex 宠物包、侧边探头与状态机完成
- `v0.3.0-m2`：M2a/M2b 对话、当日即时记忆与流式语音闭环完成
- `v0.4.0-m3`：M3 可控睡眠整理与记忆本完成
- `v1.0.0`：M4 三大安全工具、单元测试与首个 GitHub Release 发布

---

## 4. 多 BOT 协作与推送说明

1. **双线隔离**：`Swift 桌面与交互开发` 与 `AI 记忆与核心引擎` 各自在自己的 `feat/*` 分支开发，互不直接提交到对方分支或 `main`。
2. **PR 与审核**：小任务完成并通过本地 `xcodebuild` / `swift test` 后，提 PR 到 `develop`；每个里程碑节点由 `审核优化` 审查后合并到 `main`。
3. **远端同步方式**：当前已连通 GitHub MCP（以 `stoly-ai` 身份），涉及远端建分支、提 PR、管理 Issue 优先通过 GitHub 集成工具或由总控统一同步；如后续本机配置了 SSH 密钥 / `gh` CLI，也可直接 `git push`。
