import SwiftUI

struct MemoryBookView: View {
    @Bindable var model: MemoryBookModel

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            List {
                Section {
                    if model.hits.isEmpty {
                        Text(model.query.isEmpty ? "输入关键词后点搜索。" : "没有找到相关记忆。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.hits, id: \.documentID) { hit in
                            Button {
                                Task { await model.open(hit) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.title)
                                    Text("\(hit.kind.rawValue) · \(hit.relativePath)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("搜索结果")
                }

                if model.editingCore {
                    Section("你钉住的内容") {
                        TextEditor(text: $model.pinnedText)
                            .font(.body)
                            .frame(minHeight: 88)
                    }
                    Section("AI 摘要") {
                        TextEditor(text: $model.summaryText)
                            .font(.body)
                            .frame(minHeight: 88)
                    }
                } else if model.editingDocumentID != nil {
                    Section("记忆正文") {
                        TextEditor(text: $model.noteText)
                            .font(.body)
                            .frame(minHeight: 120)
                    }
                }

                Section("待确认提案") {
                    if model.proposals.isEmpty {
                        Text("目前没有待确认的改动。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.proposals, id: \.id) { proposal in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(proposal.reason)
                                HStack {
                                    Button("批准") { Task { await model.decide(proposal.id, .approve) } }
                                    Button("拒绝", role: .destructive) {
                                        Task { await model.decide(proposal.id, .reject) }
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("最近 AI 改动") {
                    if model.changes.isEmpty {
                        Text("最近没有可回滚的改动。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.changes, id: \.changeID) { change in
                            HStack {
                                Text(change.documentID)
                                    .lineLimit(1)
                                Spacer()
                                Button("回滚") { Task { await model.rollback(change.changeID) } }
                                    .disabled(change.revertedAt != nil)
                            }
                        }
                    }
                }

                Section {
                    Button("重建索引") { Task { await model.rebuild() } }
                    Button("在 Finder 中打开记忆目录") { model.revealInFinder() }
                    Button("一键清空所有记忆", role: .destructive) { model.requestClear() }
                } header: {
                    Text("维护")
                } footer: {
                    Text(model.uninstallNote)
                }
            }
            .listStyle(.inset)

            if !model.status.isEmpty {
                Divider()
                Text(model.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .confirmationDialog("清空所有记忆？", isPresented: $model.confirmClear) {
            Button("清空", role: .destructive) { Task { await model.confirmClearAll() } }
            Button("取消", role: .cancel) { model.confirmClear = false }
        } message: {
            Text("本地记忆文件和索引都会删掉，这个操作不能撤销。")
        }
        .task {
            await model.reloadProposals()
            await model.reloadChanges()
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField("搜索记忆", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.search() } }
            Button("搜索") { Task { await model.search() } }
            Spacer(minLength: 12)
            Button("打开核心印象") { Task { await model.openCore() } }
            Button("保存") { Task { await model.save() } }
                .disabled(!model.editingCore && model.editingDocumentID == nil)
                .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
