import Foundation

/// Identifica apenas o cliente em primeiro plano no PTY deste cartão.
/// A consulta roda fora da fila de teclado, sem iniciar ps/lsof ou ler mensagens.
struct SessionProcess: Equatable {
    let pid: pid_t
    let tool: SessionTool
    let conversation: UUID?

    static func foreground(shell: pid_t) -> Self? {
        guard shell > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(shell, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let pid = Int32(bitPattern: info.e_tpgid)
        var name = [CChar](repeating: 0, count: 256)
        guard pid > 0, proc_name(pid, &name, UInt32(name.count)) > 0,
              let tool = SessionTool(rawValue: String(cString: name).lowercased()) else { return nil }
        let id = tool == .claude ? claudeConversation(pid) : codexConversation(pid)
        return Self(pid: pid, tool: tool, conversation: id)
    }

    // O Claude publica o ID atual por PID, inclusive depois de /resume.
    private static func claudeConversation(_ pid: pid_t) -> UUID? {
        struct Metadata: Decodable { let pid: Int32; let sessionId: UUID }
        let file = ClaudeStatusLine.configDir.appendingPathComponent("sessions/\(pid).json")
        guard let data = try? Data(contentsOf: file),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
              metadata.pid == pid else { return nil }
        return metadata.sessionId
    }

    // Com --no-daemon o dono do histórico é o próprio cliente deste PTY.
    // Só nomes de arquivos abertos. Um lock sozinho também existe em conversas vazias.
    private static func codexConversation(_ pid: pid_t) -> UUID? {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        let stride = MemoryLayout<proc_fdinfo>.stride
        guard bytes > 0 else { return nil }
        var fds = [proc_fdinfo](repeating: .init(), count: Int(bytes) / stride + 16)
        let length = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard length > 0, Int(length) < fds.count * stride else { return nil }
        var paths: [String] = []
        for fd in fds.prefix(Int(length) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
            var vnode = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout.size(ofValue: vnode))
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnode, size) == size else { continue }
            let path = withUnsafeBytes(of: &vnode.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if path.hasSuffix(".jsonl") { paths.append(path) }
        }
        return rolloutID(paths)
    }

    static func rolloutID(_ paths: [String]) -> UUID? {
        let ids = Set(paths.compactMap { path -> UUID? in
            let file = URL(fileURLWithPath: path)
            guard path.contains("/sessions/"), file.lastPathComponent.hasPrefix("rollout-"),
                  file.pathExtension == "jsonl" else { return nil }
            return UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.suffix(36)))
        })
        return ids.count == 1 ? ids.first : nil
    }
}
