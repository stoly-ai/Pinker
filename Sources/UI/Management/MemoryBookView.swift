import AppKit
import SwiftUI

struct MemoryBookView: View {
    @Bindable var model: MemoryBookModel

    private let pagePadding: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            searchBar
            tabPicker
            Divider()
            content
            statusBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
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

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text("记忆本")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                Text("PixelPet 自动记下的关于你、待办和知识点")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) {
                model.requestClear()
            } label: {
                Label("清空全部", systemImage: "trash")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, pagePadding)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索记忆、待办或知识点", text: $model.query)
                .textFieldStyle(.plain)
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        )
        .padding(.horizontal, pagePadding)
    }

    private var tabPicker: some View {
        Picker("", selection: $model.selectedTab) {
            ForEach(MemoryBookTab.allCases) { tab in
                Text(tabTitle(tab)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, pagePadding)
        .padding(.vertical, 14)
    }

    private func tabTitle(_ tab: MemoryBookTab) -> String {
        switch tab {
        case .aboutMe: return "关于我 \(model.aboutMeEntries.count)"
        case .todos: return "待办 \(model.todos.count)"
        case .reviewCards: return "复习卡 \(model.reviewCards.count)"
        }
    }

    @ViewBuilder
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                switch model.selectedTab {
                case .aboutMe: aboutMeContent
                case .todos: todosContent
                case .reviewCards: reviewCardsContent
                }
            }
            .padding(.horizontal, pagePadding)
            .padding(.vertical, 16)
        }
    }

    @ViewBuilder
    private var aboutMeContent: some View {
        addRow(placeholder: "补充一条关于你的信息…", text: $model.newAboutMeText) {
            Task { await model.addAboutMe() }
        }

        HStack {
            Spacer()
            Button {
                Task { await model.undoLastConsolidation() }
            } label: {
                Label("撤销上次整理", systemImage: "arrow.uturn.backward")
                    .font(.callout)
            }
            .buttonStyle(.link)
        }

        if model.filteredAboutMe.isEmpty {
            emptyState(
                icon: "person.crop.circle.badge.questionmark",
                title: "还没有关于你的记录",
                detail: "聊几句后，PixelPet 会自动把偏好和习惯整理到这里。"
            )
        } else {
            ForEach(model.filteredAboutMe) { entry in
                aboutMeCard(entry)
            }
        }
    }

    @ViewBuilder
    private func aboutMeCard(_ entry: AboutMeEntryView) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "person.text.rectangle")
                .font(.system(size: 14))
                .foregroundStyle(.tint)
                .frame(width: 22)

            if model.editingAboutMeID == entry.id {
                TextField("", text: $model.editingAboutMeText)
                    .textFieldStyle(.roundedBorder)
                Button("保存") { Task { await model.saveEditAboutMe() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("取消") { model.cancelEditAboutMe() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Text(entry.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("编辑") { model.beginEditAboutMe(entry) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                Button("删除", role: .destructive) {
                    Task { await model.deleteAboutMe(entry.id) }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .cardSurface()
    }

    @ViewBuilder
    private var todosContent: some View {
        addRow(placeholder: "添加一条待办备忘…", text: $model.newTodoTitle) {
            Task { await model.addTodo() }
        }

        if model.filteredTodos.isEmpty {
            emptyState(
                icon: "checklist",
                title: "目前没有待办",
                detail: "聊天里说“明天提醒我……”就会自动收进来。"
            )
        } else {
            ForEach(model.filteredTodos) { todo in
                HStack(spacing: 10) {
                    Button {
                        Task { await model.toggleTodo(todo.id) }
                    } label: {
                        Image(systemName: todo.isCompleted ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 16))
                            .foregroundStyle(todo.isCompleted ? Color.green : Color.secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(todo.title)
                            .strikethrough(todo.isCompleted)
                            .foregroundStyle(todo.isCompleted ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let dueAt = todo.dueAt {
                            Label {
                                Text(dueAt, style: .relative)
                            } icon: {
                                Image(systemName: "clock")
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Button("删除", role: .destructive) {
                        Task { await model.deleteTodo(todo.id) }
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
                .cardSurface()
            }
        }
    }

    @ViewBuilder
    private var reviewCardsContent: some View {
        if model.filteredReviewCards.isEmpty {
            emptyState(
                icon: "graduationcap",
                title: "还没有复习卡片",
                detail: "围绕一个知识点继续追问时，会自动收成复习卡。"
            )
        } else {
            ForEach(model.filteredReviewCards) { card in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Label(card.topic, systemImage: "graduationcap")
                            .font(.headline)
                            .labelStyle(.titleAndIcon)
                        Spacer()
                        reviewBadge(card)
                    }
                    Text(card.prompt)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        if !card.mastered {
                            Button("已掌握，不再考") {
                                Task { await model.markReviewMastered(card.id) }
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                        }
                        Spacer()
                        Button("删除", role: .destructive) {
                            Task { await model.deleteReviewCard(card.id) }
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                }
                .cardSurface()
            }
        }
    }

    @ViewBuilder
    private func reviewBadge(_ card: ReviewCardView) -> some View {
        if card.mastered {
            Text("已掌握")
                .font(.caption)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.green.opacity(0.14)))
                .foregroundStyle(.green)
        } else {
            Text(card.nextReviewAt, style: .date)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func addRow(placeholder: String, text: Binding<String>, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "plus.circle.fill")
                .foregroundStyle(.tint)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .onSubmit(action)
            Button("添加", action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        )
    }

    private func emptyState(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 46)
    }

    @ViewBuilder
    private var statusBar: some View {
        if !model.status.isEmpty {
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text(model.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, pagePadding)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
    }
}

private extension View {
    func cardSurface() -> some View {
        padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07))
            )
    }
}
