import SwiftUI
import WebKit

/// 抖音合集 / 主页的批量下载。
///
/// 抖音网页版的列表接口要签名（a_bogus），App 自己算不出来。
/// 所以在 App 里打开电脑版网页，等网页自己的安全脚本加载好，
/// 再在网页里面发列表请求——安全脚本会自动给请求签名。
/// 一页一页往后翻，直到没有更多。
/// 接口一直读不到时，退回到「自动往下翻网页 + 从页面链接里找作品」。
/// 网页弹出登录或滑块验证时，用户可以直接在网页里处理。
enum DouyinList {
    enum Kind {
        case mix
        case user
        var label: String { self == .mix ? "抖音合集" : "抖音主页" }
    }

    struct Target: Identifiable {
        let kind: Kind
        /// 合集 ID 或主页的 sec_uid
        let key: String
        /// 电脑版网页地址
        let page: URL
        var id: String { page.absoluteString }
    }

    /// 读到的一个作品
    struct Entry {
        let id: String
        var title: String
        var isImagePost: Bool
    }

    static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    // MARK: 识别链接

    /// 是合集或主页链接就返回要打开的网页；单个作品返回 nil
    static func target(for url: URL) async -> Target? {
        if let found = target(fromResolved: url) { return found }
        // 只有短链接才需要打开一次看跳到哪里
        guard (url.host ?? "").lowercased().hasPrefix("v.douyin.com") else { return nil }
        guard let final = try? await Web.resolve(url, headers: DouyinFetcher.headers) else { return nil }
        return target(fromResolved: final)
    }

    private static func target(fromResolved url: URL) -> Target? {
        let path = url.path
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        // 主页链接里带 modal_id 的，其实是在主页上打开的单个作品
        if query.contains(where: { $0.name == "modal_id" || $0.name == "vid" }) { return nil }

        if let mix = Web.firstMatch(path, "/(?:collection|mix/detail|share/mix/detail)/(\\d{6,})") {
            return Target(kind: .mix, key: mix, page: URL(string: "https://www.douyin.com/collection/\(mix)")!)
        }
        if let secUID = Web.firstMatch(path, "/(?:user|share/user)/([A-Za-z0-9_\\-]{20,})") {
            return Target(kind: .user, key: secUID, page: URL(string: "https://www.douyin.com/user/\(secUID)")!)
        }
        return nil
    }

    // MARK: 解析接口数据

    /// 一次接口返回的内容
    struct Page {
        var entries: [Entry] = []
        var hasMore = false
        var nextCursor: String?
        var listTitle: String?
        var statusCode: Int?
        var statusMessage: String?
    }

