import SwiftUI

struct MemoryBookView: View {
    @Bindable var model: MemoryBookModel

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            Picker("", selection: $model.selectedTab) {
                ForEach(MemoryBookTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            Group {
                switch model.selectedTab {
                case .aboutMe: aboutMeList
                case .todos: todosList
                case .reviewCards: reviewCardsList
                }
            }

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
            await model.loadAll()
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            TextField("搜索记忆、待办或知识点", text: $model.query)
                .textFieldStyle(.roundedBorder)
            Button("清空", role: .destructive) { model.requestClear() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var aboutMeList: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    TextField("补充一条关于你的信息…", text: $model.newAboutMeText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await model.addAboutMe() } }
                    Button("添加") { Task { await model.addAboutMe() } }
                        .disabled(model.newAboutMeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                HStack {
                    Spacer()
                    Button("撤销上次整理") { Task { await model.undoLastConsolidation() } }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }

            Section {
                if model.filteredAboutMe.isEmpty {
                    Text("还没有关于你的记录，聊几句后会自动整理。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.filteredAboutMe) { entry in
                        if model.editingAboutMeID == entry.id {
                            HStack(spacing: 8) {
                                TextField("", text: $model.editingAboutMeText)
                                    .textFieldStyle(.roundedBorder)
                                Button("保存") { Task { await model.saveEditAboutMe() } }
                                Button("取消") { model.editingAboutMeID = nil }
                            }
                        } else {
                            HStack(spacing: 8) {
                                Text(entry.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button("编辑") { model.beginEditAboutMe(entry) }
                                    .buttonStyle(.borderless)
                                Button("删除", role: .destructive) {
                                    Task { await model.deleteAboutMe(entry.id) }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private var todosList: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    TextField("添加一条待办备忘…", text: $model.newTodoTitle)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await model.addTodo() } }
                    Button("添加") { Task { await model.addTodo() } }
                        .disabled(model.newTodoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section {
                if model.filteredTodos.isEmpty {
                    Text("目前没有待办备忘。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.filteredTodos) { todo in
                        HStack(spacing: 10) {
                            Button {
                                Task { await model.toggleTodo(todo.id) }
                            } label: {
                                Image(systemName: todo.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(todo.isCompleted ? .green : .secondary)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(todo.title)
                                    .strikethrough(todo.isCompleted)
                                    .foregroundStyle(todo.isCompleted ? .secondary : .primary)
                                if let dueAt = todo.dueAt {
                                    Text(dueAt, style: .relative)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button("删除", role: .destructive) {
                                Task { await model.deleteTodo(todo.id) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private var reviewCardsList: some View {
        List {
            if model.filteredReviewCards.isEmpty {
                Text("还没有复习卡片，认真追问新知识时会自动收进来。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.filteredReviewCards) { card in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(card.topic)
                                .font(.headline)
                            Spacer()
                            if card.mastered {
                                Text("已掌握")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(card.nextReviewAt, style: .date)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(card.prompt)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            if !card.mastered {
                                Button("已掌握（不再考）") {
                                    Task { await model.markReviewMastered(card.id) }
                                }
                                .buttonStyle(.borderless)
                            }
                            Button("删除", role: .destructive) {
                                Task { await model.deleteReviewCard(card.id) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.inset)
    }
}
