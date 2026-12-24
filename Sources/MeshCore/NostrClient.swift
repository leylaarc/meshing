import Foundation

/// Talks to the same public relays BitChat uses for gift wraps.
/// One subscription asks for kind 1059 events addressed to this phone.
public final class NostrClient: NSObject, URLSessionWebSocketDelegate {
    public static let defaultRelays = [
        URL(string: "wss://relay.damus.io")!,
        URL(string: "wss://nos.lol")!,
        URL(string: "wss://relay.primal.net")!,
        URL(string: "wss://offchain.pub")!
    ]

    public var onGiftWrap: ((NostrEvent) -> Void)?
    public var onPublished: ((String) -> Void)?
    public var onRejected: ((String) -> Void)?

    private let relays: [URL]
    private let queue = OperationQueue()
    private let timers = DispatchQueue(label: "meshing.nostr.timer")
    private var session: URLSession!
    private var tasks: [String: URLSessionWebSocketTask] = [:]
    private var open: Set<String> = []
    private var pending: [String] = []
    /// Sent, and not yet accepted or rejected. A dead socket puts these back in `pending`.
    private var inflight: [String: String] = [:]
    private var seen: [String] = []
    private var seenSet = Set<String>()
    private var pubkey = ""
    private var since = 0
    private var retry: TimeInterval = 2
    private var started = false
    private var reconnecting = false

    public init(relays: [URL] = NostrClient.defaultRelays) {
        self.relays = relays
        super.init()
        queue.maxConcurrentOperationCount = 1
        queue.name = "meshing.nostr"
        session = URLSession(configuration: .default, delegate: self, delegateQueue: queue)
    }

    public func start(watching publicKeyHex: String) {
        queue.addOperation { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.pubkey = publicKeyHex.lowercased()
            self.since = Int(Date().timeIntervalSince1970) - 3 * 24 * 60 * 60
            self.connectAll()
            self.armPing()
        }
    }

    /// Drops stale sockets and subscribes again. Opening the app is what wakes a dead Wi-Fi connection.
    public func nudge() {
        queue.addOperation { [weak self] in
            guard let self, self.started else { return }
            for task in self.tasks.values {
                task.cancel(with: .goingAway, reason: nil)
            }
            self.tasks.removeAll()
            self.open.removeAll()
            for frame in self.inflight.values {
                self.enqueue(frame)
            }
            self.inflight.removeAll()
            self.reconnecting = false
            self.connectAll()
        }
    }

    public func publish(_ event: NostrEvent) {
        guard let frame = event.relayFrame() else { return }
        queue.addOperation { [weak self] in
            self?.send(frame)
        }
    }

    public func stop() {
        queue.addOperation { [weak self] in
            guard let self else { return }
            self.started = false
            for task in self.tasks.values {
                task.cancel(with: .goingAway, reason: nil)
            }
            self.tasks.removeAll()
            self.open.removeAll()
        }
    }

    private func connectAll() {
        guard started else { return }
        for url in relays where tasks[url.absoluteString] == nil {
            let task = session.webSocketTask(with: url)
            tasks[url.absoluteString] = task
            task.resume()
            listen(task, url: url.absoluteString)
        }
    }

    private func listen(_ task: URLSessionWebSocketTask, url: String) {
        task.receive { [weak self] result in
            self?.queue.addOperation {
                guard let self, self.tasks[url] === task else { return }
                switch result {
                case .success(let message):
                    self.receive(message)
                    self.listen(task, url: url)
                case .failure:
                    self.drop(url, task: task)
                }
            }
        }
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) {
        let data: Data?
        switch message {
        case .string(let text):
            data = text.data(using: .utf8)
        case .data(let bytes):
            data = bytes
        @unknown default:
            data = nil
        }
        guard let data,
              let frame = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let kind = frame.first as? String else { return }
        if kind == "EVENT", frame.count >= 3, let object = frame[2] as? [String: Any], let event = parse(object) {
            remember(event)
        } else if kind == "OK", frame.count >= 3, let id = frame[1] as? String {
            inflight[id] = nil
            if (frame[2] as? Bool) == true {
                let accepted = onPublished
                DispatchQueue.main.async { accepted?(id) }
            } else {
                let rejected = onRejected
                DispatchQueue.main.async { rejected?(id) }
            }
        }
    }

