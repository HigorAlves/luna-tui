import Darwin
import Foundation
import Security

/// The few BSD socket calls the mod's socket needs, so `HookServer` reads as
/// what it does with a connection rather than how bytes cross it.
public enum UnixSocket {
    /// A listening stream socket at `path`, replacing whatever file was there.
    /// Nil when it cannot be made; the caller has already checked the path fits.
    public static func listen(at path: String, backlog: Int32 = 10) -> Int32? {
        try? FileManager.default.removeItem(atPath: path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { room in
            // `fitsSocketPath` has made sure the path and its NUL fit.
            let bytes = Array(path.utf8) + [0]
            room.copyBytes(from: bytes.prefix(room.count))
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // The user's alone, before anyone can connect: nothing is answered until `listen`.
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, backlog) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Whether the other end is this user's process (or root's, which can do as it likes anyway).
    public static func isUsers(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return false }
        return uid == geteuid() || uid == 0
    }

    /// The process on the other end, when the system says.
    public static func pid(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }

    /// Whether the process on the other end is Claude Code itself, as Anthropic signs it: by its audit token, so
    /// another that takes its pid isn't it. An install that isn't the signed one is not told apart, so it isn't.
    public static func isClaudeCode(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        return isClaudeCode([kSecGuestAttributeAudit: withUnsafeBytes(of: &token) { Data($0) }])
    }

    public static func isClaudeCode(pid: pid_t) -> Bool { isClaudeCode([kSecGuestAttributePid: pid]) }

    private static func isClaudeCode(_ who: [CFString: Any]) -> Bool {
        var code: SecCode?, needs: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, who as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(#"anchor apple generic and certificate leaf[subject.OU] = "Q6L2SF6YDW" and identifier "com.anthropic.claude-code""# as CFString, [], &needs) == errSecSuccess
        else { return false }
        return SecCodeCheckValidity(code, [], needs) == errSecSuccess
    }

    /// Writes every byte of `data`, a send at a time, until done or the peer
    /// has gone.
    public static func write(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let written = send(fd, base + offset, bytes.count - offset, 0)
                guard written > 0 else { return }
                offset += written
            }
        }
    }
}
