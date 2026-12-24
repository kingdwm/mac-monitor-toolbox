import AppKit
import Combine
import CryptoKit
import Foundation

/// 程序自己的信息，显示在"关于"面板和主窗口底部。
/// 直接运行编译出来的程序文件（没有打包、没有 Info.plist）时读不到版本号：写成"开发版"，别写成一个问号
enum AppInfo {
    static let author = "king大魔王"
    static let repository = "kingdwm/mac-monitor-toolbox"
    static let homepage = URL(string: "https://github.com/\(repository)")!
    static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—" }
}

/// 更新过程中的各种失败，message 是给用户看的那一句
enum UpdateError: Error {
    case network(String)
    case offline
    case rateLimited
    case http(Int)
    case badData
    case digestMismatch
    case unexpectedBundle
    case mountFailed(String)
    case cannotReplace(String)

    var message: String {
        switch self {
        case .network(let text): return "连不上 GitHub（\(text)）。稍后再试，或者到发布页面手动下载。"
        case .offline: return "现在没有连上网。连上以后再试，或者到发布页面手动下载。"
        case .rateLimited: return "GitHub 那边暂时限制了查询次数，过一小时再试。"
        case .http(let code): return "GitHub 返回了 \(code)。到发布页面手动下载吧。"
        case .badData: return "GitHub 返回的内容看不懂。到发布页面手动下载吧。"
        case .digestMismatch: return "下载下来的安装包和 GitHub 上记录的校验值对不上，已经丢掉，没有安装。"
        case .unexpectedBundle: return "安装包里的 PowerBar 和要更新的版本对不上，没有安装。"
        case .mountFailed(let text): return "安装镜像打不开（\(text)）。"
        case .cannotReplace(let text): return "没法替换正在运行的这份 PowerBar（\(text)）。到发布页面手动下载后，拖进\"应用程序\"替换。"
        }
    }

    /// 把系统的网络错误分一分：没连上网和一般的网络抖动不一样，前者马上重试没有用
    static func from(_ error: Error) -> UpdateError {
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain, failure.code == NSURLErrorNotConnectedToInternet { return .offline }
        return .network(failure.localizedDescription)
    }

    /// 隔一会儿再试有没有希望：网络抖一下、GitHub 临时出错值得再试；没网、被限制查询次数就不用试了
    var worthRetrying: Bool {
        switch self {
        case .network: return true
        case .http(let code): return code == 408 || code >= 500
        default: return false
        }
    }
}

/// 检查更新：问 GitHub 上最新的发布版本，和自己的比；有新的就提示，点一下自己下载、校验、替换、重启。
/// 只连 GitHub：每一个请求（包括跳转）发出去之前都核对是不是 https、主机名在不在名单里。
/// 查的时候只带一个普通的 HTTP 请求（里面有 PowerBar 的版本号），不带这台机器的任何信息。
final class Updater: NSObject, ObservableObject {
    static let shared = Updater()

    /// GitHub 上的一个发布版本
    struct Release: Equatable {
        let tag: String
        let numbers: [Int]
        let name: String
        let notes: String
        let page: URL
        /// 发布时附带的 PowerBar.dmg；没有附带时为 nil
        let asset: Asset?

        struct Asset: Equatable {
            let name: String
            let url: URL
            let size: Int
            /// GitHub 记下的 SHA-256，形如 sha256:…
            let digest: String?
        }

