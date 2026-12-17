import Darwin
import Foundation

/// Which process is at the other end of a loopback connection, read from the
/// system's own list of a process's open sockets. Only this user's processes
/// can be read, and only those asked about are.
enum PeerProcess {
    /// Whether `pid` has the TCP socket from its `local` port to our `remote` one.
    static func owns(_ pid: pid_t, local: UInt16, remote: UInt16) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        // It may open more between the two calls.
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 32)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return false }
        for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let read = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard read == MemoryLayout<socket_fdinfo>.size, info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = info.psi.soi_proto.pri_tcp.tcpsi_ini
            if port(tcp.insi_lport) == local, port(tcp.insi_fport) == remote { return true }
        }
        return false
    }

    private static func port(_ raw: Int32) -> UInt16 { UInt16(truncatingIfNeeded: raw).byteSwapped }

    /// `pid`'s children and theirs, `limit` at most.
    static func descendants(of pid: pid_t, limit: Int = 64) -> [pid_t] {
        var out: [pid_t] = [], next = [pid]
        while let parent = next.popLast(), out.count < limit {
            var pids = [pid_t](repeating: 0, count: 64)
            let count = proc_listchildpids(parent, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
            guard count > 0 else { continue }
            let children = pids.prefix(Int(count)).filter { $0 > 0 && !out.contains($0) }
            out += children
            next += children
        }
        return Array(out.prefix(limit))
    }

    /// The folder a process is in.
    static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) == MemoryLayout<proc_vnodepathinfo>.size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }
}
