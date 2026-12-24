#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Optional transport for CI runtimes without a functioning WatchConnectivity daemon.
/// A test runner moves these packets between two disposable simulator containers.
/// Use the same Codable packets and request handler as WCSession. No network listener.
@MainActor enum SimulatorWire {
    static let enabled = CommandLine.arguments.contains("--packet-test")
    private static func file(_ name: String) -> URL {
        FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent(name)
    }

    #if os(iOS)
    static func publish(_ packet: WatchPacket) {
        if packet.fixture || !packet.connected {
            try? packet.encodedForTransfer()?.write(to:file("context"),options:.atomic)
        }
    }
    static func receiveOnPhone() async {
        while !Task.isCancelled {
            do { try await Task.sleep(nanoseconds:100_000_000) } catch { return }
            guard let data = try? Data(contentsOf:file("request")) else { continue }
            try? FileManager.default.removeItem(at:file("request"))
            PhoneWatch.shared.receive(data) { response in
                Task { @MainActor in try? response.write(to:file("response"),options:.atomic) }
            }
        }
    }
    #elseif os(watchOS)
    static func context() -> WatchPacket? {
        guard let data = try? Data(contentsOf:file("context")),
              let packet = try? JSONDecoder().decode(WatchPacket.self,from:data),
              packet.fixture || !packet.connected else { return nil }
        return packet
    }
    static func sendOnWatch(_ request: Data) async -> Data? {
        do {
            try request.write(to:file("request"),options:.atomic)
            for _ in 0..<145 {
                try await Task.sleep(nanoseconds:100_000_000)
                if let data = try? Data(contentsOf:file("response")) {
                    try FileManager.default.removeItem(at:file("response"))
                    return data
                }
            }
        } catch {}
        return nil
    }
    #endif
}
#endif