    private func remember(_ event: NostrEvent) {
        guard event.kind == 1059, !seenSet.contains(event.id) else { return }
        seen.append(event.id)
        seenSet.insert(event.id)
        if seen.count > 2_000 {
            seenSet.remove(seen.removeFirst())
        }
        let deliver = onGiftWrap
        DispatchQueue.main.async {
            deliver?(event)
        }
    }

    private func parse(_ object: [String: Any]) -> NostrEvent? {
        guard let id = object["id"] as? String,
              let pubkey = object["pubkey"] as? String,
              let createdAt = object["created_at"] as? NSNumber,
              let kind = object["kind"] as? NSNumber,
              let content = object["content"] as? String,
              let signature = object["sig"] as? String else { return nil }
        let tags = (object["tags"] as? [[Any]])?.compactMap { tag -> [String]? in
            let strings = tag.compactMap { $0 as? String }
            return strings.count == tag.count ? strings : nil
        } ?? []
        return NostrEvent(
            id: id,
            pubkey: pubkey,
            createdAt: createdAt.intValue,
            kind: kind.intValue,
            tags: tags,
            content: content,
            signature: signature
        )
    }

    private func send(_ frame: String) {
        let sockets = open.compactMap { tasks[$0] }
        guard !sockets.isEmpty else {
            enqueue(frame)
            return
        }
        rememberInflight(frame)
        for task in sockets {
            write(frame, on: task)
        }
    }

    private func enqueue(_ frame: String) {
        guard !pending.contains(frame) else { return }
        pending.append(frame)
    }

    private func rememberInflight(_ frame: String) {
        guard let id = eventID(in: frame) else { return }
        inflight[id] = frame
    }

    private func write(_ frame: String, on task: URLSessionWebSocketTask) {
        task.send(.string(frame)) { [weak self] error in
            guard let self, error != nil else { return }
            self.queue.addOperation {
                guard let url = task.originalRequest?.url?.absoluteString else { return }
                self.drop(url, task: task)
            }
        }
    }

    private func eventID(in frame: String) -> String? {
        guard let data = frame.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [Any],
              (items.first as? String) == "EVENT",
              let object = items.dropFirst().first as? [String: Any],
              let id = object["id"] as? String else { return nil }
        return id
    }

    private func subscribe(on task: URLSessionWebSocketTask) {
        let filter: [String: Any] = [
            "kinds": [1059],
            "#p": [pubkey],
            "since": since,
            "limit": 200
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", "meshing", filter], options: [.withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func scheduleReconnect() {
        guard started, !reconnecting else { return }
        reconnecting = true
        let delay = retry
        retry = min(retry * 2, 60)
        timers.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.queue.addOperation {
                guard let self else { return }
                self.reconnecting = false
                self.connectAll()
            }
        }
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard let url = webSocketTask.originalRequest?.url?.absoluteString else { return }
        open.insert(url)
        retry = 2
        subscribe(on: webSocketTask)
        let queued = pending
        pending.removeAll()
        for frame in queued {
            rememberInflight(frame)
            write(frame, on: webSocketTask)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let url = task.originalRequest?.url?.absoluteString else { return }
        drop(url, task: task)
    }

    private func drop(_ url: String, task: URLSessionTask) {
        guard tasks[url] === task else { return }
        tasks[url] = nil
        open.remove(url)
        if open.isEmpty {
            for frame in inflight.values {
                enqueue(frame)
            }
            inflight.removeAll()
        }
        scheduleReconnect()
    }

    private func armPing() {
        timers.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.queue.addOperation {
                guard let self, self.started else { return }
                for (url, task) in self.tasks where self.open.contains(url) {
                    task.sendPing { [weak self] error in
                        guard error != nil, let self else { return }
                        self.queue.addOperation {
                            self.drop(url, task: task)
                        }
                    }
                }
                self.armPing()
            }
        }
    }
}
