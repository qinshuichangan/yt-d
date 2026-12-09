import SwiftUI

struct DownloaderView: View {
    @EnvironmentObject private var router: AppRouter
    @StateObject private var manager = DownloadManager()
    @State private var link = ""
    @State private var photoMessage: String?
    @FocusState private var linkFocused: Bool
    @AppStorage(Clipboard.autoCopyKey) private var autoCopy = false
    @AppStorage(DownloadManager.qualityKey) private var playlistQuality: DownloadManager.Quality = .best
    @AppStorage(DownloadManager.autoDownloadKey) private var autoDownload = false
    @AppStorage(DownloadManager.autoSavePhotosKey) private var autoSavePhotos = false
    @AppStorage(DownloadManager.autoReadClipboardKey) private var autoReadClipboard = false
    @AppStorage(DownloadManager.queueModeKey) private var queueMode = false
    @AppStorage(ChunkedDownloader.threadsKey) private var threads = ChunkedDownloader.threadCount
    @AppStorage(Subtitles.autoKey) private var autoSubtitles = false
    @AppStorage(DownloadHistory.skipDuplicatesKey) private var skipDuplicates = true
    @State private var showAllSubtitles = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var lastPasteboardChange = -1
    @State private var showPlaylistItems = true
    @State private var logCopied = false

