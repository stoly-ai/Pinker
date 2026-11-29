import SwiftUI

struct KeyOnboardingSheet: View {
    @Bindable var model: ModelSettingsModel
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("要聊天的话，先选一个模型").font(.headline)
            Text("后藤一里已经在桌面上。不填也可以先玩，填好后再开始对话。")
                .foregroundStyle(.secondary)
            Picker("厂商", selection: $model.preset) {
                ForEach(LLMProviderPreset.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .onChange(of: model.preset) { _, preset in model.apply(preset: preset) }
            TextField("Base URL", text: $model.baseURL)
            TextField("Model", text: $model.modelName)
            SecureField("API Key", text: $model.keyField)
            HStack {
                Button("自动探测本地 Ollama") { Task { await model.detectOllama() } }
                Button("测试连接") { Task { await model.testConnection() } }
            }
            Text(model.status).font(.callout)
            HStack {
                Button("稍后再说", action: onClose)
                Button("保存并继续") {
                    try? model.save()
                    onClose()
                }
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}
