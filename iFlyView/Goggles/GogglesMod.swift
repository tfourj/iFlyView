import Combine
import Foundation

/// Finds out whether the iFlyView mod runs on the goggles, by asking it every few seconds. A mod that is installed but
/// not started can't answer, so it looks the same as a missing one. Call from the main thread.
final class GogglesMod: ObservableObject {
    enum Status { case checking, running, silent }

    @Published private(set) var status = Status.checking

    /// The mod answers within half a second. This leaves time for a second try.
    private static let patience = Duration.seconds(5)
    private let display: GogglesDisplay
    private var task: Task<Void, Never>?

    init(display: GogglesDisplay) { self.display = display }

    /// Asks while the goggles are connected in Stream mode.
    func setAsking(_ isAsking: Bool) {
        guard isAsking != (task != nil) else { return }
        task?.cancel()
        task = nil
        status = .checking
        guard isAsking else { return }
        display.forgetAnswer()
        let start = ContinuousClock.now
        task = Task { @MainActor [weak self] in
            var lastAsked: ContinuousClock.Instant?
            while !Task.isCancelled {
                guard let self else { return }
                if lastAsked.map({ .now - $0 >= .seconds(2) }) ?? true {
                    lastAsked = .now
                    display.askMod()
                }
                update(since: start)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func update(since start: ContinuousClock.Instant) {
        let new: Status
        if let answer = display.lastAnswer, .now - answer < Self.patience {
            new = .running
        } else if display.isBusy || .now - start < Self.patience {
            return      // a transfer reports problems itself
        } else {
            new = .silent
        }
        guard new != status else { return }
        status = new
        AppLog.write("iFlyView mod: \(new == .running ? "running" : "no answer")")
    }
}
