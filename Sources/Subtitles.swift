import Foundation

/// 一条可以下载的字幕
struct SubtitleTrack: Identifiable, Hashable {
    enum Format: Hashable { case youtube, bilibili }

    let name: String
    /// 语言代码（ja、zh-Hans、ai-zh …）
    let language: String
    /// 自动生成（语音识别）的字幕
    let isAuto: Bool
    let url: URL
    let format: Format
    var id: String { url.absoluteString }

    /// 文件名里用的语言标记：视频名.ja.srt / 视频名.ja-auto.srt
    var fileTag: String {
        let cleaned = language.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        let tag = cleaned.isEmpty ? "sub" : cleaned
        return isAuto && !tag.hasPrefix("ai-") ? tag + "-auto" : tag
    }
}

/// 找字幕、下载字幕、转成 srt
enum Subtitles {
    static let autoKey = "autoSubtitles"
    static var autoDownload: Bool { UserDefaults.standard.bool(forKey: autoKey) }

    enum Failure: LocalizedError {
        case none
        case empty
        var errorDescription: String? {
            switch self {
            case .none: return "这个视频没有字幕"
            case .empty: return "字幕是空的（网站没给内容）"
            }
        }
    }

    // MARK: 找字幕

    /// YouTube：用 YouTube App 的内部接口拿字幕列表（visionOS / Quest 客户端的字幕地址不需要额外验证）
    static func youtubeTracks(videoID: String) async throws -> [SubtitleTrack] {
        let clients: [(name: String, version: String, id: String, agent: String, extra: [String: String])] = [
            ("VISIONOS", "1.02", "101",
             "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
             ["deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471"]),
            ("ANDROID_VR", "1.65.10", "28",
             "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
             ["deviceModel": "Quest 3", "androidSdkVersion": "32"]),
        ]
        var lastError: Error = Failure.none
        for client in clients {
            do {
                var clientInfo: [String: Any] = ["clientName": client.name, "clientVersion": client.version, "hl": "zh-CN"]
                for (key, value) in client.extra {
                    if let number = Int(value) { clientInfo[key] = number } else { clientInfo[key] = value }
                }
                let body: [String: Any] = ["videoId": videoID, "context": ["client": clientInfo]]
                var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
                request.httpMethod = "POST"
                request.timeoutInterval = 30
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue(client.agent, forHTTPHeaderField: "User-Agent")
                request.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
                request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
                let (data, _) = try await URLSession.shared.data(for: request)
                let json = try JSONSerialization.jsonObject(with: data)
                let list = J.array(json, "captions", "playerCaptionsTracklistRenderer", "captionTracks")
                let tracks = list.compactMap { item -> SubtitleTrack? in
                    guard let link = Web.url(J.str(item, "baseUrl")) else { return nil }
                    let language = J.str(item, "languageCode") ?? ""
                    let isAuto = J.str(item, "kind") == "asr"
                    var name = J.str(item, "name", "simpleText") ?? J.str(item, "name", "runs", 0, "text") ?? language
                    if isAuto && !name.contains("自动") { name += "（自动生成）" }
                    return SubtitleTrack(name: name, language: language, isAuto: isAuto, url: link, format: .youtube)
                }
                if !tracks.isEmpty {
                    AppLog.add("字幕：\(client.name) 找到 \(tracks.count) 条（\(tracks.map(\.fileTag).joined(separator: ", "))）")
                    return sorted(tracks)
                }
                // 这个客户端没给字幕列表：如果视频能播放，说明真的没字幕
                if J.str(json, "playabilityStatus", "status") == "OK" { return [] }
            } catch {
                if error is CancellationError { throw error }
                lastError = error
                AppLog.add("字幕：\(client.name) 失败：\(AppLog.describe(error))")
            }
        }
        if lastError is Failure { return [] }
        throw lastError
    }

    /// B站：CC 字幕（一般要登录才看得到，AI 字幕也算）
    static func bilibiliTracks(bvid: String, cid: Int64) async throws -> [SubtitleTrack] {
        await WebLogin.syncCookies()
        let endpoints = [
            "https://api.bilibili.com/x/player/v2?bvid=\(bvid)&cid=\(cid)",
            "https://api.bilibili.com/x/player/wbi/v2?bvid=\(bvid)&cid=\(cid)",
        ]
        for endpoint in endpoints {
            guard let json = try? await Web.json(URL(string: endpoint)!, headers: BilibiliFetcher.mediaHeaders),
                  J.int(json, "code") == 0 else { continue }
            let tracks = J.array(json, "data", "subtitle", "subtitles").compactMap { item -> SubtitleTrack? in
                guard let link = Web.url(J.str(item, "subtitle_url")) else { return nil }
                let language = J.str(item, "lan") ?? ""
                let isAuto = language.hasPrefix("ai-") || J.int(item, "ai_type").map { $0 > 0 } == true
                let name = J.str(item, "lan_doc") ?? language
                return SubtitleTrack(name: isAuto && !name.contains("自动") && !name.contains("AI") ? name + "（自动生成）" : name,
                                     language: language, isAuto: isAuto, url: link, format: .bilibili)
            }
            if !tracks.isEmpty {
                AppLog.add("字幕：B站 找到 \(tracks.count) 条")
                return sorted(tracks)
            }
        }
        return []
    }

