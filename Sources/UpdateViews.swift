import SwiftUI

/// 主窗口里的更新提示：有新版本时显示版本和更新说明的摘要，正在下载、正在安装、没成功时换成对应的样子。
/// 没什么要说时什么都不显示
struct UpdateBanner: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.phase {
        case .available(let release) where !updater.isDismissed(release):
            available(release)
        case .downloading(let progress):
            downloading(progress)
        case .installing:
            installing
        case .failed(let message):
            failed(message)
        default:
            EmptyView()
        }
    }

    private func available(_ release: Updater.Release) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkles")
                .font(.title2)
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text("有新版本 \(release.tag)（当前 \(AppInfo.version)）").font(.callout.weight(.semibold))
                if !release.brief.isEmpty {
                    Text(release.brief)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Text(release.asset == nil
                     ? "这个版本没有附带安装包，请到发布页面手动下载。"
                     : "点「立即更新」会自动下载、校验安装包，替换掉现在这份 PowerBar，然后重新启动。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                if release.asset != nil {
                    Button("立即更新") { updater.downloadAndInstall() }
                        .buttonStyle(.borderedProminent)
                        .disabled(updater.isBusy)
                }
                HStack(spacing: 4) {
                    Button("更新内容") { updater.openReleasePage() }
                        .help("在浏览器里打开发布页面，看这一版改了什么")
                    Button("以后再说") { updater.dismiss(release) }
                        .help("这次先不提示；右键菜单里还有一项，下次启动会再提醒")
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
    }

    private func downloading(_ progress: Double) -> some View {
        HStack(spacing: 12) {
            ProgressView(value: progress)
                .frame(width: 160)
            Text("正在下载更新 \(Int(progress * 100))%")
                .font(.callout)
                .monospacedDigit()
            Spacer()
            Button("取消") { updater.cancelDownload() }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
    }

    private var installing: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            Text("下载好了，正在校验并替换，马上重新启动 PowerBar…").font(.callout)
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
    }

    private func failed(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("更新没成功，PowerBar 还是原来的 \(AppInfo.version)，照常可以用").font(.callout.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(6)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                if updater.lastRelease?.asset != nil {
                    Button("重试") { updater.retry() }
                        .buttonStyle(.borderedProminent)
                }
                HStack(spacing: 4) {
                    Button("发布页面") { updater.openReleasePage() }
                        .help("在浏览器里打开发布页面，手动下载 PowerBar.dmg")
                    // 这条提示以前关不掉：检查更新失败一次，它会一直挂在主窗口和面板里
                    Button("知道了") { updater.clearFailure() }
                        .help("收起这条提示，回到原来的样子；以后照常检查更新")
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
    }
}

/// 面板里的更新提示，紧凑版
struct UpdateNotice: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.phase {
        case .available(let release) where !updater.isDismissed(release):
            available(release)
        case .downloading(let progress):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .frame(width: 90)
                Text("正在下载 \(Int(progress * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                Spacer(minLength: 4)
                Button("取消") { updater.cancelDownload() }
                    .buttonStyle(SoftButtonStyle())
            }
            .updateNoticeChrome()
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在安装更新，马上重新启动…")
                    .font(.caption)
                Spacer(minLength: 0)
            }
            .updateNoticeChrome()
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text("更新没成功").font(.callout.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(4)
                HStack(spacing: 8) {
                    if updater.lastRelease?.asset != nil {
                        Button("重试") { updater.retry() }
                            .buttonStyle(SoftButtonStyle(tint: .accentColor))
                    }
                    Button("发布页面") { updater.openReleasePage() }
                        .buttonStyle(SoftButtonStyle())
                    Spacer(minLength: 0)
                    // 这条提示以前关不掉：检查更新失败一次，它会一直挂在面板里
                    Button { updater.clearFailure() } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .help("收起这条提示，回到原来的样子；以后照常检查更新")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .updateNoticeChrome(failure: true)
        default:
            EmptyView()
        }
    }

    private func available(_ release: Updater.Release) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("有新版本 \(release.tag)").font(.callout.weight(.semibold))
                Text(release.asset == nil ? "当前 \(AppInfo.version)，到发布页面下载" : "当前 \(AppInfo.version)，点一下自动更新")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if release.asset != nil {
                Button("更新") { updater.downloadAndInstall() }
                    .buttonStyle(SoftButtonStyle(tint: .accentColor))
                    .help("下载、校验安装包，替换掉现在这份 PowerBar，然后重新启动")
            } else {
                Button("前往") { updater.openReleasePage() }
                    .buttonStyle(SoftButtonStyle(tint: .accentColor))
            }
            Button { updater.dismiss(release) } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
            .help("这次先不提示；右键菜单里还有一项")
        }
        .updateNoticeChrome()
    }
}

private extension View {
    func updateNoticeChrome(failure: Bool = false) -> some View {
        self
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill((failure ? Color.orange : Color.accentColor).opacity(0.10)))
    }
}

/// 主窗口底部：版本和开发者
struct AppFooter: View {
    var body: some View {
        HStack(spacing: 6) {
            Text("PowerBar \(AppInfo.version)（构建 \(AppInfo.build)）")
            Text("·")
            Text("开发者 \(AppInfo.author)")
            Text("·")
            // 不用系统自带的 Link：它离屏渲染时只是个占位块
            Button("项目主页") { NSWorkspace.shared.open(AppInfo.homepage) }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
                .help("在浏览器里打开 GitHub 上的源码、说明和更新日志")
            Spacer()
        }
        .font(.caption2)
        .foregroundColor(.secondary)
    }
}
