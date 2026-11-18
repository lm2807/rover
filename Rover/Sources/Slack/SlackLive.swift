import Foundation

/// A WebSocket to the rover-slack Worker, open while Rover is running (Mac) or in front (iPhone).
/// The Worker says "hello" when it connects and "changed" whenever a Slack task does; both call
/// `onChange`, so Rover fetches its Slack tasks, catching up on anything missed while it wasn't
/// connected. A lost connection is retried, waiting longer each time (up to a minute).
@MainActor
final class SlackLive {
    var onChange: (() -> Void)?

    private var request: URLRequest?
    private var loop: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    /// Connects, unless it's already connected (or connecting) with this request.
    func start(_ request: URLRequest) {
        guard loop == nil || self.request != request else { return }
        stop()
        self.request = request
        loop = Task { [weak self] in await self?.run(request) }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        request = nil
    }

    private func run(_ request: URLRequest) async {
        var wait: Double = 2
        while !Task.isCancelled {
            let socket = URLSession.shared.webSocketTask(with: request)
            self.socket = socket
            socket.resume()
            // Keeps the connection from being closed as idle; the Worker answers "pong" without waking up.
            let pinger = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    try? await socket.send(.string("ping"))
                }
            }
            do {
                while !Task.isCancelled {
                    if case .string(let text) = try await socket.receive(), text != "pong" {
                        wait = 2
                        onChange?()
                    }
                }
            } catch {}
            pinger.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 2, 60)
        }
    }
}