    /// 日语优先（学日语用），然后中文、英语；同一语言人工字幕在前
    static func sorted(_ tracks: [SubtitleTrack]) -> [SubtitleTrack] {
        func rank(_ track: SubtitleTrack) -> Int {
            let lang = track.language.lowercased().replacingOccurrences(of: "ai-", with: "")
            let base: Int
            if lang.hasPrefix("ja") { base = 0 }
            else if lang.hasPrefix("zh") { base = 2 }
            else if lang.hasPrefix("en") { base = 4 }
            else { base = 6 }
            return base + (track.isAuto ? 1 : 0)
        }
        return tracks.enumerated()
            .sorted { a, b in
                let ra = rank(a.element), rb = rank(b.element)
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// 自动下载时用哪一条：排在最前面的（日语 > 中文 > 英语 > 其他）
    static func preferred(_ tracks: [SubtitleTrack]) -> SubtitleTrack? {
        sorted(tracks).first
    }

    // MARK: 下载、保存

    /// 下载一条字幕，转成 srt 文字
    static func srt(for track: SubtitleTrack) async throws -> String {
        let cues: [Cue]
        switch track.format {
        case .youtube:
            var link = track.url.absoluteString
            if !link.contains("fmt=") { link += "&fmt=json3" }
            let (text, _) = try await Web.text(URL(string: link) ?? track.url)
            cues = parseYouTube(text)
        case .bilibili:
            let json = try await Web.json(track.url, headers: BilibiliFetcher.mediaHeaders)
            cues = J.array(json, "body").compactMap { item in
                guard let from = J.double(item, "from"), let to = J.double(item, "to"),
                      let content = J.str(item, "content") else { return nil }
                return Cue(start: Int(from * 1000), end: Int(to * 1000), text: content)
            }
        }
        let cleaned = tidy(cues)
        guard !cleaned.isEmpty else { throw Failure.empty }
        return render(cleaned)
    }

    /// 保存成 视频名.语言.srt，放在「已下载」里
    @discardableResult
    static func save(_ track: SubtitleTrack, baseName: String) async throws -> URL {
        let text = try await srt(for: track)
        let url = MediaFiles.documents.appendingPathComponent("\(baseName).\(track.fileTag).srt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        AppLog.add("字幕已保存：\(url.lastPathComponent)")
        return url
    }

    // MARK: 格式转换

    struct Cue {
        var start: Int  // 毫秒
        var end: Int
        var text: String
    }

    /// YouTube 字幕有三种格式：json3、srv3（<p t= d=>）、srv1（<text start= dur=>）
    static func parseYouTube(_ text: String) -> [Cue] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            return J.array(json, "events").compactMap { event in
                if J.int(event, "aAppend") == 1 { return nil }
                guard let start = J.int(event, "tStartMs") else { return nil }
                let segs = J.array(event, "segs")
                guard !segs.isEmpty else { return nil }
                let content = segs.compactMap { J.str($0, "utf8") }.joined()
                let duration = J.int(event, "dDurationMs") ?? 0
                return Cue(start: Int(start), end: Int(start + duration), text: content)
            }
        }
        if trimmed.contains("<p t=") {
            return matches(trimmed, "<p t=\"(\\d+)\"(?: d=\"(\\d+)\")?[^>]*>(.*?)</p>").compactMap { groups in
                guard let start = Int(groups[0]) else { return nil }
                let duration = Int(groups[1]) ?? 0
                return Cue(start: start, end: start + duration, text: stripTags(groups[2]))
            }
        }
        return matches(trimmed, "<text start=\"([\\d.]+)\"(?: dur=\"([\\d.]+)\")?[^>]*>(.*?)</text>").compactMap { groups in
            guard let start = Double(groups[0]) else { return nil }
            let duration = Double(groups[1]) ?? 0
            return Cue(start: Int(start * 1000), end: Int((start + duration) * 1000), text: stripTags(groups[2]))
        }
    }

    /// 去掉空行；结束时间不超过下一句的开始（自动字幕经常重叠）
    static func tidy(_ cues: [Cue]) -> [Cue] {
        var list = cues.map { cue -> Cue in
            var c = cue
            c.text = cue.text
                .replacingOccurrences(of: "\r", with: "")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return c
        }
        .filter { !$0.text.isEmpty }
        .sorted { $0.start < $1.start }
        for i in list.indices {
            let next = i + 1 < list.count ? list[i + 1].start : nil
            if list[i].end <= list[i].start { list[i].end = next ?? list[i].start + 2000 }
            if let next, list[i].end > next, next > list[i].start { list[i].end = next }
        }
        return list
    }

    static func render(_ cues: [Cue]) -> String {
        cues.enumerated().map { index, cue in
            "\(index + 1)\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\n\(cue.text)\n"
        }
        .joined(separator: "\n")
    }

    private static func timestamp(_ ms: Int) -> String {
        let value = max(0, ms)
        return String(format: "%02ld:%02ld:%02ld,%03ld", value / 3_600_000, value / 60_000 % 60, value / 1000 % 60, value % 1000)
    }

    private static func stripTags(_ text: String) -> String {
        let noTags = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return Web.unescapeHTML(noTags)
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    /// 每个匹配里所有括号的内容（没匹配到的括号是空字符串）
    private static func matches(_ text: String, _ pattern: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { i in
                Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }
}
