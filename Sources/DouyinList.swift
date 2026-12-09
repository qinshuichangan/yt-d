import SwiftUI
import WebKit

/// 抖音合集 / 主页的批量下载。
///
/// 抖音网页版的列表接口要签名（a_bogus），App 自己算不出来，
/// 所以在 App 里打开电脑版网页，让网页自己去请求，
/// 再把网页收到的列表数据「抄」下来（同时从页面上的链接里找作品 ID 作为备用）。
/// 网页弹出登录或滑块验证时，用户可以直接在网页里处理。
enum DouyinList {
    enum Kind {
        case mix
        case user
        var label: String { self == .mix ? "抖音合集" : "抖音主页" }
    }

    struct Target: Identifiable {
        let kind: Kind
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
            return Target(kind: .mix, page: URL(string: "https://www.douyin.com/collection/\(mix)")!)
        }
        if let secUID = Web.firstMatch(path, "/(?:user|share/user)/([A-Za-z0-9_\\-]{20,})") {
            return Target(kind: .user, page: URL(string: "https://www.douyin.com/user/\(secUID)")!)
        }
        return nil
    }

    // MARK: 解析接口数据

    /// 一次接口返回的内容
    struct Page {
        var entries: [Entry] = []
        var hasMore: Bool?
        var listTitle: String?
    }

    static func parse(_ body: String, kind: Kind) -> Page? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["aweme_list"] as? [[String: Any]] else { return nil }
        var page = Page()
        if let more = json["has_more"] as? Bool {
            page.hasMore = more
        } else if let more = json["has_more"] as? NSNumber {
            page.hasMore = more.intValue != 0
        }
        for item in list {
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
}

// MARK: - 收集器

@MainActor
final class DouyinListCollector: ObservableObject {
    let target: DouyinList.Target

    /// 接口里读到的（有标题，最可靠）
    @Published private(set) var entries: [DouyinList.Entry] = []
    /// 页面链接里找到的（接口没抓到时备用）
    @Published private(set) var domEntries: [DouyinList.Entry] = []
    @Published private(set) var listTitle: String?
    @Published private(set) var finished = false
    @Published var autoScroll = true

    private var seen = Set<String>()
    private var domSeen = Set<String>()

    init(target: DouyinList.Target) {
        self.target = target
    }

    /// 最后交给下载的列表
    var result: [DouyinList.Entry] { entries.isEmpty ? domEntries : entries }
    var videoCount: Int { result.filter { !$0.isImagePost }.count }
    var imageCount: Int { result.filter(\.isImagePost).count }

    func receiveAPI(url: String, body: String) {
        guard let page = DouyinList.parse(body, kind: target.kind) else { return }
        for entry in page.entries where seen.insert(entry.id).inserted {
            entries.append(entry)
        }
        if listTitle == nil { listTitle = page.listTitle }
        if page.hasMore == false {
            finished = true
            autoScroll = false
        }
        AppLog.add("抖音列表：接口读到 \(page.entries.count) 个，共 \(entries.count) 个"
                   + (page.hasMore == false ? "（已到底）" : ""))
    }

    func receiveDOM(_ json: String) {
        guard let data = json.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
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
                } else if collector.autoScroll {
                    ProgressView().controlSize(.small)
                }
                Text("已读到 \(collector.videoCount) 个视频"
                     + (collector.imageCount > 0 ? "（图文 \(collector.imageCount) 个跳过）" : ""))
                    .font(.callout.bold())
                Spacer()
                if !collector.finished {
                    Button(collector.autoScroll ? "暂停" : "继续往下翻") {
                        collector.autoScroll.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            Text(collector.finished
                 ? "点右上角「完成」，回去勾选要下载的视频。"
                 : "正在自动往下翻页读取。弹出登录框可以关掉；出现滑块验证就在网页里拖一下。读够了随时点「完成」。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

private struct DouyinListWebView: UIViewRepresentable {
    @ObservedObject var collector: DouyinListCollector

    /// 在网页自己的脚本运行之前装上：抄下列表接口的返回内容
    private static let hookScript = """
    (function () {
      if (window.__dyHooked) return; window.__dyHooked = true;
      var want = /\\/aweme\\/v1\\/web\\/(aweme\\/post|mix\\/aweme|series\\/aweme)\\//;
      function send(u, t) {
        try { if (typeof t === 'string' && t.length) window.webkit.messageHandlers.dyAPI.postMessage({ url: String(u), body: t }); } catch (e) {}
      }
      var of = window.fetch;
      if (of) {
        window.fetch = function (input, init) {
          var u = typeof input === 'string' ? input : (input && input.url) || '';
          return of.apply(this, arguments).then(function (r) {
            if (want.test(u)) { try { r.clone().text().then(function (t) { send(u, t); }); } catch (e) {} }
            return r;
          });
        };
      }
      var oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (m, u) { this.__dyu = String(u || ''); return oo.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function () {
        var x = this;
        if (want.test(x.__dyu || '')) {
          x.addEventListener('load', function () {
            try {
              var t = (x.responseType === '' || x.responseType === 'text') ? x.responseText
                    : (typeof x.response === 'string' ? x.response : JSON.stringify(x.response));
              send(x.__dyu, t);
            } catch (e) {}
          });
        }
        return os.apply(this, arguments);
      };
    })();
    """

    /// 往下翻一页，并把页面上的作品链接交回来
    private static let tickScript = """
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

    func makeCoordinator() -> Coordinator { Coordinator(collector: collector) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // 在这里登录过的话，下次还在
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.userContentController.addUserScript(
            WKUserScript(source: Self.hookScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(context.coordinator, name: "dyAPI")

        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = DouyinList.desktopUserAgent
        context.coordinator.start(view)
        view.load(URLRequest(url: collector.target.page))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "dyAPI")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let collector: DouyinListCollector
        private weak var webView: WKWebView?
        private var ticker: Task<Void, Never>?

        init(collector: DouyinListCollector) {
            self.collector = collector
        }

        func start(_ view: WKWebView) {
            webView = view
            ticker = Task { @MainActor [weak self] in
                // 先等网页加载出来
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                while !Task.isCancelled {
                    guard let self, let view = self.webView else { break }
                    let scroll = self.collector.autoScroll && !self.collector.finished
                    if let json = try? await view.evaluateJavaScript("\(DouyinListWebView.tickScript)(\(scroll))") as? String {
                        self.collector.receiveDOM(json)
                    }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
        }

        func stop() {
            ticker?.cancel()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let dict = message.body as? [String: Any],
                  let body = dict["body"] as? String else { return }
            collector.receiveAPI(url: dict["url"] as? String ?? "", body: body)
        }
    }
}
