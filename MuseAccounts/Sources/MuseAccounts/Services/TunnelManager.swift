import Combine
import Foundation
import Network

enum TunnelRuntimeState: Equatable {
    case stopped
    case connecting
    case connected
    case error(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isConnecting: Bool {
        if case .connecting = self { return true }
        return false
    }

    var statusText: String {
        switch self {
        case .stopped: return "Stopped"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .error(let msg): return msg
        }
    }
}

struct TailscaleExitNode: Identifiable, Equatable {
    let id: String
    let hostName: String
    let dnsName: String
    let ip: String
    let locationLabel: String
    let isOnline: Bool
    let isActive: Bool
}

@MainActor
final class TunnelManager: ObservableObject {
    static let shared = TunnelManager()

    @Published private(set) var tunnelStates: [UUID: TunnelRuntimeState] = [:]
    @Published private(set) var tailscaleAvailable: Bool = false
    @Published private(set) var tailscaleExitNodes: [TailscaleExitNode] = []
    @Published private(set) var activeTailscaleExitNodeID: String?
    @Published private(set) var tailscaleStatusMessage: String?

    private var processes: [UUID: Process] = [:]
    private var errorBuffers: [UUID: String] = [:]

    private init() {}

    func state(for id: UUID) -> TunnelRuntimeState {
        tunnelStates[id] ?? .stopped
    }

