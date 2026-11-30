# PixelPet（暂定名）

一款面向 **macOS 14+** 的纯原生 Swift 开源 AI 像素桌宠（非商业化、纯本地优先 Demo）：

- **AI 长期记忆陪伴**：本地可读 Markdown 记忆库 + SQLite 双列中文检索，支持当日对话即时回忆与可控空闲整理。
- **桌面互动**：点击、摸头、拖动；17 个动作会跟着当前软件和空闲切换。点角色打开文字聊天。贴边躲藏、语音对话和全局快捷键已取消。
- **1 个 Key 开箱**：云端大模型或本机 Ollama，密钥只进本机钥匙串。中文记忆检索走本机。

## 项目文档

- [V1.1 产品需求与技术架构方案](docs/pixel-pet-v1.1-prd-tech-spec.md)
- [V1 任务拆解与并行分工清单](docs/TASKS.md)
- [Git 分支管理与协作规范](docs/GIT_WORKFLOW.md)

## 当前状态

- 处于 **M0 启动阶段**（仓库开发期暂设为私有，待 V1 完成后再切换公开）。
- 目标环境：macOS 14+，Xcode / Swift，非沙盒应用（通过 GitHub Releases 分发）。

## 开源协议

本项目代码采用 [MIT License](LICENSE) 开源。
