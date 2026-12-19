import AppKit
import ModaAppCore
import ModaDesign
import SwiftUI

public struct ModaUpdateView: View {
    public let productSuffix: String
    public let brandPrefix: String
    public let appIcon: NSImage
    public let repositoryURL: URL
    public let releasesURL: URL
    @ObservedObject public var center: UpdateCenter
    public let autoStart: Bool
    @Environment(\.locale) private var locale

    @MainActor
    public init(
        productSuffix: String,
        brandPrefix: String = "moda",
        appIcon: NSImage? = nil,
        repositoryURL: URL,
        releasesURL: URL,
        center: UpdateCenter? = nil,
        autoStart: Bool = true
    ) {
        self.productSuffix = productSuffix
        self.brandPrefix = brandPrefix
        self.appIcon = appIcon ?? NSApplication.shared.applicationIconImage
        self.repositoryURL = repositoryURL
        self.releasesURL = releasesURL
        self.center = center ?? .shared
        self.autoStart = autoStart
    }

    public var body: some View {
        ModaSettingsCard(paddingHorizontal: 18, paddingVertical: 8) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                        .shadow(color: ModaTheme.ink.opacity(0.08), radius: 6, y: 3)
                        .accessibilityHidden(true)

                    BrandName(productSuffix, prefix: brandPrefix, size: 26)

                    Text("\(tr("版本")) \(center.version)")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(ModaTheme.quiet)
                }
                .padding(.top, 16)
                .padding(.bottom, 12)

                statusView
                    .font(.system(size: 13))
                    .foregroundStyle(ModaTheme.quiet)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if let progress = center.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                        .padding(.top, 12)
                }

                if let blocker = center.blocker, center.phase != .failed(blocker) {
                    Text(blocker)
                        .font(.system(size: 12))
                        .foregroundStyle(ModaTheme.warning)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }

                HStack(spacing: 12) {
                    controlsView
                }
                .frame(minHeight: 34)
                .padding(.top, 14)
                .padding(.bottom, 20)

                Divider()

                ModaSettingRow(tr("每天自动检测更新"), "arrow.triangle.2.circlepath") {
                    Toggle(
                        tr("每天自动检测更新"),
                        isOn: Binding(get: { center.automatic }, set: center.setAutomatic)
                    )
                    .labelsHidden()
                }

                Divider()

                HStack(spacing: 28) {
                    Link(destination: releasesURL) {
                        HStack(spacing: 4) {
                            Text(tr("版本记录"))
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }
                    Link(destination: repositoryURL) {
                        HStack(spacing: 4) {
                            Text(tr("GitHub 仓库"))
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ModaTheme.quiet)
                .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if autoStart {
                center.start()
            }
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch center.phase {
        case .idle:
            if let last = center.lastCheck {
                let formatted = last.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
                Text(ModaLocale.shared.format("上次检测 %@", arguments: [formatted]))
            }
        case .checking:
            Text(tr("正在检测更新…"))
        case .current:
            Label(tr("已是最新版本"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(ModaTheme.success)
        case .available(let version):
            Text(ModaLocale.shared.format("发现新版本 %@", arguments: [version]))
                .foregroundStyle(ModaTheme.accent)
        case .downloading:
            Text(tr("正在下载更新…"))
        case .extracting:
            Text(tr("正在准备安装…"))
        case .ready:
            Text(tr("更新已就绪"))
        case .installing:
            Text(tr("正在安装更新…"))
        case .installed:
            Text(tr("更新已安装"))
        case .failed(let message):
            Text(message)
                .foregroundStyle(ModaTheme.warning)
        }
    }

    @ViewBuilder
    private var controlsView: some View {
        switch center.phase {
        case .checking, .downloading:
            if center.progress == nil {
                ProgressView().controlSize(.small)
            }
            Button(tr("取消"), action: center.cancel)
                .buttonStyle(ActionStyle())
        case .available, .ready:
            Button(tr("稍后"), action: center.cancel)
                .buttonStyle(ActionStyle())
            Button(tr("安装并重启"), action: center.install)
                .buttonStyle(ActionStyle(prominent: true))
        case .extracting, .installing:
            if center.progress == nil {
                ProgressView().controlSize(.small)
            }
        case .failed:
            Button(tr("重试"), action: center.check)
                .buttonStyle(ActionStyle(prominent: true))
                .disabled(!center.canCheck)
        case .idle, .current, .installed:
            Button(tr("检测更新"), action: center.check)
                .buttonStyle(ActionStyle(prominent: true))
                .disabled(!center.canCheck)
        }
    }
}
