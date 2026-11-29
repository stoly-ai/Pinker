import Foundation

/// One text turn. Thinking starts immediately; a short speaking phase marks the reply, then the pet returns.
@MainActor
final class ChatTurnController {
    var incognito: () -> Bool = { false }
    var needsOnboarding: () -> Bool = { false }
    var onNeedsOnboarding: () -> Void = {}
    var onVisibleText: (String) -> Void = { _ in }
    var onAudible: (Bool) -> Void = { _ in }
    var onFailure: () -> Void = {}
    var send: (PetStateEvent) -> Void = { _ in }
    var speakingHold: Duration = .seconds(2.5)
    private let reply: (String, Bool) -> AsyncThrowingStream<LLMOutputChunk, Error>
    private var task: Task<Void, Never>?
    private var interactionID: UUID?
    private var generation = 0

    init(reply: @escaping (String, Bool) -> AsyncThrowingStream<LLMOutputChunk, Error>) {
        self.reply = reply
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
        endInteraction()
    }

    func waitUntilIdle() async {
        await task?.value
    }

    private func run(text: String, incognito: Bool, token: Int) async {
        var visible = ""
        do {
            for try await chunk in reply(text, incognito) {
                if token != generation { return }
                guard case .text(let piece) = chunk else { continue }
                visible += piece
                onVisibleText(visible)
            }
        } catch is CancellationError {
            guard token == generation else { return }
            endInteraction()
            return
        } catch {
            if token != generation { return }
            let message = (error as? LocalizedError)?.errorDescription ?? "这次没能说完"
            onVisibleText(message)
            onFailure()
            endInteraction()
            return
        }
        if token != generation { return }
        if !visible.isEmpty, let interactionID {
            send(.aiPhaseChanged(interactionID: interactionID, phase: .speaking))
            do { try await Task.sleep(for: speakingHold) }
            catch { return }
            if token != generation { return }
        }
        endInteraction()
    }

    private func endInteraction() {
        if let interactionID {
            send(.aiInteractionEnded(interactionID: interactionID))
            self.interactionID = nil
        }
    }
}
