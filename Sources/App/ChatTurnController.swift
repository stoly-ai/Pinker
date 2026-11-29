import Foundation

/// 一轮对话：没配模型就只弹引导；思考和说话结束后把桌宠放回被打断前的样子。
@MainActor
final class ChatTurnController {
    var incognito: () -> Bool = { false }
    var needsOnboarding: () -> Bool = { false }
    var onNeedsOnboarding: () -> Void = {}
    var onVisibleText: (String) -> Void = { _ in }
    var onAudible: (Bool) -> Void = { _ in }
    var send: (PetStateEvent) -> Void = { _ in }
    private let reply: (String, Bool) -> AsyncThrowingStream<LLMOutputChunk, Error>
    private let tts: StreamingTTSQueue
    private var task: Task<Void, Never>?
    private var interactionID: UUID?
    private var streamDone = false
    private var generation = 0

    init(tts: StreamingTTSQueue, reply: @escaping (String, Bool) -> AsyncThrowingStream<LLMOutputChunk, Error>) {
        self.tts = tts
        self.reply = reply
        tts.onAudibleChange = { [weak self] audible in
            guard let self else { return }
            if audible, let interactionID = self.interactionID {
                self.send(.aiPhaseChanged(interactionID: interactionID, phase: .speaking))
            }
            self.onAudible(audible)
            self.finishIfQuiet()
        }
    }

    func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if needsOnboarding() {
            onNeedsOnboarding()
            return
        }
        cancel()
        let token = generation
        let incognito = incognito()
        let id = UUID()
        interactionID = id
        streamDone = false
        send(.aiPhaseChanged(interactionID: id, phase: .thinking))
        onVisibleText("")
        task = Task { [weak self] in
            await self?.run(text: trimmed, incognito: incognito, token: token)
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        tts.interrupt()
        endInteraction()
    }

    func waitUntilIdle() async {
        await task?.value
        await tts.waitUntilIdle()
        finishIfQuiet()
    }

    private func run(text: String, incognito: Bool, token: Int) async {
        var visible = ""
        do {
            for try await chunk in reply(text, incognito) {
                if token != generation { return }
                guard case .text(let piece) = chunk else { continue }
                visible += piece
                onVisibleText(visible)
                tts.consume(piece)
            }
        } catch is CancellationError {
            guard token == generation else { return }
            tts.interrupt()
            endInteraction()
            return
        } catch {
            if token != generation { return }
            let message = (error as? LocalizedError)?.errorDescription ?? "这次没能说完"
            onVisibleText(message)
        }
        if token != generation { return }
        tts.finish()
        streamDone = true
        await tts.waitUntilIdle()
        if token != generation { return }
        finishIfQuiet()
    }

    private func finishIfQuiet() {
        guard streamDone, !tts.isBusy else { return }
        endInteraction()
    }

    private func endInteraction() {
        streamDone = false
        if let interactionID {
            send(.aiInteractionEnded(interactionID: interactionID))
            self.interactionID = nil
        }
    }
}
