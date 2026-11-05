import Foundation

/// 日志文件管理：超限轮转 + 过期清理。
/// history.log / engine-*.log 以前只追加不轮转，长期使用会无限增长。
enum Logs {
    /// 单文件上限，超过即轮转（历史文件保留，按天清理）
    static let maxBytes = 2 * 1024 * 1024
    /// 轮转与过期文件保留天数
    static let keepDays = 30

    /// 追加一行；文件不存在或超限时先做轮转/清理
    static func append(_ line: String, to url: URL, prefix: String) {
        guard let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            rotateIfNeeded(url, prefix: prefix)
        } else {
            prune(url.deletingLastPathComponent(), prefix: prefix)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    private static func rotateIfNeeded(_ url: URL, prefix: String) {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int, size >= maxBytes else { return }

        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = url.deletingLastPathComponent()
        let dst = dir.appendingPathComponent("\(prefix)-\(f.string(from: Date())).log")
        try? fm.moveItem(at: url, to: dst)
        prune(dir, prefix: prefix)
    }

    /// 删除超过保留期的同名前缀日志（当前正在写的文件 mtime 是现在，不会被删）
    static func prune(_ dir: URL, prefix: String) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-Double(keepDays) * 86_400)
        for u in items {
            guard u.lastPathComponent.hasPrefix(prefix),
                  u.pathExtension == "log" else { continue }
            guard let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate else { continue }
            if m < cutoff { try? fm.removeItem(at: u) }
        }
    }
}