    var body: some View {
        NavigationStack {
            Form {
                inputSection

                if manager.isFetching {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("正在解析…").foregroundStyle(.secondary)
                        }
                    }
                }

                if let playlist = manager.playlist {
                    playlistSection(playlist)
                }

                if let info = manager.info {
                    infoSection(info)
                    optionsSection(info)
                    if info.subtitles != nil {
                        subtitleSection(info)
                    }
                }

                if manager.isDownloading {
                    progressSection
                }

                if let url = manager.finishedURL {
                    finishedSection(url)
                }

                if let url = manager.duplicateURL {
                    duplicateSection(url)
                }

                if let message = manager.batchMessage {
                    Section {
                        Label(message, systemImage: manager.failedDownloads.isEmpty
                              ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(manager.failedDownloads.isEmpty ? .green : .orange)
                        NavigationLink {
                            LibraryView()
                        } label: {
                            Label("去「已下载」查看", systemImage: "folder")
                        }
                    }

                    if !manager.failedDownloads.isEmpty {
                        Section {
                            ForEach(manager.failedDownloads) { failed in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(failed.item.title).font(.callout).lineLimit(2)
                                    Text(failed.reason).font(.caption).foregroundStyle(.red).lineLimit(3)
                                }
                            }
                            let retryCount = manager.failedDownloads.filter(\.retryable).count
                            if retryCount > 0 {
                                Button {
                                    manager.retryFailed(playlistQuality)
                                } label: {
                                    Label("重试这 \(retryCount) 个", systemImage: "arrow.clockwise")
                                }
                                .disabled(manager.isBusy)
                            }
                        } header: {
                            Text("下载失败的视频")
                        } footer: {
                            Text("会员专享、私人、已删除的视频重试也没用，不会参与重试。其他的重试会用上面选的画质，一直失败的话可以换「快速」再试。")
                        }
                    }
                }

                if queueMode || !manager.queue.isEmpty || manager.currentJob != nil || !manager.queueRecords.isEmpty {
                    queueSection
                }

                if let message = manager.errorMessage {
                    Section {
                        Text(message).foregroundStyle(.red)
                        copyLogButton
                    }
                }

                Section {
                    NavigationLink {
                        LoginListView()
                    } label: {
                        Label("登录网站（小红书、B站、Instagram）", systemImage: "person.crop.circle")
                    }
                    copyLogButton
                    Toggle("队列模式", isOn: $queueMode)
                    Toggle("自动读取剪贴板里的链接", isOn: $autoReadClipboard)
                    Toggle("粘贴链接后自动下载", isOn: $autoDownload)
                    Picker("默认画质", selection: $playlistQuality) {
                        ForEach(DownloadManager.Quality.allCases) { quality in
                            Text(quality.rawValue).tag(quality)
                        }
                    }
                    Toggle("自动下载时跳过已经下载过的", isOn: $skipDuplicates)
                    Toggle("下载视频时同时下载字幕（日语优先）", isOn: $autoSubtitles)
                    Toggle("下载完成后自动保存到相册", isOn: $autoSavePhotos)
                    Toggle("下载完成后自动复制到剪贴板", isOn: $autoCopy)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("下载线程数")
                            Spacer()
                            Text(threads <= 1 ? "1（单线程）" : "\(threads)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(threads) },
                                set: { threads = Int($0.rounded()) }
                            ),
                            in: 1...Double(ChunkedDownloader.maxThreads),
                            step: 1
                        ) {
                            Text("下载线程数")
                        } minimumValueLabel: {
                            Text("1").font(.caption)
                        } maximumValueLabel: {
                            Text("\(ChunkedDownloader.maxThreads)").font(.caption)
                        }
                    }
                } header: {
                    Text("设置")
                } footer: {
                    Text("登录网站：小红书在海外经常要求登录；B站登录后能下 1080p；Instagram 不登录经常读不到视频。\n队列模式：正在下载时，新的链接（自动读取剪贴板、粘贴、分享菜单）会排队，下完一个自动开始下一个；队列里的都会自动下载（YouTube 用默认画质，其他网站用第一个选项）。建议同时打开「自动读取剪贴板里的链接」，这样复制完链接回到 App 就会自动加进队列。\n自动读取剪贴板：打开 App 时，如果剪贴板里是 YouTube、抖音、TikTok、B站、小红书、X、Instagram 的链接，就自动填进来。iOS 每次会问「允许粘贴吗」，不想被问可以去 设置 → 视频工具 → 从其他 App 粘贴 → 允许。\n自动下载：点「粘贴」或从分享菜单打开后，直接下载单个视频（YouTube 按默认画质，其他网站下载第一个选项，一般是无水印原画）。播放列表仍会先列出来让你勾选。\n跳过已经下载过的：自动下载、队列里遇到之前下过（文件还在「已下载」里）的视频就不再下载；手动点格式还是会下载。播放列表里下载过的默认不勾选。\n同时下载字幕：YouTube、B站（要登录）的视频下载完后，自动存一份 srt 字幕，和视频同名，顺序是日语 > 中文 > 英语 > 其他；也可以在「字幕」里手动选。\n自动保存到相册：音频文件不会存进相册。\n下载线程数：大于 1 时同时开多条连接分段下载，抖音等单条连接被限速时会快很多。一般 4～16 就够了，开太多可能被服务器拒绝、也更费电；出现下载失败就调小再试（1 = 单线程）。")
                }
            }
            .navigationTitle("下载")
            .onAppear(perform: consumePendingLink)
            .onAppear { manager.resumeRestoredQueue() }
            .onChange(of: router.pendingLink) { _ in consumePendingLink() }
            .onAppear(perform: checkClipboard)
            .onChange(of: scenePhase) { phase in
                if phase == .active { checkClipboard() }
            }
            .sheet(item: $manager.douyinListTarget) { target in
                DouyinListSheet(target: target) { list in
                    manager.useDouyinList(list)
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        LibraryView()
                    } label: {
                        Label("已下载", systemImage: "folder")
                    }
                }
            }
        }
    }

    // MARK: 日志

    private var copyLogButton: some View {
        Button {
            UIPasteboard.general.string = AppLog.text()
            // 日志里有网址，别让「自动读取剪贴板」把它当成新链接
            lastPasteboardChange = UIPasteboard.general.changeCount
            logCopied = true
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                logCopied = false
            }
        } label: {
            Label(logCopied ? "已复制，粘贴给 Claude 就行" : "复制运行日志",
                  systemImage: logCopied ? "checkmark" : "doc.on.clipboard")
        }
    }

    // MARK: 自动读取剪贴板

    private func checkClipboard() {
        guard autoReadClipboard, queueMode || !manager.isBusy else { return }
        let pasteboard = UIPasteboard.general
        let count = pasteboard.changeCount
        guard count != lastPasteboardChange else { return }  // 同一次复制只处理一次

        // 先判断是不是网址（这一步不会触发系统的粘贴提示）
        pasteboard.detectPatterns(for: [.probableWebURL]) { result in
            DispatchQueue.main.async {
                lastPasteboardChange = count
                guard case .success(let patterns) = result, patterns.contains(.probableWebURL),
                      let text = pasteboard.string,
                      let url = DownloadManager.extractURL(from: text),
                      DownloadManager.isSupportedLink(url),
                      queueMode || !manager.isBusy else { return }
                linkFocused = false
                photoMessage = nil
                if !manager.isBusy { link = text }
                manager.submit(text, autoDownload: autoDownload)
            }
        }
    }

    // MARK: 从快捷指令打开（ytdl://download?url=...）

    private func consumePendingLink() {
        guard let url = router.pendingLink else { return }
        router.pendingLink = nil
        handleIncoming(url)
    }

    private func handleIncoming(_ url: URL) {
        guard url.scheme?.lowercased() == "ytdl" else { return }
        var text: String?
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let value = comps.queryItems?.first(where: { $0.name == "url" })?.value,
           !value.isEmpty {
            text = value
        } else {
            // 兼容 ytdl://https://... 这种直接拼接的写法
            let raw = url.absoluteString.dropFirst("ytdl://".count)
            text = String(raw).removingPercentEncoding ?? String(raw)
        }
        guard let text, !text.isEmpty else { return }
        link = text
        linkFocused = false
        photoMessage = nil
        if queueMode {
            manager.submit(text, autoDownload: autoDownload)
        } else if !manager.isDownloading {
            // 正在下载时只填入链接，不打断当前下载
            manager.fetch(text, autoDownload: autoDownload)
        }
    }

    // MARK: 输入链接

    private var inputSection: some View {
        Section {
            TextField("粘贴视频链接", text: $link, axis: .vertical)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($linkFocused)
            HStack {
                Button {
                    if let text = UIPasteboard.general.string {
                        if queueMode {
                            if !manager.isBusy { link = text }
                            linkFocused = false
                            photoMessage = nil
                            manager.submit(text, autoDownload: true)
                            return
                        }
                        link = text
                        if autoDownload {
                            linkFocused = false
                            photoMessage = nil
                            manager.fetch(text, autoDownload: true)
                        }
                    }
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button(queueMode && (manager.isBusy || manager.currentJob != nil) ? "加入队列" : "解析") {
                    linkFocused = false
                    photoMessage = nil
                    manager.submit(link, autoDownload: autoDownload)
                }
                .buttonStyle(.borderedProminent)
                .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (manager.isBusy && !queueMode))
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("支持 YouTube、抖音、TikTok、B站、小红书、X（推特），其他网站也会尝试从网页里找视频。在 App 里点「分享」→「复制链接」，再回来点「粘贴」。")
                Text("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
            }
        }
    }

    // MARK: 队列

    private var queueSection: some View {
        Section {
            if let job = manager.currentJob {
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在处理").font(.caption).foregroundStyle(.secondary)
                        Text(manager.info?.title ?? job.label).font(.callout).lineLimit(2)
                    }
                }
            }
            if manager.queue.isEmpty && manager.currentJob == nil {
                Text("队列是空的。复制链接回到 App，或点「粘贴」，就会自动开始下载。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(manager.queue.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Text(item.label).font(.callout).lineLimit(2)
                }
            }
            .onDelete(perform: manager.removeFromQueue)

            if !manager.queue.isEmpty {
                Button("清空等待中的（\(manager.queue.count) 个）", role: .destructive) { manager.clearQueue() }
            }

            if !manager.queueRecords.isEmpty {
                DisclosureGroup("已处理 \(manager.queueRecords.count) 个（成功 \(manager.queueSuccessCount) 个）") {
                    ForEach(manager.queueRecords) { record in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: record.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(record.ok ? .green : .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.title).font(.callout).lineLimit(2)
                                Text(record.message).font(.caption)
                                    .foregroundStyle(record.ok ? Color.secondary : Color.red)
                                    .lineLimit(3)
                            }
                        }
                    }
                    Button("清空记录") { manager.clearQueueRecords() }
                }
            }
        } header: {
            Text("下载队列")
        } footer: {
            if let notice = manager.queueNotice {
                Text(notice)
            } else {
                Text("左滑可以删除等待中的链接。点「取消」只跳过当前这个，队列会继续。")
            }
        }
    }

    // MARK: 播放列表

    private func playlistSection(_ playlist: PlaylistInfo) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.title).font(.headline)
                Text(playlist.isBilibiliParts
                     ? "共 \(playlist.items.count) P（上面的格式只下载当前这一 P）"
                     : "\(playlist.items.count) 个视频" + (playlist.isMix ? "（YouTube 自动合辑）" : "")
                       + (playlist.sourceLabel.map { " · \($0)" } ?? ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup(isExpanded: $showPlaylistItems) {
                HStack {
                    Button("全选") { manager.selectAll(true) }
                    Spacer()
                    Button("全不选") { manager.selectAll(false) }
                }
                .buttonStyle(.borderless)
                .font(.callout)

                ForEach(Array(playlist.items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        manager.toggleSelection(item)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: manager.selectedIDs.contains(item.videoID)
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(manager.selectedIDs.contains(item.videoID)
                                                 ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(index + 1). \(item.title)")
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if manager.isDownloaded(item) {
                                    Text("已下载过").font(.caption2).foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                    // 下载中也能勾选（只有「下载选中的」按钮要等下载结束）
                }
            } label: {
                Text("选择要下载的视频（已选 \(manager.selectedIDs.count)/\(playlist.items.count)）")
            }

            if playlist.sourceLabel == nil {
                Picker("画质", selection: $playlistQuality) {
                    ForEach(DownloadManager.Quality.allCases) { quality in
                        Text(quality.rawValue).tag(quality)
                    }
                }
            }

            Button {
                photoMessage = nil
                // 抖音只有无水印原画一种，固定用最高画质
                manager.downloadPlaylist(playlist.sourceLabel == nil ? playlistQuality : .best)
            } label: {
                Label("下载选中的（\(manager.selectedIDs.count) 个）", systemImage: "square.and.arrow.down.on.square")
            }
            .disabled(manager.isBusy || manager.selectedIDs.isEmpty)
        } header: {
            Text(playlist.isBilibiliParts ? "分P 批量下载" : (playlist.sourceLabel != nil ? "批量下载" : "播放列表"))
        } footer: {
            let downloaded = manager.downloadedCount
            Text("会一个接一个依次下载，切到后台也会继续。失败的会先跳过，最后可以重试。"
                 + (downloaded > 0 ? "\n其中 \(downloaded) 个之前下载过，默认没有勾选。" : ""))
        }
    }

    // MARK: 视频信息

    private func infoSection(_ info: VideoInfo) -> some View {
        Section {
            if let thumb = info.thumbnail {
                AsyncImage(url: thumb) { image in
                    image.resizable().aspectRatio(16 / 9, contentMode: .fill)
                } placeholder: {
                    Color.secondary.opacity(0.15).aspectRatio(16 / 9, contentMode: .fit)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
            }
            Text(info.title).font(.headline)
            if let hit = manager.duplicate, manager.duplicateURL == nil {
                NavigationLink {
                    PlayerView(url: hit.file)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("之前下载过（\(DownloadHistory.dateText(hit.date))）", systemImage: "clock.arrow.circlepath")
                            .foregroundStyle(.orange)
                        Text(hit.file.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    // MARK: 字幕

    private func subtitleSection(_ info: VideoInfo) -> some View {
        Section {
            switch manager.subtitleState {
            case .unavailable:
                EmptyView()
            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在找字幕…").foregroundStyle(.secondary)
                }
            case .none:
                Text(Self.noSubtitleText(info)).font(.callout).foregroundStyle(.secondary)
            case .failed(let reason):
                Text("没能读到字幕列表：\(reason)").font(.callout).foregroundStyle(.red)
            case .loaded:
                let tracks = manager.subtitleTracks
                let shown = showAllSubtitles ? tracks : Array(tracks.prefix(4))
                ForEach(shown) { track in
                    Button {
                        manager.saveSubtitle(track)
                    } label: {
                        HStack {
                            Text(track.name).foregroundStyle(.primary)
                            Spacer()
                            if manager.savingSubtitle == track.id {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.down.doc").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(manager.savingSubtitle != nil)
                }
                if tracks.count > 4 {
                    Button(showAllSubtitles ? "收起" : "显示全部 \(tracks.count) 条") {
                        withAnimation { showAllSubtitles.toggle() }
                    }
                    .font(.callout)
                }
            }
            if let message = manager.subtitleMessage {
                Text(message).font(.callout)
                    .foregroundStyle(manager.savedSubtitle == nil ? Color.red : Color.primary)
            }
            if let file = manager.savedSubtitle {
                ShareLink(item: file) {
                    Label("分享这个字幕文件", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            Text("字幕（存成 srt）")
        } footer: {
            Text("点一条就保存，文件名和视频一样（例如「视频名.ja.srt」），在「已下载」的播放页和「文件」App 里都能找到。日语排在最前面。")
        }
    }

    private static func noSubtitleText(_ info: VideoInfo) -> String {
        if case .site(.bilibili, _)? = info.source, !WebLogin.isLoggedIn(.bilibili) {
            return "没有找到字幕。B站的字幕一般要登录后才看得到，可以在下面「登录网站」登录 B站 再试。"
        }
        return "这个视频没有字幕"
    }

    // MARK: 下载过的

    private func duplicateSection(_ url: URL) -> some View {
        Section {
            Label("之前下载过，这次没有重复下载", systemImage: "clock.arrow.circlepath")
                .foregroundStyle(.orange)
            NavigationLink {
                PlayerView(url: url)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("打开已下载的文件")
                    Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        } footer: {
            Text("想再下一份的话，点上面「选择格式」里的选项就行。不想自动跳过可以在设置里关掉「自动下载时跳过已经下载过的」。")
        }
    }

    private func optionsSection(_ info: VideoInfo) -> some View {
        Section("选择格式") {
            ForEach(info.options) { option in
                Button {
                    photoMessage = nil
                    manager.download(option)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.label).foregroundStyle(.primary)
                        Text(option.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(manager.isBusy)
            }
        }
    }

    // MARK: 进度

    private var progressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(manager.statusText)
                    Spacer()
                    Text("\(Int(manager.progress * 100))%"
                         + (manager.speedText.isEmpty ? "" : "（\(manager.speedText)）"))
                        .monospacedDigit()
                }
                ProgressView(value: manager.progress)
                if !manager.sizeText.isEmpty {
                    Text(manager.sizeText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("取消", role: .destructive) { manager.cancel() }
        } footer: {
            Text("可以切到别的 App 或锁屏，下载会在后台继续。")
        }
    }

    // MARK: 完成

    private func finishedSection(_ url: URL) -> some View {
        Section {
            Label("下载完成", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)

            if !MediaFiles.isAudio(url) {
                Button {
                    Task { photoMessage = await PhotoSaver.save(url) }
                } label: {
                    Label("存到相册", systemImage: "photo.badge.plus")
                }
            }
            Button {
                photoMessage = Clipboard.copyFile(url) ? "已复制到剪贴板，去微信里粘贴就行" : "复制失败"
            } label: {
                Label("复制到剪贴板", systemImage: "doc.on.doc")
            }
            ShareLink(item: url) {
                Label("分享 / 存到其他地方", systemImage: "square.and.arrow.up")
            }
            Button {
                router.edit(url)
            } label: {
                Label("剪辑 / 转换 / 压缩", systemImage: "scissors")
            }
            if let saved = manager.photoSaveMessage, photoMessage == nil {
                Text(saved).font(.callout)
            }
            if manager.copiedToClipboard && photoMessage == nil {
                Text("已自动复制到剪贴板，去微信里粘贴就行").font(.callout)
            }
            if let photoMessage {
                Text(photoMessage).font(.callout)
            }
        } footer: {
            Text("文件也在「文件」App →「我的 iPhone」→「视频工具」里。")
        }
    }
}
