import Foundation
import AppKit

/// Manages the privileged fan helper process.
/// On first use, prompts the user for their admin password via macOS's standard dialog.
/// The helper runs as root and communicates via a Unix domain socket.
class FanHelperManager: ObservableObject {
    static let shared = FanHelperManager()

    @Published var isConnected: Bool = false
    @Published var lastError: String?
    /// Whether this hardware supports fan speed control (Ftst, F0Md, or direct writes)
    @Published var hardwareSupported: Bool = true  // Assume true until probed

    private let queue = DispatchQueue(label: "com.bstats.helper", qos: .userInitiated)

    /// Unix socket path for IPC — must be in /tmp so both root helper and user app can access it
    private let socketPath = "/tmp/bstats-fan-helper.sock"

    private var clientSocket: Int32 = -1
    private let socketLock = NSLock()

    private init() {}

    private func helperLog(_ msg: String) {
        let line = "\(Date()): [HelperMgr] \(msg)\n"
        let path = "/tmp/bstats-helpermgr.log"
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: path) {
                if let fh = FileHandle(forWritingAtPath: path) {
                    fh.seekToEndOfFile()
                    fh.write(data)
                    fh.closeFile()
                }
            } else {
                FileManager.default.createFile(atPath: path, contents: data)
            }
        }
    }

    // MARK: - Launch

    /// Try to reconnect to an existing compatible helper. Never prompts for password.
    func tryReconnectOnly(completion: @escaping (Bool) -> Void) {
        if isConnected {
            completion(true)
            return
        }
        queue.async { [weak self] in
            guard let self else { completion(false); return }
            if self.tryConnectExisting() {
                self.afterConnect()
                DispatchQueue.main.async {
                    self.isConnected = true
                    self.lastError = nil
                    completion(true)
                }
            } else {
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    /// Check if an existing compatible helper is available on the socket.
    private func tryConnectExisting() -> Bool {
        guard FileManager.default.fileExists(atPath: socketPath),
              connectToSocket(),
              let resp = sendRawCommand("{\"cmd\":\"diag\"}"),
              resp.contains("\"conn\":true"),
              resp.contains("\"ver\":3") else {
            socketLock.lock()
            if clientSocket >= 0 { Darwin.close(clientSocket); clientSocket = -1 }
            socketLock.unlock()
            return false
        }
        helperLog("reconnected to existing v2 helper")
        return true
    }

    /// Called after any successful connection — unlock and probe hardware.
    private func afterConnect() {
        _ = sendRawCommand("{\"cmd\":\"unlock\"}")
        // Probe hardware support
        if let resp = sendRawCommand("{\"cmd\":\"probe\"}") {
            helperLog("probe: \(resp)")
            let supported = !resp.contains("\"supported\":false")
            DispatchQueue.main.async {
                self.hardwareSupported = supported
                if !supported {
                    self.lastError = "Your Mac's hardware does not support direct fan speed control"
                }
            }
        }
    }

    /// Connect to an existing helper OR launch a new one (will prompt for password).
    func ensureConnected(completion: @escaping (Bool) -> Void) {
        if isConnected {
            completion(true)
            return
        }

        queue.async { [weak self] in
            guard let self else { completion(false); return }

            // Try existing helper first (no password needed)
            if self.tryConnectExisting() {
                self.afterConnect()
                DispatchQueue.main.async {
                    self.isConnected = true
                    self.lastError = nil
                    completion(true)
                }
                return
            }

            self.helperLog("no compatible helper found, launching new one")
            self.launchHelper(completion: completion)
        }
    }

    private func launchHelper(completion: @escaping (Bool) -> Void) {
        guard let helperPath = findHelperPath() else {
            DispatchQueue.main.async {
                self.lastError = "Fan helper not found in app bundle"
                completion(false)
            }
            return
        }

        // Clean up any stale socket
        try? FileManager.default.removeItem(atPath: socketPath)

        // Strategy: Write a tiny launcher script that starts the helper and exits immediately.
        // "do shell script" with administrator privileges waits for ALL child processes,
        // so we use `launchctl submit` or `open` to fully detach.
        // Simplest reliable approach: write a launchd plist and load it as root.

        let launcherScript = """
        #!/usr/bin/perl
        use POSIX qw(setsid);
        # Kill ALL stale helpers aggressively (we're root here)
        # Use full paths and multiple methods to ensure they die
        system("/usr/bin/pkill -9 -f 'bstats-fan-helper' 2>/dev/null");
        system("/usr/bin/killall -9 bstats-fan-helper 2>/dev/null");
        # Also try killing by socket path
        my @pids = `/usr/bin/pgrep -f 'bstats-fan-helper'`;
        chomp @pids;
        for my $p (@pids) { kill 9, $p; }
        sleep(2);
        # Clean up all possible socket locations
        unlink("\(socketPath)");
        unlink("/tmp/bstats-fan-helper.sock");
        # Double-fork to fully detach from osascript's process tracking
        my $pid = fork();
        if (!defined $pid) { die "fork: $!"; }
        if ($pid != 0) {
            # First parent exits immediately
            exit 0;
        }
        # First child: create new session
        setsid();
        # Second fork — grandchild will be truly orphaned
        my $pid2 = fork();
        if (!defined $pid2) { die "fork2: $!"; }
        if ($pid2 != 0) {
            # Second parent exits
            exit 0;
        }
        # Grandchild: fully detached, runs the helper
        open STDIN, '<', '/dev/null';
        open STDOUT, '>>', '/tmp/bstats-fan-helper.log';
        open STDERR, '>&STDOUT';
        exec("\(helperPath)", "--socket", "\(socketPath)");
        die "exec: $!";
        """

        let scriptPath = "/tmp/bstats-launch-helper.pl"
        do {
            try launcherScript.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: scriptPath
            )
        } catch {
            DispatchQueue.main.async {
                self.lastError = "Failed to create launcher script: \(error.localizedDescription)"
                completion(false)
            }
            return
        }

        // Run the launcher script with admin privileges.
        // osascript "do shell script ... with administrator privileges" shows the macOS password dialog.
        // Because the script exits immediately (helper is nohup'd and detached), osascript returns quickly.
        let osascript = Process()
        osascript.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        osascript.arguments = [
            "-e",
            "do shell script \"'\(scriptPath)'\" with administrator privileges"
        ]

        let outPipe = Pipe()
        let errPipe = Pipe()
        osascript.standardOutput = outPipe
        osascript.standardError = errPipe

        do {
            try osascript.run()
        } catch {
            DispatchQueue.main.async {
                self.lastError = "Failed to launch auth dialog: \(error.localizedDescription)"
                completion(false)
            }
            return
        }

        // DO NOT wait for osascript to exit — "do shell script ... with administrator privileges"
        // blocks indefinitely because it tracks ALL child PIDs, not just process groups.
        // Instead, poll for the socket. The user will enter their password (few seconds),
        // then the helper starts and creates the socket.
        // If the user cancels, osascript exits and no socket appears — we time out.

        var connected = false
        for _ in 0..<60 {  // Up to 30 seconds (user needs time to type password)
            Thread.sleep(forTimeInterval: 0.5)

            // Check if osascript failed (user cancelled)
            if !osascript.isRunning && osascript.terminationStatus != 0 {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errStr = String(data: errData, encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    self.lastError = errStr.contains("canceled") || errStr.contains("-128")
                        ? "Authentication cancelled"
                        : "Authentication failed"
                    completion(false)
                }
                try? FileManager.default.removeItem(atPath: scriptPath)
                return
            }

            // Try connecting — MUST verify ver:2 to avoid connecting to stale old helpers
            if FileManager.default.fileExists(atPath: self.socketPath) {
                if self.connectToSocket() {
                    if let resp = self.sendRawCommand("{\"cmd\":\"diag\"}"),
                       resp.contains("\"ok\":true"),
                       resp.contains("\"ver\":3") {
                        self.helperLog("polling: connected to v2 helper")
                        connected = true
                        break
                    } else {
                        // Connected to old helper — disconnect and keep polling
                        self.socketLock.lock()
                        if self.clientSocket >= 0 { Darwin.close(self.clientSocket); self.clientSocket = -1 }
                        self.socketLock.unlock()
                    }
                }
            }
        }

        try? FileManager.default.removeItem(atPath: scriptPath)

        if connected {
            self.afterConnect()
        }

        DispatchQueue.main.async {
            self.isConnected = connected
            if connected {
                if self.hardwareSupported {
                    self.lastError = nil
                }
            } else {
                self.lastError = "Helper started but socket connection failed"
            }
            completion(connected)
        }
    }

    private func findHelperPath() -> String? {
        if let bundlePath = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("bstats-fan-helper").path,
           FileManager.default.fileExists(atPath: bundlePath) {
            return bundlePath
        }
        if let execPath = Bundle.main.executablePath {
            let dir = (execPath as NSString).deletingLastPathComponent
            let path = "\(dir)/bstats-fan-helper"
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }

    // MARK: - Unix Socket Communication

    private func connectToSocket() -> Bool {
        socketLock.lock()
        defer { socketLock.unlock() }

        if clientSocket >= 0 {
            Darwin.close(clientSocket)
        }

        clientSocket = socket(AF_UNIX, SOCK_STREAM, 0)
        guard clientSocket >= 0 else { return false }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)

        let pathBytes = socketPath.utf8CString
        withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
            let raw = UnsafeMutableRawPointer(sunPathPtr)
            pathBytes.withUnsafeBufferPointer { buf in
                raw.copyMemory(from: buf.baseAddress!, byteCount: min(buf.count, 104))
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(clientSocket, sockPtr, addrLen)
            }
        }

        if result != 0 {
            Darwin.close(clientSocket)
            clientSocket = -1
            return false
        }

        return true
    }

    private func sendRawCommand(_ json: String) -> String? {
        socketLock.lock()
        defer { socketLock.unlock() }

        guard clientSocket >= 0 else { return nil }

        let message = json + "\n"
        guard let data = message.data(using: .utf8) else { return nil }

        let sent = data.withUnsafeBytes { buf in
            Darwin.send(clientSocket, buf.baseAddress!, buf.count, 0)
        }
        guard sent > 0 else { return nil }

        // Receive with timeout
        var readfds = fd_set()
        withUnsafeMutablePointer(to: &readfds) { ptr in
            let raw = UnsafeMutableRawPointer(ptr)
            raw.initializeMemory(as: UInt8.self, repeating: 0, count: MemoryLayout<fd_set>.size)
        }

        let fd = clientSocket
        withUnsafeMutablePointer(to: &readfds) { setPtr in
            __darwin_fd_set(fd, setPtr)
        }

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        let ready = select(fd + 1, &readfds, nil, nil, &timeout)
        guard ready > 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: 4096)
        let bytesRead = recv(clientSocket, &buffer, buffer.count, 0)
        guard bytesRead > 0 else { return nil }

        return String(bytes: buffer[0..<bytesRead], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Public API

    func sendCommandSync(_ command: [String: Any]) -> Bool {
        guard isConnected else { return false }
        guard let data = try? JSONSerialization.data(withJSONObject: command),
              let json = String(data: data, encoding: .utf8) else { return false }

        // Try sending; if it fails, attempt one reconnect
        if let response = sendRawCommand(json) {
            return response.contains("\"ok\":true")
        }

        // Socket may have timed out — try to reconnect
        if reconnect() {
            if let response = sendRawCommand(json) {
                return response.contains("\"ok\":true")
            }
        }

        // Truly dead
        DispatchQueue.main.async {
            self.isConnected = false
            self.lastError = "Lost connection to fan helper"
        }
        return false
    }

    /// Attempt to reconnect to an existing helper socket.
    private func reconnect() -> Bool {
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }
        return connectToSocket()
    }

    // MARK: - Cleanup

    func disconnect() {
        _ = sendRawCommand("{\"cmd\":\"quit\"}")
        socketLock.lock()
        if clientSocket >= 0 {
            Darwin.close(clientSocket)
            clientSocket = -1
        }
        socketLock.unlock()
        try? FileManager.default.removeItem(atPath: socketPath)
        DispatchQueue.main.async {
            self.isConnected = false
        }
    }

    deinit {
        disconnect()
    }
}
