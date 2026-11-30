import AppKit
import Darwin

/// The app a process belongs to: its nearest ancestor (or itself) that is a regular app. An audio
/// helper belongs to its browser, and a Claude Code session to its terminal (Terminal, iTerm2,
/// Ghostty, cmux, an editor with one). Measured with Claude Code 2.1.312 under cmux: CLI → zsh →
/// login → cmux. A CLI under tmux or ssh has no such ancestor on this Mac.
public enum HostingApp {
    public static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 1 ? parent : nil
    }

    @MainActor
    public static func app(
        hosting child: pid_t, parentOf: (pid_t) -> pid_t? = HostingApp.parent(of:),
        isApp: (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular }
    ) -> pid_t? {
        var pid: pid_t? = child
        // Deep enough for any app's helpers and shells; a loop in the table cannot hang it.
        for _ in 0..<32 {
            guard let current = pid else { return nil }
            if isApp(current) { return current }
            pid = parentOf(current)
        }
        return nil
    }
}
