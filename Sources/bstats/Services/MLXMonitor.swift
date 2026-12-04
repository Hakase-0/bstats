import Foundation
import Darwin

struct MLXInfo {
    var processes: [MLXProcessInfo]
    var totalGPUMemory: UInt64
}

/// Monitors MLX (Apple's ML framework) processes and GPU memory usage.
///
/// MLX runs on Apple Silicon's unified memory, sharing GPU memory with the system.
/// This monitor detects running MLX processes (mlx_lm, python with mlx imports, etc.)
/// and tracks their resource consumption.
class MLXMonitor {
    /// Known process names / command substrings that indicate MLX usage
    private let mlxPatterns = [
        "mlx_lm",
        "mlx-lm",
        "mlx_whisper",
        "mlx-community",
        "mlx_vlm",
        "mlx.core",
        "mlx.nn",
    ]

    func read() -> MLXInfo {
        let processes = detectMLXProcesses()
        let totalMem = processes.reduce(0) { $0 + $1.gpuMemory }
        return MLXInfo(processes: processes, totalGPUMemory: totalMem)
    }

    private func detectMLXProcesses() -> [MLXProcessInfo] {
        var results: [MLXProcessInfo] = []

        // Get all PIDs using sysctl
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: Int = 0
        sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0)

        let count = size / MemoryLayout<kinfo_proc>.size
        guard count > 0 else { return [] }

        var procList = [kinfo_proc](repeating: kinfo_proc(), count: count)
        sysctl(&mib, UInt32(mib.count), &procList, &size, nil, 0)

        let actualCount = size / MemoryLayout<kinfo_proc>.size

        for i in 0..<actualCount {
            let pid = procList[i].kp_proc.p_pid
            guard pid > 0 else { continue }

            // Cheap prefilter on the 16-char process name already in kinfo_proc:
            // MLX workloads run under a Python interpreter or an mlx_* entry point.
            // This skips ~99% of processes before the expensive KERN_PROCARGS2 read.
            let comm = withUnsafeBytes(of: procList[i].kp_proc.p_comm) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self).lowercased()
            }
            guard comm.contains("python") || comm.contains("mlx") else { continue }

            // Get the full command line for this process
            guard let cmdLine = getProcessCommandLine(pid: pid) else { continue }

            // Check if this process is MLX-related
            var isMLX = false
            for pattern in mlxPatterns {
                if cmdLine.contains(pattern) {
                    isMLX = true
                    break
                }
            }

            guard isMLX else { continue }

            let processName = extractProcessName(from: cmdLine)
            let modelName = extractModelName(from: cmdLine)
            let memory = getProcessMemory(pid: pid)

            results.append(MLXProcessInfo(
                pid: pid,
                name: processName,
                gpuMemory: memory,
                modelName: modelName,
                tokensPerSecond: nil
            ))
        }

        return results
    }

    /// Read the full command line of a process via sysctl KERN_PROCARGS2
    private func getProcessCommandLine(pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0

        // Get buffer size
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }

        // KERN_PROCARGS2 format: [argc (int32)] [exec_path\0] [argv strings\0...]
        guard size > MemoryLayout<Int32>.size else { return nil }

        // Read argc
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0 else { return nil }

        // Skip past argc and the exec path
        var offset = MemoryLayout<Int32>.size

        // Skip exec path (null-terminated)
        while offset < size && buffer[offset] != 0 { offset += 1 }
        // Skip null terminators between exec path and argv
        while offset < size && buffer[offset] == 0 { offset += 1 }

        // Read argv strings (decode whole slices instead of char-by-char appends)
        let maxArgs = min(Int(argc), 20) // Limit to first 20 args
        var args: [String] = []
        args.reserveCapacity(maxArgs)
        while offset < size && args.count < maxArgs {
            var end = offset
            while end < size && buffer[end] != 0 { end += 1 }
            args.append(String(decoding: buffer[offset..<end], as: UTF8.self))
            offset = end + 1
        }

        return args.joined(separator: " ")
    }

    /// Extract model name from command line
    private func extractModelName(from command: String) -> String? {
        let patterns = [
            #"(mlx-community/[\w\-\.]+)"#,
            #"--model\s+([\w\-\./]+)"#,
            #"-m\s+([\w\-\./]+)"#,
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
               let range = Range(match.range(at: 1), in: command) {
                return String(command[range])
            }
        }

        return nil
    }

    private func extractProcessName(from command: String) -> String {
        if command.contains("mlx_lm.server") { return "mlx_lm.server" }
        if command.contains("mlx_lm.generate") { return "mlx_lm.generate" }
        if command.contains("mlx_whisper") { return "mlx_whisper" }
        if command.contains("mlx_vlm") { return "mlx_vlm" }
        return "mlx"
    }

    /// Get RSS memory for a process (on Apple Silicon, this approximates GPU memory too
    /// since MLX uses unified memory)
    private func getProcessMemory(pid: pid_t) -> UInt64 {
        var info = proc_taskinfo()
        let size = MemoryLayout<proc_taskinfo>.size
        let result = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(size))
        guard result == Int32(size) else { return 0 }
        return info.pti_resident_size
    }
}
