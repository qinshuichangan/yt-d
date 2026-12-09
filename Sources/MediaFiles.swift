import Foundation

/// 「已下载」里的文件：认哪些格式、附带的说明 / 字幕文件
enum MediaFiles {
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv"]
    static let audioExtensions: Set<String> = ["m4a", "mp3", "aac", "wav", "ogg", "opus", "flac"]

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func isMedia(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return videoExtensions.contains(ext) || audioExtensions.contains(ext)
    }

    static func isAudio(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension.lowercased())
    }

    /// 「下载」文件夹里的音视频，新的在前
    static func downloadedFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: documents,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls.filter(isMedia).sorted { modified($0) > modified($1) }
    }

    static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// 和视频放在一起的说明（视频名.txt）和字幕（视频名.srt、视频名.ja.srt 等）
    static func companions(of media: URL) -> [URL] {
        let base = media.deletingPathExtension().lastPathComponent
        let dir = media.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { name in
            if name == base + ".txt" || name == base + ".srt" { return true }
            // 视频名.语言.srt（语言部分只有字母数字和 - _，避免把「xx.第2集.mp4」之类误认成附带文件）
            guard name.hasPrefix(base + "."), name.lowercased().hasSuffix(".srt") else { return false }
            let middle = name.dropFirst(base.count + 1).dropLast(4)
            return !middle.isEmpty && middle.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
        }
        .sorted()
        .map { dir.appendingPathComponent($0) }
    }

    static func subtitles(of media: URL) -> [URL] {
        companions(of: media).filter { $0.pathExtension.lowercased() == "srt" }
    }
}