    static func parse(_ body: String, kind: Kind) -> Page? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var page = Page()
        page.statusCode = (json["status_code"] as? NSNumber)?.intValue
        page.statusMessage = (json["status_msg"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        page.hasMore = ((json["has_more"] as? NSNumber)?.intValue ?? 0) != 0
        let cursor = json[kind == .user ? "max_cursor" : "cursor"]
        page.nextCursor = (cursor as? NSNumber)?.stringValue ?? (cursor as? String)

        for item in (json["aweme_list"] as? [[String: Any]]) ?? [] {
            guard let id = (item["aweme_id"] as? String) ?? (item["aweme_id"] as? NSNumber)?.stringValue else { continue }
            let desc = (item["desc"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let images = item["images"] as? [Any]
            let type = (item["aweme_type"] as? NSNumber)?.intValue ?? 0
            let isImage = (images?.isEmpty == false) || type == 68
            page.entries.append(Entry(id: id, title: desc.isEmpty ? "作品 \(id)" : desc, isImagePost: isImage))

            if page.listTitle == nil {
                switch kind {
                case .mix:
                    page.listTitle = (item["mix_info"] as? [String: Any])?["mix_name"] as? String
                case .user:
                    page.listTitle = ((item["author"] as? [String: Any])?["nickname"] as? String).map { "\($0) 的作品" }
                }
            }
        }
        return page
    }

    /// 在网页里请求一页列表（网页的安全脚本会自动加上签名）
    static let requestScript = """
    var path = kind === 'mix'
      ? '/aweme/v1/web/mix/aweme/?device_platform=webapp&aid=6383&channel=channel_pc_web&mix_id=' + encodeURIComponent(key)
        + '&cursor=' + cursor + '&count=20&pc_client_type=1&version_code=170400&version_name=17.4.0&cookie_enabled=true&platform=PC'
      : '/aweme/v1/web/aweme/post/?device_platform=webapp&aid=6383&channel=channel_pc_web&sec_user_id=' + encodeURIComponent(key)
        + '&max_cursor=' + cursor + '&locate_query=false&show_live_replay_strategy=1&need_time_list=1&time_list_query=0'
        + '&whale_cut_token=&cut_version=1&count=18&publish_video_strategy_type=2&pc_client_type=1'
        + '&version_code=290100&version_name=29.1.0&cookie_enabled=true&platform=PC';
    return await new Promise(function (resolve) {
      var x = new XMLHttpRequest();
      x.open('GET', path, true);
      x.withCredentials = true;
      x.timeout = 20000;
      x.onload = function () { resolve({ status: x.status, body: x.responseText || '', url: x.responseURL || '' }); };
      x.onerror = function () { resolve({ status: -1, body: '', url: '' }); };
      x.ontimeout = function () { resolve({ status: -2, body: '', url: '' }); };
      x.send();
    });
    """

    /// 备用：往下翻一页，并把页面上的作品链接交回来
    static let scrollScript = """
    (function (scroll) {
      if (scroll) {
        var best = document.scrollingElement || document.body, gap = best.scrollHeight - best.clientHeight;
        var all = document.querySelectorAll('div, main, section, ul');
        for (var i = 0; i < all.length; i++) {
          var e = all[i], g = e.scrollHeight - e.clientHeight;
          if (g > gap + 50) {
            var s = getComputedStyle(e).overflowY;
            if (s === 'auto' || s === 'scroll') { best = e; gap = g; }
          }
        }
        best.scrollTop = best.scrollHeight;
        window.scrollTo(0, document.body.scrollHeight);
      }
      var out = [], links = document.querySelectorAll('a[href*="/video/"], a[href*="/note/"]');
      for (var j = 0; j < links.length; j++) {
        var m = (links[j].getAttribute('href') || '').match(/\\/(video|note)\\/(\\d{8,})/);
        if (m) out.push({ id: m[2], note: m[1] === 'note', text: (links[j].innerText || '').slice(0, 120) });
      }
      return JSON.stringify(out);
    })
    """
}

// MARK: - 收集器

@MainActor
final class DouyinListCollector: ObservableObject {
    enum Mode {
        /// 在网页里直接请求列表接口（主要方法）
        case api
        /// 接口读不到：往下翻网页，从页面链接里找
        case scroll
    }

    let target: DouyinList.Target

    /// 接口里读到的（有标题，最可靠）
    @Published private(set) var entries: [DouyinList.Entry] = []
    /// 页面链接里找到的（接口读不到时备用）
    @Published private(set) var domEntries: [DouyinList.Entry] = []
    @Published private(set) var listTitle: String?
    @Published private(set) var finished = false
    @Published private(set) var mode: Mode = .api
    @Published var running = true
    /// 主页上显示的作品总数（读不全时提示登录用）
    @Published private(set) var total: Int?
    @Published private(set) var loggedIn = false

    private var seen = Set<String>()
    private var domSeen = Set<String>()
    private(set) var cursor = "0"
    private var failures = 0

    init(target: DouyinList.Target) {
        self.target = target
    }

    /// 最后交给下载的列表
    var result: [DouyinList.Entry] { entries.isEmpty ? domEntries : entries }
    var videoCount: Int { result.filter { !$0.isImagePost }.count }
    var imageCount: Int { result.filter(\.isImagePost).count }

    /// 没读全（多半是没登录，抖音只给看第一页）
    var incomplete: Bool {
        guard finished, let total, !entries.isEmpty else { return false }
        return entries.count < total
    }

    func setTotal(_ value: Int) {
        guard value > 0, value != total else { return }
        total = value
        AppLog.add("抖音列表：主页显示作品 \(value) 个")
    }

    func setLoggedIn(_ value: Bool) {
        guard value != loggedIn else { return }
        loggedIn = value
        AppLog.add("抖音列表：\(value ? "已登录抖音" : "未登录抖音")")
    }

    /// 登录后从头再读一遍（已经读到的保留，重复的不会再加）
    func restart() {
        cursor = "0"
        failures = 0
        mode = .api
        finished = false
        running = true
        AppLog.add("抖音列表：重新读取")
    }

    /// 处理一次接口请求的结果
    func receiveAPI(status: Int, body: String, url: String) {
        let signed = url.contains("a_bogus")
        guard let page = DouyinList.parse(body, kind: target.kind) else {
            AppLog.add("抖音列表接口：HTTP \(status)，\(body.utf8.count) 字节，签名\(signed ? "有" : "无")，内容读不懂："
                       + String(body.prefix(150)))
            apiFailed()
            return
        }
        var added = 0
        for entry in page.entries where seen.insert(entry.id).inserted {
            entries.append(entry)
            added += 1
        }
        if listTitle == nil { listTitle = page.listTitle }
        AppLog.add("抖音列表接口：HTTP \(status)，签名\(signed ? "有" : "无")，status_code \(page.statusCode.map(String.init) ?? "-")"
                   + (page.statusMessage.map { "（\($0)）" } ?? "")
                   + "，这页 \(page.entries.count) 个，新增 \(added)，共 \(entries.count)，has_more \(page.hasMore)")

        if page.entries.isEmpty && entries.isEmpty {
            apiFailed()
            return
        }
        failures = 0
        // 重新读取时前面几页都是读过的（新增 0），只要还有下一页就继续
        if !page.hasMore || page.entries.isEmpty {
            finished = true
            running = false
        } else if let next = page.nextCursor, next != cursor {
            cursor = next
        } else {
            finished = true
            running = false
        }
    }

    private func apiFailed() {
        failures += 1
        if failures >= 3 && entries.isEmpty {
            AppLog.add("抖音列表：接口连续 \(failures) 次读不到，改为翻网页找链接")
            mode = .scroll
        }
    }

    func receiveDOM(_ json: String) {
        guard let data = json.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        let before = domEntries.count
        for item in list {
            guard let id = item["id"] as? String, domSeen.insert(id).inserted else { continue }
            let text = (item["text"] as? String)?
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0.range(of: "^[\\d.万wW]+$", options: .regularExpression) == nil }
                .first
            domEntries.append(DouyinList.Entry(id: id, title: text ?? "作品 \(id)",
                                               isImagePost: (item["note"] as? Bool) ?? false))
        }
        if mode == .scroll && domEntries.count != before {
            AppLog.add("抖音列表：页面链接里找到 \(domEntries.count) 个")
        }
    }

    func playlist() -> PlaylistInfo {
        let items = result.filter { !$0.isImagePost }.compactMap { entry -> PlaylistItem? in
            guard let link = URL(string: "https://www.douyin.com/video/\(entry.id)") else { return nil }
            return PlaylistItem(videoID: entry.id, title: entry.title, pageURL: link)
        }
        var note = target.kind.label
        if imageCount > 0 { note += "（另有 \(imageCount) 个图文作品，暂不支持，已跳过）" }
        return PlaylistInfo(id: target.id, title: listTitle ?? target.kind.label, items: items, isMix: false,
                            sourceLabel: note)
    }
}

// MARK: - 界面

struct DouyinListSheet: View {
    @StateObject private var collector: DouyinListCollector
    let onDone: (PlaylistInfo?) -> Void
    @Environment(\.dismiss) private var dismiss

    init(target: DouyinList.Target, onDone: @escaping (PlaylistInfo?) -> Void) {
        _collector = StateObject(wrappedValue: DouyinListCollector(target: target))
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            DouyinListWebView(collector: collector)
                .ignoresSafeArea(edges: .bottom)
                .safeAreaInset(edge: .bottom) { statusBar }
                .navigationTitle("读取\(collector.target.kind.label)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            onDone(nil)
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            onDone(collector.playlist())
                            dismiss()
                        }
                        .disabled(collector.videoCount == 0)
                    }
                }
        }
        .interactiveDismissDisabled()
    }

    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if collector.finished {
                    Label("已全部读完", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if collector.running {
                    ProgressView().controlSize(.small)
                }
                Text("已读到 \(collector.videoCount) 个视频"
                     + (collector.imageCount > 0 ? "（图文 \(collector.imageCount) 个跳过）" : ""))
                    .font(.callout.bold())
                Spacer()
                if !collector.finished {
                    Button(collector.running ? "暂停" : "继续") {
                        collector.running.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if collector.incomplete || collector.mode == .scroll {
                    Button("重新读取") { collector.restart() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var hint: String {
        if collector.incomplete, let total = collector.total {
            if collector.loggedIn {
                return "主页显示 \(total) 个，只读到 \(collector.entries.count) 个。可以点「重新读取」再试，或者直接点「完成」先下载这些。"
            }
            return "主页显示 \(total) 个，只读到 \(collector.entries.count) 个：没登录时抖音只给看第一页。"
                + "点网页右上角「登录」（选「验证码登录」用手机号），登录后点「重新读取」。"
        }
        if collector.finished { return "点右上角「完成」，回去勾选要下载的视频。" }
        if collector.mode == .scroll {
            return "直接读列表失败了，正在翻网页找链接（可能不全、也可能混进推荐视频）。"
                + "可以点网页右上角「登录」登录抖音，再点「取消」后重新粘贴链接试试。"
        }
        return "正在一页一页读取列表。出现滑块验证就在网页里拖一下；读够了随时点「完成」。"
    }
}

private struct DouyinListWebView: UIViewRepresentable {
    @ObservedObject var collector: DouyinListCollector

    func makeCoordinator() -> Coordinator { Coordinator(collector: collector) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // 在这里登录过的话，下次还在
        config.defaultWebpagePreferences.preferredContentMode = .desktop

        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = DouyinList.desktopUserAgent
        context.coordinator.start(view)
        view.load(URLRequest(url: collector.target.page))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        let collector: DouyinListCollector
        private weak var webView: WKWebView?
        private var ticker: Task<Void, Never>?

        init(collector: DouyinListCollector) {
            self.collector = collector
        }

        func start(_ view: WKWebView) {
            webView = view
            ticker = Task { @MainActor [weak self] in
                // 等网页和它的安全脚本加载好
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                while !Task.isCancelled {
                    guard let self, let view = self.webView else { break }
                    await self.tick(view)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
        }

        func stop() {
            ticker?.cancel()
        }

        private func tick(_ view: WKWebView) async {
            let active = collector.running && !collector.finished
            if active && collector.mode == .api {
                do {
                    let result = try await view.callAsyncJavaScript(
                        DouyinList.requestScript,
                        arguments: [
                            "kind": collector.target.kind == .mix ? "mix" : "user",
                            "key": collector.target.key,
                            "cursor": collector.cursor,
                        ],
                        contentWorld: .page)
                    let dict = result as? [String: Any] ?? [:]
                    collector.receiveAPI(status: (dict["status"] as? NSNumber)?.intValue ?? 0,
                                         body: dict["body"] as? String ?? "",
                                         url: dict["url"] as? String ?? "")
                } catch {
                    AppLog.add("抖音列表：网页里请求出错：\(error.localizedDescription)")
                    collector.receiveAPI(status: -3, body: "", url: "")
                }
            }
            // 主页上的作品数、有没有登录
            if collector.target.kind == .user,
               let text = try? await view.evaluateJavaScript(
                   "((document.body && document.body.innerText || '').match(/作品\\s*(\\d+)/) || [])[1] || ''") as? String,
               let number = Int(text) {
                collector.setTotal(number)
            }
            let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
            collector.setLoggedIn(cookies.contains {
                $0.name == "sessionid" && !$0.value.isEmpty && $0.domain.lowercased().hasSuffix("douyin.com")
            })

            // 一直顺便看看页面上的链接（备用）；只有备用模式才往下翻
            let scroll = active && collector.mode == .scroll
            if let json = try? await view.evaluateJavaScript("\(DouyinList.scrollScript)(\(scroll))") as? String {
                collector.receiveDOM(json)
            }
        }
    }
}
