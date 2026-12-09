import Foundation

/// 下载记录：记住哪个视频下过、存成了哪个文件，用来提醒「之前下载过」。
/// 只在文件还在「已下载」里时才算下载过（删掉了就可以重新下）。
@MainActor
final class DownloadHistory {
    static let shared = DownloadHistory()
    static let skipDuplicatesKey = "skipDuplicates"

    /// 自动下载（队列、粘贴后自动下载）时，遇到下载过的就跳过。默认打开。
    static var skipDuplicates: Bool {
        UserDefaults.standard.object(forKey: skipDuplicatesKey) as? Bool ?? true
    }

    struct Entry: Codable {
        let key: String
        var title: String
        var files: [String]
        var date: Date
    }

    struct Hit {
        let file: URL
        let date: Date
    }

    private var entries: [String: Entry] = [:]
    private static let maxEntries = 3000

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("download-history.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        }
    }

    /// 下载过、而且文件还在的话，返回那个文件
    func lookup(_ key: String?) -> Hit? {
        guard let key, let entry = entries[key] else { return nil }
        let docs = MediaFiles.documents
        for name in entry.files.reversed() {
            let url = docs.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                return Hit(file: url, date: entry.date)
            }
        }
        return nil
    }

    func record(_ key: String?, title: String, file: URL) {
        guard let key else { return }
        var entry = entries[key] ?? Entry(key: key, title: title, files: [], date: Date())
        entry.title = title
        entry.date = Date()
        entry.files.removeAll { $0 == file.lastPathComponent }
        entry.files.append(file.lastPathComponent)
        entries[key] = entry
        save()
    }

    private func save() {
        var list = Array(entries.values)
        if list.count > Self.maxEntries {
            list.sort { $0.date > $1.date }
            list = Array(list.prefix(Self.maxEntries))
            entries = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        }
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
