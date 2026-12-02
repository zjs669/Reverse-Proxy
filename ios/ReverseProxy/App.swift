// App.swift — Reverse-Proxy iOS 版全部界面代码。
//
// 为什么集中在一个文件：总量不到 200 行（入口 + 网关桥接 + 主界面），
// 拆成三个文件反而要来回跳。业务逻辑本身在 Go 侧（internal/app），
// 这里是纯粹的展示与桥接层。

import SwiftUI
import UIKit
import WebKit
import Combine
import Gateway

// ─── 网关桥接 ───────────────────────────────────────────────────────────

/// 网关状态机。与 Go 侧 mobile 包一一对应。
enum GatewayStatus: Equatable {
    case stopped
    case starting
    case running(String)   // baseURL
    case failed(String)
}

/// 桥接 Go 网关。
///
/// Go 的 mobile 包导出的是包级函数（MobileStart / MobileStop …），不是对象，
/// 所以这里用单例把状态收拢起来，供 SwiftUI 观察。
/// 注意：Start 是**阻塞**调用（内部等监听成功才返回），必须放到后台队列，
/// 否则会卡住主线程导致界面假死。
@MainActor
final class GatewayModel: ObservableObject {
    @Published private(set) var status: GatewayStatus = .stopped
    @Published private(set) var baseURL: String = ""

    /// iOS 沙盒里唯一可长期写入的位置。网关的 config.json / auths / data 都落在这里。
    static var documentsDir: String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path
    }

    var isRunning: Bool {
        if case .running = status { return true }
        return false
    }

    /// 启动网关。主线程调用安全：耗时部分在后台队列。
    func startGateway() {
        if isRunning || status == .starting { return }
        status = .starting

        let dir = Self.documentsDir
        Task.detached(priority: .userInitiated) {
            // gomobile 把 Go 的 error 返回值映射成 throws，所以这里必须 try。
            // 失败原因有两处：抛出的 NSError，以及 mobile.LastError() 里的字符串
            // （gateway.go 在 Start 内把底层错误也存了一份）。优先用后者，
            // 它带的是 Go 原话（比如"端口被占用"），比 NSError 的可读性好。
            var thrown: Error?
            do {
                try MobileStart(dir)
            } catch {
                thrown = error
            }
            // 注意：LastError() 返回的是非可选 String，不能 if let。
            let goMsg = MobileLastError().trimmingCharacters(in: .whitespacesAndNewlines)
            let url = MobileBaseURL()

            await MainActor.run {
                if !goMsg.isEmpty {
                    self.status = .failed(goMsg)
                } else if let e = thrown {
                    self.status = .failed(e.localizedDescription)
                } else if url.isEmpty {
                    self.status = .failed("网关未返回地址")
                } else {
                    self.baseURL = url
                    self.status = .running(url)
                }
            }
        }
    }

    func stopGateway() {
        MobileStop()
        baseURL = ""
        status = .stopped
    }

    /// 管理台地址；未运行时为空串。
    var adminURL: String { isRunning ? MobileAdminURL() : "" }
}

// ─── 主界面 ─────────────────────────────────────────────────────────────

/// 主界面：顶部状态条 + 启停按钮，下面是内嵌的管理台。
///
/// 为什么用 WKWebView 而不是原生重写管理台：管理台是 40KB 单页应用（含账号、
/// 密钥、日志、文档），重写一遍等于两套代码要同步维护。iOS 上直接内嵌，
/// 与 Windows 版看到的界面完全一致。
struct ContentView: View {
    @EnvironmentObject private var model: GatewayModel
    @State private var showSafari = false

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                statusBar
                Divider()
                if model.isRunning {
                    AdminWebView(urlString: model.adminURL)
                } else {
                    placeholder
                }
            }
            .navigationTitle("Reverse-Proxy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if model.isRunning {
                        Button("停止") { model.stopGateway() }
                            .foregroundColor(.red)
                    } else {
                        Button("启动") { model.startGateway() }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    /// 状态条：圆点 + 文案 + 地址。
    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
            if model.isRunning {
                Button {
                    UIPasteboard.general.string = model.baseURL + "/v1"
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(UIColor.secondarySystemBackground))
    }

    private var statusColor: Color {
        switch model.status {
        case .running: return .green
        case .starting: return .orange
        case .failed: return .red
        case .stopped: return .gray
        }
    }

    private var statusText: String {
        switch model.status {
        case .stopped: return "未启动"
        case .starting: return "正在启动…"
        case .running(let url): return url
        case .failed(let msg): return msg
        }
    }

    /// 未运行时的占位：说明启动后会看到什么。
    private var placeholder: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "network")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text("网关未运行")
                .font(.headline)
            Text("点右上角「启动」后，这里会显示管理台。")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            switch model.status {
            case .failed(let msg):
                Text(msg)
                    .font(.caption2)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            default:
                EmptyView()
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(UIColor.systemGroupedBackground))
    }
}

/// WKWebView 包装。
///
/// 关键点：网关地址在启动完成前是空的，因此这里用 urlString 作为身份，
/// 变化时重新 load。不加这个判断会在地址为空时抛 invalid URL 崩溃。
struct AdminWebView: UIViewRepresentable {
    let urlString: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        // 管理台是同源单页，用默认持久化存储即可（登录态、偏好设置能留住）。
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.allowsBackForwardNavigationGestures = true
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        guard let url = URL(string: urlString), !urlString.isEmpty else { return }
        if web.url?.absoluteString != url.absoluteString {
            web.load(URLRequest(url: url))
        }
    }
}

// ─── App 入口 ───────────────────────────────────────────────────────────

@main
struct ReverseProxyApp: App {
    @StateObject private var model = GatewayModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
