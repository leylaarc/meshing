import Foundation
import Network

/// Starts the vendored Arti client and hands back a session that can only
/// leave through its SOCKS port. If Tor is not ready, this throws. It does
/// not open a clearnet connection instead.
public enum TorMint {
    public static func session() async throws -> URLSession {
        try await Gate.shared.session()
    }
}

private actor Gate {
    static let shared = Gate()

    private static let port: UInt16 = 39051
    private var session: URLSession?

    func session() async throws -> URLSession {
        if let session { return session }
        let ready = try await bootstrap()
        session = ready
        return ready
    }

    private func bootstrap() async throws -> URLSession {
        let directory = try Self.dataDirectory()
        let code = await Task.detached {
            directory.withCString { arti_start($0, Gate.port) }
        }.value
        // 0 started. -1 is already running from an earlier call.
        guard code == 0 || code == -1 else { throw TorMintError.unavailable }
        // arti_start returns once the runtime is spawned. The SOCKS port opens after bootstrap.
        guard await Self.socksAccepts(port: Gate.port, timeout: 75) else { throw TorMintError.unavailable }
        return try Self.makeSession(port: Gate.port)
    }

    private static func dataDirectory() throws -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("meshing-tor", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.path
    }

    private static func socksAccepts(port: UInt16, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await probeOnce(port: port) { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    private static func probeOnce(port: UInt16) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let address = IPv4Address("127.0.0.1") else { return false }
        let connection = NWConnection(host: .ipv4(address), port: nwPort, using: .tcp)
        return await withCheckedContinuation { continuation in
            let box = ResumeBox()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.resume(continuation, with: true)
                    connection.cancel()
                case .failed, .cancelled:
                    box.resume(continuation, with: false)
                default:
                    break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                box.resume(continuation, with: false)
                connection.cancel()
            }
        }
    }

    private static func makeSession(port: UInt16) throws -> URLSession {
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let address = IPv4Address("127.0.0.1") else { throw TorMintError.unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let endpoint = NWEndpoint.hostPort(host: .ipv4(address), port: nwPort)
        var proxy = ProxyConfiguration(socksv5Proxy: endpoint)
        proxy.allowFailover = false
        configuration.proxyConfigurations = [proxy]
        return URLSession(configuration: configuration)
    }
}

private enum TorMintError: Error {
    case unavailable
}

@_silgen_name("arti_start")
private func arti_start(_ dataDir: UnsafePointer<CChar>, _ socksPort: UInt16) -> Int32

/// NWConnection can call its handler more than once. The continuation takes the first result.
private final class ResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func resume(_ continuation: CheckedContinuation<Bool, Never>, with value: Bool) {
        lock.lock()
        let first = !resumed
        resumed = true
        lock.unlock()
        if first { continuation.resume(returning: value) }
    }
}
