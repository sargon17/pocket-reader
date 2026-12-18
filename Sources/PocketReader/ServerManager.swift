import Foundation

/// Starts and watches the local `pocket-tts serve` process.
/// - Adopts a server that already answers /health on the port (for example one started by hand).
/// - Restarts the process when it exits, with a growing delay (2, 4, 8 … 60 s).
/// - Creates the Python venv with `uv` on first run if it is missing.
@MainActor
final class ServerManager: ObservableObject {
    enum Status: Equatable {
        case stopped, installing, starting, ready, failed(String)
        var label: String {
            switch self {
            case .stopped: "Stopped"
            case .installing: "Installing Pocket TTS…"
            case .starting: "Loading model…"
            case .ready: "Ready"
            case .failed(let m): "Error: \(m)"
            }
        }
    }

    @Published private(set) var status: Status = .stopped
    let port: Int
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private var process: Process?
    private var wantRunning = false
    private var restartDelay: UInt64 = 2
    private var monitorTask: Task<Void, Never>?

    private var venv: URL { Settings.supportDirectory.appendingPathComponent("venv") }
    private var executable: URL { venv.appendingPathComponent("bin/pocket-tts") }

    init(port: Int = Settings.port) { self.port = port }

    func start() {
        wantRunning = true
        monitorTask?.cancel()
        monitorTask = Task { await self.run() }
    }

    func stop() {
        wantRunning = false
        monitorTask?.cancel()
        if let p = process, p.isRunning {
            Log.info("server: terminating pid \(p.processIdentifier)")
            p.terminate()
        }
        process = nil
        status = .stopped
    }

    func restart() { stop(); start() }

    private func run() async {
        if await healthy() {
            Log.info("server: adopted existing server on :\(port)")
            status = .ready
            await watchHealth()
            return
        }
        if !FileManager.default.isExecutableFile(atPath: executable.path) {
            status = .installing
            do { try await installVenv() } catch {
                status = .failed("install failed – see server.log")
                Log.info("server: install failed \(error)")
                return
            }
        }
        launch()
        await waitUntilReady()
        await watchHealth()
    }

    private func launch() {
        status = .starting
        let p = Process()
        p.executableURL = executable
        p.arguments = ["serve", "--host", "127.0.0.1", "--port", String(port), "--default-voice", Settings.voice]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        let logURL = Log.directory.appendingPathComponent("server.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        if let h = try? FileHandle(forWritingTo: logURL) {
            _ = try? h.seekToEnd()
            p.standardOutput = h
            p.standardError = h
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.processExited(proc) }
        }
        do {
            try p.run()
            process = p
            Log.info("server: launched pid \(p.processIdentifier) on :\(port)")
        } catch {
            status = .failed("could not launch")
            Log.info("server: launch error \(error)")
        }
    }

    private func processExited(_ proc: Process) {
        guard proc === process else { return }
        process = nil
        Log.info("server: exited status \(proc.terminationStatus)")
        guard wantRunning else { return }
        status = .failed("server exited, restarting in \(restartDelay) s")
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, 60)
        monitorTask?.cancel()
        monitorTask = Task {
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, self.wantRunning else { return }
            await self.run()
        }
    }

    private func waitUntilReady() async {
        let started = Date()
        while !Task.isCancelled, process?.isRunning == true {
            if await healthy() {
                status = .ready
                restartDelay = 2
                Log.info(String(format: "server: ready after %.1f s", Date().timeIntervalSince(started)))
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Checks /health every 10 s. If an adopted server dies, take over and launch our own.
    private func watchHealth() async {
        while !Task.isCancelled, wantRunning {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            if await healthy() {
                if status != .ready { status = .ready }
            } else if process == nil {
                Log.info("server: health check failed and no child process, relaunching")
                launch()
                await waitUntilReady()
            } else if status == .ready {
                status = .failed("not responding")
            }
        }
    }

    func healthy() async -> Bool {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = 2
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// `uv venv` + `uv pip install pocket-tts tokenizers<1`. Output goes to server.log.
    private func installVenv() async throws {
        let uvPaths = ["/opt/homebrew/bin/uv", "/usr/local/bin/uv",
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/uv").path]
        guard let uv = uvPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw NSError(domain: "PocketReader", code: 1, userInfo: [NSLocalizedDescriptionKey: "uv not found; run `brew install uv`"])
        }
        try FileManager.default.createDirectory(at: Settings.supportDirectory, withIntermediateDirectories: true)
        try await runTool(uv, ["venv", "--python", "3.11", venv.path])
        try await runTool(uv, ["pip", "install", "--python", venv.appendingPathComponent("bin/python").path,
                               "pocket-tts==4.0.1", "tokenizers<1"])
    }

    private func runTool(_ path: String, _ args: [String]) async throws {
        Log.info("server: run \(path) \(args.joined(separator: " "))")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let logURL = Log.directory.appendingPathComponent("server.log")
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            if let h = try? FileHandle(forWritingTo: logURL) { _ = try? h.seekToEnd(); p.standardOutput = h; p.standardError = h }
            p.terminationHandler = { proc in
                proc.terminationStatus == 0 ? cont.resume()
                    : cont.resume(throwing: NSError(domain: "PocketReader", code: Int(proc.terminationStatus)))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}
