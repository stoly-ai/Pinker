import SwiftUI

struct MemoryBookView: View {
    @Bindable var model: MemoryBookModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索记忆", text: $model.query)
                Button("搜索") { Task { await model.search() } }
            }
            List(model.hits, id: \.documentID) { hit in
                Button {
                    Task { await model.open(hit) }
                } label: {
                    VStack(alignment: .leading) {
                        Text(hit.title).font(.body)
                        Text("\(hit.kind.rawValue) · \(hit.relativePath)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 120)
            if model.editingCore {
                Text("你钉住的内容").font(.headline)
                TextEditor(text: $model.pinnedText).frame(minHeight: 70)
                Text("AI 摘要").font(.headline)
                TextEditor(text: $model.summaryText).frame(minHeight: 70)
            } else if model.editingDocumentID != nil {
                Text("记忆正文").font(.headline)
                TextEditor(text: $model.noteText).frame(minHeight: 90)
            }
            HStack {
                Button("打开核心印象") { Task { await model.openCore() } }
                Button("保存") { Task { await model.save() } }
            }
            Text("变更提案").font(.headline)
            ForEach(model.proposals, id: \.id) { proposal in
                HStack {
                    Text(proposal.reason).lineLimit(2)
                    Button("批准") { Task { await model.decide(proposal.id, .approve) } }
                    Button("拒绝") { Task { await model.decide(proposal.id, .reject) } }
                }
            }
            Text("最近 AI 改动").font(.headline)
            ForEach(model.changes, id: \.changeID) { change in
                HStack {
                    Text(change.documentID).lineLimit(1)
                    Button("回滚") { Task { await model.rollback(change.changeID) } }
                        .disabled(change.revertedAt != nil)
                }
            }
            HStack {
                Button("重建索引") { Task { await model.rebuild() } }
                Button("在 Finder 中打开记忆目录") { model.revealInFinder() }
                Button("一键清空所有记忆") { model.requestClear() }
            }
            Text(model.uninstallNote).font(.caption).foregroundStyle(.secondary)
            Text(model.status).font(.callout)
        }
        .padding(12)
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
}