    func startTunnel(_ config: SSHTunnelConfig) async -> Bool {
        if let existing = processes[config.id], existing.isRunning {
            tunnelStates[config.id] = .connected
            return true
        }

        stopTunnel(id: config.id)
        tunnelStates[config.id] = .connecting
        errorBuffers[config.id] = ""

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")

        var args: [String] = [
            "-N",
            "-D", "127.0.0.1:\(config.localSocksPort)",
            "-p", "\(config.sshPort)",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "ConnectTimeout=8",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "BatchMode=yes"
        ]
        if let keyPath = config.identityFilePath?.trimmingCharacters(in: .whitespacesAndNewlines), !keyPath.isEmpty {
            let expanded = NSString(string: keyPath).expandingTildeInPath
            args.append(contentsOf: ["-i", expanded])
        }
        args.append("\(config.username)@\(config.host)")
        proc.arguments = args

        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice

        let tunnelID = config.id
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                self?.errorBuffers[tunnelID, default: ""] += text
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            errPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.processes.removeValue(forKey: tunnelID)
                if terminated.terminationStatus != 0 && self.tunnelStates[tunnelID] != .stopped {
                    let msg = self.errorBuffers[tunnelID]?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: .newlines)
                        .last ?? "SSH exited (\(terminated.terminationStatus))"
                    self.tunnelStates[tunnelID] = .error(String(msg.prefix(64)))
                } else if self.tunnelStates[tunnelID] != .stopped {
                    self.tunnelStates[tunnelID] = .stopped
                }
            }
        }

        do {
            try proc.run()
            processes[config.id] = proc
        } catch {
            tunnelStates[config.id] = .error(error.localizedDescription)
            return false
        }

        // Poll up to ~4.5s for local SOCKS5 port to start listening.
        for _ in 0..<18 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !proc.isRunning {
                return false
            }
            if await isLocalPortOpen(port: config.localSocksPort) {
                tunnelStates[config.id] = .connected
                return true
            }
        }

        if proc.isRunning {
            tunnelStates[config.id] = .connected
            return true
        }
        return false
    }

    func stopTunnel(id: UUID) {
        tunnelStates[id] = .stopped
        if let proc = processes.removeValue(forKey: id) {
            if proc.isRunning {
                proc.terminate()
            }
        }
    }

    func stopAllTunnels() {
        for (id, proc) in processes {
            tunnelStates[id] = .stopped
            if proc.isRunning {
                proc.terminate()
            }
        }
        processes.removeAll()
    }

    private func isLocalPortOpen(port: UInt16) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { continuation in
            let conn = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: nwPort, using: .tcp)
            final class ResumeBox: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func finish(_ cont: CheckedContinuation<Bool, Never>, value: Bool) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !done else { return }
                    done = true
                    cont.resume(returning: value)
                }
            }
            let box = ResumeBox()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.cancel()
                    box.finish(continuation, value: true)
                case .failed, .cancelled:
                    box.finish(continuation, value: false)
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue.global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.22) {
                conn.cancel()
                box.finish(continuation, value: false)
            }
        }
    }

    // MARK: - Tailscale Exit Nodes

    private func tailscaleBinaryPath() -> String? {
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func refreshTailscaleExitNodes() async {
        guard let bin = tailscaleBinaryPath() else {
            tailscaleAvailable = false
            tailscaleExitNodes = []
            activeTailscaleExitNodeID = nil
            tailscaleStatusMessage = "Tailscale CLI not found"
            return
        }
        tailscaleAvailable = true

        let output = await runCommand(executable: bin, arguments: ["status", "--json"])
        guard let data = output.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            tailscaleExitNodes = []
            tailscaleStatusMessage = output.stderr.isEmpty ? "Tailscale is not running" : output.stderr
            return
        }

        let activeID = (json["ExitNodeStatus"] as? [String: Any])?["ID"] as? String
        activeTailscaleExitNodeID = activeID

        var nodes: [TailscaleExitNode] = []
        if let peers = json["Peer"] as? [String: [String: Any]] {
            for (_, peer) in peers {
                let isExitOption = (peer["ExitNodeOption"] as? Bool) ?? false
                let isExitActive = (peer["ExitNode"] as? Bool) ?? false
                guard isExitOption || isExitActive else { continue }

                let id = (peer["ID"] as? String) ?? UUID().uuidString
                let hostName = (peer["HostName"] as? String) ?? "Exit Node"
                let dnsName = ((peer["DNSName"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let ips = (peer["TailscaleIPs"] as? [String]) ?? []
                let ip = ips.first ?? ""
                let online = (peer["Online"] as? Bool) ?? false

                var locLabel = ""
                if let loc = peer["Location"] as? [String: Any] {
                    let city = loc["City"] as? String ?? ""
                    let cc = loc["CountryCode"] as? String ?? ""
                    locLabel = [city, cc].filter { !$0.isEmpty }.joined(separator: ", ")
                }

                nodes.append(TailscaleExitNode(
                    id: id,
                    hostName: hostName,
                    dnsName: dnsName,
                    ip: ip,
                    locationLabel: locLabel,
                    isOnline: online,
                    isActive: isExitActive || (activeID != nil && activeID == id)
                ))
            }
        }
        nodes.sort { $0.hostName.localizedCaseInsensitiveCompare($1.hostName) == .orderedAscending }
        tailscaleExitNodes = nodes
        tailscaleStatusMessage = nodes.isEmpty ? "No exit nodes available on your tailnet" : nil
    }

    func setTailscaleExitNode(_ nodeIPOrEmpty: String) async -> Bool {
        guard let bin = tailscaleBinaryPath() else { return false }
        let res = await runCommand(executable: bin, arguments: ["set", "--exit-node=\(nodeIPOrEmpty)"])
        if res.exitCode != 0 {
            tailscaleStatusMessage = res.stderr.isEmpty ? "Failed to switch exit node" : res.stderr
        } else {
            tailscaleStatusMessage = nil
        }
        await refreshTailscaleExitNodes()
        return res.exitCode == 0
    }

    private func runCommand(executable: String, arguments: [String]) async -> (exitCode: Int32, stdout: String, stderr: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    continuation.resume(returning: (
                        proc.terminationStatus,
                        String(data: outData, encoding: .utf8) ?? "",
                        String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    ))
                } catch {
                    continuation.resume(returning: (-1, "", error.localizedDescription))
                }
            }
        }
    }
}