        /// 不带 v 的版本号
        var version: String { numbers.map(String.init).joined(separator: ".") }
        /// 发布说明的第一段，给提示条用（去掉 Markdown 的记号）
        var brief: String {
            let paragraph = notes.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
            return String(paragraph)
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "#*>- \t"))
        }
    }

    enum Phase: Equatable {
        case idle
        case checking
        /// 最新版本就是现在这个
        case upToDate(String)
        case available(Release)
        /// 下载进度 0…1
        case downloading(Double)
        case installing
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// 上次问 GitHub 的时间（问没问成都算）
    @Published private(set) var lastChecked: Date?
    /// 这次运行里点过"以后再说"的版本：主窗口和面板里不再提示，右键菜单里还留着
    @Published private var dismissed: Set<String> = []
    /// 最近一次查到的新版本。下载失败、被取消以后 phase 不再是 .available，重试和取消时用它
    private(set) var lastRelease: Release?
    private var checking = false
    private var transfer: Transfer?
    private var timer: Timer?
    private var cancelledByUser = false
    private static let releaseKey = "pb.update.release"
    private static let checkedKey = "pb.update.lastChecked"
    /// 多久自动查一次
    private static let interval: TimeInterval = 6 * 3600

    override init() {
        lastChecked = UserDefaults.standard.object(forKey: Self.checkedKey) as? Date
        super.init()
        // 上次查到有新版本的话，不等网络，先把它显示出来
        if let release = Self.storedRelease, Self.isUpdate(release.numbers) {
            phase = .available(release)
            lastRelease = release
        }
    }

    // MARK: - 版本号

    /// 正在运行的版本，形如 0.5.4；调试时用 POWERBAR_UPDATE_CURRENT 换一个
    static var current: [Int] {
        if let fake = ProcessInfo.processInfo.environment["POWERBAR_UPDATE_CURRENT"] { return parseVersion(fake) ?? [] }
        return parseVersion(AppInfo.version) ?? []
    }

    /// v0.5.4 / 0.5.4 → [0, 5, 4]；不是这种写法返回 nil
    static func parseVersion(_ tag: String) -> [Int]? {
        let text = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        let parts = text.split(separator: ".")
        guard (2...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        return parts.map { Int($0) ?? 0 }
    }

    /// a 是不是比 b 新（位数不够的补 0：0.5 比 0.5.0 旧，不比 0.5.1 新）
    static func isNewer(_ a: [Int], than b: [Int]) -> Bool {
        guard !a.isEmpty else { return false }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// GitHub 上的这个版本对"正在运行的这一份"算不算更新。自己是什么版本都不知道时（没打包、直接运行的程序文件）
    /// 不算：不然它会提示"有新版本"、下载完却没法安装（2026-12-24 一个这样跑起来的测试实例真被点了更新）
    static func isUpdate(_ numbers: [Int]) -> Bool {
        !current.isEmpty && isNewer(numbers, than: current)
    }

    // MARK: - 状态

    var available: Release? {
        if case .available(let release) = phase { return release }
        return nil
    }

    var isBusy: Bool {
        switch phase {
        case .downloading, .installing: return true
        default: return false
        }
    }

    var isChecking: Bool { checking }

    func isDismissed(_ release: Release) -> Bool {
        dismissed.contains(release.tag)
    }

    func dismiss(_ release: Release) {
        dismissed.insert(release.tag)
    }

    private static let todayFormatter: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "今天 HH:mm"
        return format
    }()

    private static let dateFormatter: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "M 月 d 日 HH:mm"
        return format
    }()

    /// 设置卡片和主窗口底部显示的一行：上次什么时候查的，结果是什么
    var statusLine: String {
        var parts: [String] = []
        if let lastChecked {
            let format = Calendar.current.isDateInToday(lastChecked) ? Self.todayFormatter : Self.dateFormatter
            parts.append("上次检查：\(format.string(from: lastChecked))")
        }
        switch phase {
        case .checking: parts.append("正在检查…")
        case .upToDate: parts.append("已是最新版本")
        case .available(let release): parts.append("有新版本 \(release.tag)")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 检查

    /// 启动一会儿后查一次，之后每隔几小时再查。没联网、连不上 GitHub 都不出声
    func startAutomaticChecks() {
        guard timer == nil, !RenderMode.isActive else { return }
        // 即使启动时关着自动检查也把 6 小时定时器挂上（每次回调再看开关），后续打开开关也能生效
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            guard let self, Settings.checkUpdates else { return }
            self.check(manual: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, Settings.checkUpdates else { return }
            self.check(manual: false)
        }
    }

    /// manual：用户点的，检查期间显示"正在检查"，失败了也把原因显示出来。
    /// announce：从右键菜单或程序菜单点的，那里没有地方显示结果，查完用对话框或主窗口告诉用户
    func check(manual: Bool, announce: Bool = false) {
        guard !isBusy, !checking else {
            if announce, case .downloading(let progress) = phase {
                presentAlert("正在下载更新", "已经下好了 \(Int(progress * 100))%，等它装完会自动重新启动。")
            }
            return
        }
        // 新的一轮：排在后面的旧重试（见 finishCheck）就此作废。
        // 手动检查期间界面上一直是"正在检查…"，等重试时又点一次的话，失败以后要回到的是更早的那个样子
        if manual, case .checking = phase {} else { manualCheckOrigin = phase }
        checkGeneration += 1
        attemptCheck(manual: manual, announce: announce, attempt: 0,
                     previous: manual ? manualCheckOrigin : phase, generation: checkGeneration)
    }

    /// 这一手动检查开始之前 phase 是什么
    private var manualCheckOrigin: Phase = .idle

    /// 这几轮重试的编号。重试是排在后面过一会儿才跑的，期间用户又点了"检查更新"的话，旧的那次重试就不跑了
    private var checkGeneration = 0

    /// 问 GitHub 一次。GitHub 的连接时通时断，失败以后隔一会儿再试：用户点的等一两秒就重试，
    /// 自动检查的（比如刚登录时网络还没连上）等得久一些。每一组是每次重试前等几秒，试完为止
    private static let quickRetryDelays: [TimeInterval] = [1, 3]
    private static let autoRetryDelays: [TimeInterval] = [30, 120, 600]
    /// 安装包才 1 MB 多，断了就从头再下一遍（比续传省事），最多再试这么几次
    private static let downloadRetryDelays: [TimeInterval] = [1, 3]

    private func attemptCheck(manual: Bool, announce: Bool, attempt: Int, previous: Phase, generation: Int) {
        checking = true
        if manual { phase = .checking }
        let request = URLRequest(url: Self.latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        Self.apiSession.dataTask(with: request) { [weak self] data, response, error in
            let outcome = Self.parse(data: data, response: response, error: error)
            DispatchQueue.main.async {
                self?.finishCheck(outcome, manual: manual, announce: announce, previous: previous, attempt: attempt, generation: generation)
            }
        }.resume()
    }

    private func finishCheck(_ outcome: Outcome, manual: Bool, announce: Bool, previous: Phase, attempt: Int, generation: Int) {
        checking = false
        // 自动检查失败后只在开关还开着时重试
        if case .failed(let failure) = outcome, failure.worthRetrying,
           attempt < ((manual || announce) ? Self.quickRetryDelays : Self.autoRetryDelays).count,
           manual || announce || Settings.checkUpdates {
            let delay = ((manual || announce) ? Self.quickRetryDelays : Self.autoRetryDelays)[attempt]
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, generation == self.checkGeneration, !self.isBusy, !self.checking else { return }
                // 用户点的检查，等着重试的这几秒界面上还是"正在检查…"（phase 没动过）
                self.attemptCheck(manual: manual, announce: announce, attempt: attempt + 1, previous: previous, generation: generation)
            }
            return
        }
        // 问完了记下时间，设置里显示"上次检查"
        let now = Date()
        lastChecked = now
        UserDefaults.standard.set(now, forKey: Self.checkedKey)
        switch outcome {
        case .available(let release):
            persist(release)
            lastRelease = release
            phase = .available(release)
            if announce {
                // 主窗口里有"立即更新"的按钮，把它打开就够了
                StatusBarController.shared?.showDashboard()
            }
        case .upToDate(let tag):
            persist(nil)
            phase = .upToDate(tag)
            if announce { presentAlert("已是最新版本", "PowerBar \(AppInfo.version) 已经是最新版本。") }
        case .failed(let failure):
            // 自动检查失败就不出声，保持原样（原来提示着有新版本就接着提示）
            if manual {
                fail(failure.message, restoring: previous)
            } else {
                phase = previous
            }
            if announce { presentAlert("检查更新失败", failure.message) }
        }
    }

    /// 问一次 GitHub 的结果
    enum Outcome {
        case available(Release)
        case upToDate(String)
        case failed(UpdateError)
    }

    private static var latestURL: URL { URL(string: "https://api.github.com/repos/\(AppInfo.repository)/releases/latest")! }

    /// 问 GitHub 要来的 JSON
    private struct ReleaseJSON: Decodable {
        struct AssetJSON: Decodable {
            let name: String
            let size: Int
            let digest: String?
            let browser_download_url: String
        }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let assets: [AssetJSON]
    }

    /// 把 GitHub 的回答整理成"有新版本 / 已是最新 / 失败"
    private static func parse(data: Data?, response: URLResponse?, error: Error?) -> Outcome {
        if let error { return .failed(UpdateError.from(error)) }
        guard let http = response as? HTTPURLResponse else { return .failed(.badData) }
        switch http.statusCode {
        case 200: break
        case 403, 429: return .failed(.rateLimited)
        default: return .failed(.http(http.statusCode))
        }
        guard let data, let json = try? JSONDecoder().decode(ReleaseJSON.self, from: data),
              let numbers = parseVersion(json.tag_name) else { return .failed(.badData) }
        // 页面地址和安装包地址必须是这个项目自己的页面：别的地址一概不认
        guard let page = URL(string: json.html_url), Hosts.isAllowed(page),
              page.path.hasPrefix("/\(AppInfo.repository)/releases/") else { return .failed(.badData) }
        guard isUpdate(numbers) else { return .upToDate(json.tag_name) }
        var asset: Release.Asset?
        for item in json.assets where item.name == "PowerBar.dmg" {
            guard let url = URL(string: item.browser_download_url), Hosts.isAllowed(url),
                  url.path == "/\(AppInfo.repository)/releases/download/\(json.tag_name)/PowerBar.dmg" else { continue }
            asset = Release.Asset(name: item.name, url: url, size: item.size, digest: item.digest)
        }
        return .available(Release(tag: json.tag_name, numbers: numbers, name: json.name ?? json.tag_name,
                                  notes: json.body ?? "", page: page, asset: asset))
    }

    /// 不走界面，直接问一次并等结果（命令行 --check-update 用）
    func checkNow() -> Outcome {
        let request = URLRequest(url: Self.latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        var outcome: Outcome = .failed(.network("没有结果"))
        let semaphore = DispatchSemaphore(value: 0)
        Self.apiSession.dataTask(with: request) { data, response, error in
            outcome = Self.parse(data: data, response: response, error: error)
            semaphore.signal()
        }.resume()
        semaphore.wait()
        return outcome
    }

    /// 按标签号取一个发布版本（--install-update [标签] 用；不传标签时取最新发布版本）
    func fetch(tag: String?) -> Result<Release, UpdateError> {
        let url: URL
        if let tag {
            guard Self.parseVersion(tag) != nil else { return .failure(.badData) }
            guard let tagURL = URL(string: "https://api.github.com/repos/\(AppInfo.repository)/releases/tags/\(tag)") else { return .failure(.badData) }
            url = tagURL
        } else {
            url = Self.latestURL
        }
        var result: Result<Release, UpdateError> = .failure(.badData)
        let semaphore = DispatchSemaphore(value: 0)
        Self.apiSession.dataTask(with: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)) { data, response, error in
            defer { semaphore.signal() }
            if let error {
                result = .failure(.network(error.localizedDescription))
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(http.statusCode == 403 || http.statusCode == 429 ? .rateLimited : .http(http.statusCode))
            } else if let data, let json = try? JSONDecoder().decode(ReleaseJSON.self, from: data),
                      let numbers = Self.parseVersion(json.tag_name),
                      (tag == nil || json.tag_name == tag),
                      let page = URL(string: json.html_url), Hosts.isAllowed(page),
                      page.path.hasPrefix("/\(AppInfo.repository)/releases/") {
                var asset: Release.Asset?
                for item in json.assets where item.name == "PowerBar.dmg" {
                    guard let download = URL(string: item.browser_download_url), Hosts.isAllowed(download),
                          download.path == "/\(AppInfo.repository)/releases/download/\(json.tag_name)/PowerBar.dmg" else { continue }
                    asset = Release.Asset(name: item.name, url: download, size: item.size, digest: item.digest)
                }
                result = .success(Release(tag: json.tag_name, numbers: numbers, name: json.name ?? json.tag_name,
                                          notes: json.body ?? "", page: page, asset: asset))
            }
        }.resume()
        semaphore.wait()
        return result
    }

    /// 查到的结果记在设置里：下次启动时先把它显示出来，查到"已是最新"再清掉
    private static var storedRelease: Release? {
        guard let dict = UserDefaults.standard.dictionary(forKey: releaseKey),
              let tag = dict["tag"] as? String, let numbers = parseVersion(tag),
              let pageString = dict["page"] as? String, let page = URL(string: pageString), Hosts.isAllowed(page) else { return nil }
        var asset: Release.Asset?
        if let urlString = dict["url"] as? String, let url = URL(string: urlString), Hosts.isAllowed(url) {
            let storedDigest = (dict["digest"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            asset = Release.Asset(name: "PowerBar.dmg", url: url, size: dict["size"] as? Int ?? 0, digest: storedDigest)
        }
        return Release(tag: tag, numbers: numbers, name: dict["name"] as? String ?? tag, notes: dict["notes"] as? String ?? "",
                       page: page, asset: asset)
    }

    private func persist(_ release: Release?) {
        guard let release else {
            UserDefaults.standard.removeObject(forKey: Self.releaseKey)
            return
        }
        var dict: [String: Any] = ["tag": release.tag, "name": release.name, "notes": release.notes, "page": release.page.absoluteString]
        if let asset = release.asset {
            dict["url"] = asset.url.absoluteString
            dict["size"] = asset.size
            if let digest = asset.digest, !digest.isEmpty {
                dict["digest"] = digest
            }
        }
        UserDefaults.standard.set(dict, forKey: Self.releaseKey)
    }

    /// 问 GitHub 的那次请求不跟着跳转走：接口地址不会跳转，真要跳就是不对劲
    private static let apiSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["Accept": "application/vnd.github+json"]
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    // MARK: - 下载并安装

    /// 从右键菜单点"立即更新"：点了会重新启动，先问一句
    func downloadAndInstallAskingFirst() {
        guard let release = available, !isBusy else { return }
        // 对话框和随后的下载进度都是 PowerBar 自己的窗口，前台不用还给别人
        StatusBarController.shared?.appToRestore = nil
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "下载并安装 \(release.tag)？"
        alert.informativeText = "会自动下载安装包并校验，替换掉现在这份 PowerBar（\(AppInfo.version)），然后重新启动。"
        alert.addButton(withTitle: "更新并重新启动")
        alert.addButton(withTitle: "取消")
        RunLoop.main.perform(inModes: [.common]) {
            // 右键菜单还开着的时候主队列的块不跑，对话框要等它关掉再弹
            if alert.runModal() == .alertFirstButtonReturn { self.downloadAndInstall() }
        }
    }

    /// 下载发布包，校验后把正在运行的这份换掉，再重新启动
    func downloadAndInstall() {
        guard !isBusy, let release = available ?? lastRelease else { return }
        guard let asset = release.asset else {
            fail("这个版本没有附带安装包（PowerBar.dmg），请到发布页面手动下载。")
            return
        }
        guard !AppRelocator.isRunningFromDiskImage else {
            fail("现在是从安装镜像里运行的，没法原地更新。把 PowerBar 拖进\"应用程序\"以后再试。")
            return
        }
        // 没打包、直接运行的程序文件不是一个 App，"原地替换"会把程序文件所在的文件夹当成 App 换掉
        guard AppInfo.isBundled else {
            fail("这份 PowerBar 不是一个完整的 App（是直接运行的程序文件），没法原地更新。")
            return
        }
        startDownload(of: asset, release: release, attempt: 0)
    }

    private func startDownload(of asset: Release.Asset, release: Release, attempt: Int) {
        downloadAttempt = attempt
        phase = .downloading(0)
        cancelledByUser = false
        let transfer = Transfer()
        self.transfer = transfer
        transfer.start(asset.url, onProgress: { [weak self] progress in
            DispatchQueue.main.async { self?.phase = .downloading(progress) }
        }, completion: { [weak self] file, error in
            DispatchQueue.main.async { self?.downloaded(file, error: error, release: release) }
        })
    }

    /// 这一下下载是第几次（从 0 数）：断了重试时加一
    private var downloadAttempt = 0

    func cancelDownload() {
        guard case .downloading = phase, let release = lastRelease else { return }
        cancelledByUser = true
        transfer?.cancel()
        // 取消的回调还会回来一次，那时 cancelledByUser 已经立起来了，不会再改状态
        phase = .available(release)
    }

    /// 进入"没成功"的状态，记下失败之前是什么样子（提示收起来时回到那里）。
    /// 正在下载、正在安装的时候失败，之前的"样子"由调用的人说；已经处在"没成功"里又失败一次，保留更早的那个
    private func fail(_ message: String, restoring previous: Phase? = nil) {
        if case .failed = phase {} else { beforeFailure = previous ?? phase }
        phase = .failed(message)
    }

    private var beforeFailure: Phase = .idle

    /// 失败的提示看过了，收起来：回到失败之前的样子（原来提示着有新版本就接着提示）
    func clearFailure() {
        guard case .failed = phase else { return }
        phase = beforeFailure
    }

    /// 上一次没装成，再试一次
    func retry() {
        guard let release = lastRelease else { return }
        phase = .available(release)
        downloadAndInstall()
    }

    private func downloaded(_ file: URL?, error: Error?, release: Release) {
        transfer = nil
        if cancelledByUser { return }
        guard let file else {
            // GitHub 的连接时通时断，下载断了很常见：安装包才 1 MB 多，隔一两秒从头再下一遍，多试两次往往就过了。
            // 等的这几秒界面上还是"正在下载 0%"，"取消"照常可用（取消以后排在下面的重试就不跑了）
            let failure = (error as? UpdateError) ?? UpdateError.from(error ?? URLError(.unknown))
            if failure.worthRetrying, downloadAttempt < Self.downloadRetryDelays.count {
                let attempt = downloadAttempt
                phase = .downloading(0)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.downloadRetryDelays[attempt]) { [weak self] in
                    guard let self, case .downloading = self.phase, !self.cancelledByUser,
                          let asset = release.asset else { return }
                    self.startDownload(of: asset, release: release, attempt: attempt + 1)
                }
                return
            }
            fail(failure.message, restoring: .available(release))
            return
        }
        guard let asset = release.asset else {
            fail("这个版本没有附带安装包（PowerBar.dmg），请到发布页面手动下载。", restoring: .available(release))
            return
        }
        phase = .installing
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let old = try Self.replace(withPackage: file, asset: asset)
                DispatchQueue.main.async { self?.relaunch(removing: old) }
            } catch {
                DispatchQueue.main.async {
                    self?.fail((error as? UpdateError)?.message ?? "安装时出了错：\(error)", restoring: .available(release))
                }
            }
        }
    }

    /// 校验下载下来的镜像，把里面那份 PowerBar.app 换到 destination（默认是正在运行的这份）。
    /// 先拷到目的地旁边，再把旧的挪开、新的顶上；顶不上就把旧的挪回来。成功后返回被换下来的旧包。
    static func replace(withPackage package: URL, asset: Release.Asset, destination: URL = Bundle.main.bundleURL) throws -> URL {
        let fileManager = FileManager.default
        // 大小和 GitHub 记录的对一下，SHA-256 也必须一致：下载不完整、被人换过包都过不了
        let attributes = try fileManager.attributesOfItem(atPath: package.path)
        if asset.size > 0, let size = attributes[.size] as? Int, size != asset.size {
            throw UpdateError.digestMismatch
        }
        if let digest = asset.digest, !digest.isEmpty {
            let data = try Data(contentsOf: package, options: .mappedIfSafe)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == "sha256:" + hash else { throw UpdateError.digestMismatch }
        }

        // 挂上镜像，核对里面是 PowerBar、版本号也对
        let work = fileManager.temporaryDirectory.appendingPathComponent("powerbar-update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        let mount = work.appendingPathComponent("volume", isDirectory: true)
        try fileManager.createDirectory(at: mount, withIntermediateDirectories: true)
        let attach = run("/usr/bin/hdiutil", ["attach", package.path, "-nobrowse", "-readonly", "-noverify", "-noautoopen", "-mountpoint", mount.path])
        guard attach.status == 0 else { throw UpdateError.mountFailed(attach.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
        defer { _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        let source = mount.appendingPathComponent("PowerBar.app", isDirectory: true)
        guard let info = Bundle(url: source)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              (info["CFBundleShortVersionString"] as? String).flatMap(parseVersion) == releaseNumbers(asset) else {
            throw UpdateError.unexpectedBundle
        }

        // 先完整拷到目的地旁边（同一个卷上，挪动才是一步完成的）
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".PowerBar-update-\(UUID().uuidString).app", isDirectory: true)
        let old = parent.appendingPathComponent(".PowerBar-old-\(UUID().uuidString).app", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        try? fileManager.removeItem(at: old)
        do {
            try fileManager.copyItem(at: source, to: staging)
        } catch {
            // 拷了一半失败的也清掉，别在"应用程序"里留下一个看不见的半截 App
            try? fileManager.removeItem(at: staging)
            throw UpdateError.cannotReplace("没法往 \(parent.path) 里写：\(error.localizedDescription)")
        }
        do {
            try fileManager.moveItem(at: destination, to: old)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw UpdateError.cannotReplace("没法挪开旧的那份：\(error.localizedDescription)")
        }
        do {
            try fileManager.moveItem(at: staging, to: destination)
        } catch {
            // 新的没顶上，把旧的挪回去，一切照旧
            try? fileManager.removeItem(at: staging)
            do {
                try fileManager.moveItem(at: old, to: destination)
            } catch {
                // 极少发生：新的没放到位，旧的也挪不回去。旧的那份还在 oldPath，要把它在哪说清楚
                throw UpdateError.cannotReplace("没法把新的放到位，旧的那份也没能挪回来。它还在 \(old.path)，把它改名为 PowerBar.app 放回 \(parent.path)。系统提示：\(error.localizedDescription)")
            }
            throw UpdateError.cannotReplace("没法把新的放到位：\(error.localizedDescription)")
        }
        return old
    }

    /// 安装包属于哪个版本：从它的下载地址里取（…/releases/download/v0.5.3/PowerBar.dmg）
    private static func releaseNumbers(_ asset: Release.Asset) -> [Int]? {
        let parts = asset.url.path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[parts.count - 4] == "releases", parts[parts.count - 3] == "download" else { return nil }
        return parseVersion(parts[parts.count - 2])
    }

    /// 等这个进程退出后打开换好的那份，顺便把旧包清掉
    private func relaunch(removing old: URL) {
        // 主窗口本来没开着（只挂在菜单栏）的话，重启以后也不打开它
        let background = !(StatusBarController.shared?.dashboardVisible ?? false)
        if Self.relaunchAfterExit(removing: old, background: background) {
            NSApp.terminate(nil)
        } else {
            try? FileManager.default.removeItem(at: old)
            fail("新版本已经装好，但没能自动重新启动。退出 PowerBar 再打开一次就行。", restoring: .idle)
        }
    }

    /// 启动一个小进程：等当前这个进程退出后打开 destination（默认是换好的那份），再把 old 删掉。
    /// 做这件事的进程得活得比 PowerBar 长，所以让它自己开一个会话
    @discardableResult
    static func relaunchAfterExit(removing old: URL, destination: URL = Bundle.main.bundleURL, background: Bool = false) -> Bool {
        // 参数按位置传进去（$1 进程号、$2 新包、$3 旧包、$4 给新副本的启动参数），不拼进脚本的文字里
        let script = "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open -n \"$2\" $4; /bin/rm -rf \"$3\""
        let arguments = ["-c", script, "powerbar-update", String(ProcessInfo.processInfo.processIdentifier),
                         destination.path, old.path, background ? "--args --background" : ""]
        return spawnDetached("/bin/sh", arguments)
    }

    /// 启动一个不跟着 PowerBar 一起结束的进程（自己一个会话），输出丢掉
    @discardableResult
    private static func spawnDetached(_ path: String, _ arguments: [String]) -> Bool {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&actions)
        }
        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, path, &actions, &attributes, argv, environ) == 0
    }

    private func presentAlert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        RunLoop.main.perform(inModes: [.common]) {
            // 右键菜单还开着的时候主队列的块不跑，对话框要等它关掉再弹
            alert.runModal()
        }
    }

    func openReleasePage() {
        guard let release = available ?? lastRelease ?? Self.storedRelease else { return }
        // 活动监视器、浏览器打开以后自己会到前台，不用再把前台还给之前的 App
        StatusBarController.shared?.appToRestore = nil
        NSWorkspace.shared.open(release.page)
    }

    // 调试用：POWERBAR_RENDER_UPDATE 设了就摆出一个"有新版本"的样子
    func debugShowUpdate() {
        let notes = "修复在另一台 Mac 上装了守护进程却一直没有数据的问题。\n\n- 安装脚本会去掉下载隔离标记\n- 新增自动检查更新"
        let asset = Release.Asset(name: "PowerBar.dmg", url: AppInfo.homepage, size: 0, digest: nil)
        phase = .available(Release(tag: "v9.9.0", numbers: [9, 9, 0], name: "PowerBar v9.9.0", notes: notes, page: AppInfo.homepage, asset: asset))
    }
}

// MARK: - 网络

/// 只连 GitHub。按主机名精确匹配（或者 githubusercontent.com 的子域）：
/// 写错的地址、IP 地址、localhost、内网主机都过不了
private enum Hosts {
    static let exact: Set<String> = ["api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]

    static func isAllowed(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), url.port == nil || url.port == 443 else { return false }
        return exact.contains(host) || host.hasSuffix(".githubusercontent.com")
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 一次下载：带进度。发布包实际放在 GitHub 的资源服务器上，会跳转一次，只跟着去名单里的主机
final class Transfer: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate {
    private var finished = false
    private var progress: ((Double) -> Void)?
    private var completion: ((URL?, Error?) -> Void)?
    private var semaphore: DispatchSemaphore?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 15 * 60
        configuration.httpAdditionalHeaders = ["User-Agent": "PowerBar/\(AppInfo.version)"]
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func start(_ url: URL, onProgress: @escaping (Double) -> Void, completion: @escaping (URL?, Error?) -> Void) {
        progress = onProgress
        self.completion = completion
        session.downloadTask(with: URLRequest(url: url)).resume()
    }

    /// 一直等到下载结束（命令行用：回调跑在后台队列上，所以主线程等得住）
    func startSync(_ url: URL) -> (URL?, Error?) {
        let semaphore = DispatchSemaphore(value: 0)
        self.semaphore = semaphore
        var result: (URL?, Error?) = (nil, UpdateError.network("没有结果"))
        completion = { result = ($0, $1) }
        session.downloadTask(with: URLRequest(url: url)).resume()
        semaphore.wait()
        return result
    }

    func cancel() {
        session.getAllTasks { $0.first?.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Hosts.isAllowed(request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress?(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // 系统给的临时位置回调一返回就删了，先挪到自己的临时目录
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent("PowerBar-\(UUID().uuidString).dmg")
        do {
            try FileManager.default.moveItem(at: location, to: saved)
            finish(saved, nil)
        } catch {
            finish(nil, UpdateError.network(error.localizedDescription))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(nil, error) }
    }

    /// didFinishDownloadingTo 和 didCompleteWithError 各会来一次，只认第一次
    private func finish(_ file: URL?, _ error: Error?) {
        guard !finished else { return }
        finished = true
        session.finishTasksAndInvalidate()
        completion?(file, error)
        semaphore?.signal()
    }
}

/// 跑一个命令，返回退出码和输出；超过 timeout 秒还没完就结束它（卡在系统的对话框上时不至于一直等）
private func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 90) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return (-1, "\(error)")
    }
    let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    watchdog.cancel()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}
