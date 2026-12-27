import SwiftUI
import AppKit
import Combine
import TouchMacCore

@main
struct TouchMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = TouchMacServer(port: 8765)
    private let approvalPanel = ApprovalPanelController()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var hostingController: NSHostingController<MenuBarContentView>?
    private var localEventMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        installRemoteInputShield()

        server.onPendingRequestsChanged = { [weak self] requests in
            guard let self else { return }
            self.approvalPanel.sync(with: requests, server: self.server)
        }
        server.start()
        print("[TouchMac] Ready at \(server.lanURL)")
        print("[TouchMac] Serving PWA from \(server.pwaDirectory.path)")

        setupStatusBarAndPopover()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.stop()
    }

    private func setupStatusBarAndPopover() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            updateStatusBarIcon(button: button, connected: false)
        }
        self.statusItem = item

        let contentView = MenuBarContentView(server: server)
        let hc = NSHostingController(rootView: contentView)
        hc.sizingOptions = .preferredContentSize
        self.hostingController = hc

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = hc
        self.popover = pop

        server.$connectedClientCount
            .receive(on: RunLoop.main)
            .sink { [weak self] count in
                guard let button = self?.statusItem?.button else { return }
                self?.updateStatusBarIcon(button: button, connected: count > 0)
            }
            .store(in: &cancellables)
    }

    private func updateStatusBarIcon(button: NSStatusBarButton, connected: Bool) {
        let symbolName = connected ? "macbook.and.ipad" : "ipad.landscape"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "TouchMac")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = connected ? "TouchMac（已连接）" : "TouchMac"
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }

        // Refresh permissions and shareable windows on EVERY click of the status bar icon
        if !server.isRunning {
            server.start()
        } else {
            server.refreshPermissions()
            Task { await server.refreshSources() }
        }

        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// Defense-in-depth: swallow any TouchMac-injected remote CGEvent if it ever reaches TouchMac's own UI
    /// (approval dialog, menu bar popover, or status bar icon), ensuring only physical Mac input can control it.
    private func installRemoteInputShield() {
        guard localEventMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .scrollWheel,
            .keyDown, .keyUp
        ]
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            if InputInjector.isRemoteInjectedEvent(event.cgEvent) {
                return nil
            }
            return event
        }
    }
}

struct MenuBarContentView: View {
    @ObservedObject var server: TouchMacServer
    @State private var copied = false
    private let permissionPollTimer = Timer.publish(every: 2.0, on: .main, in: .common).autoconnect()

    private var hasMissingPermission: Bool {
        !server.permissions.screenRecording || !server.permissions.accessibility
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("TouchMac")
                        .font(.headline)
                    Text(server.statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Circle()
                    .fill(server.connectedClientCount > 0 ? Color.green : (server.isRunning ? Color.orange : Color.gray))
                    .frame(width: 10, height: 10)
            }

            Divider()

            // Permissions checklist
            if hasMissingPermission {
                VStack(alignment: .leading, spacing: 8) {
                    Text("需要系统权限")
                        .font(.subheadline.bold())
                        .foregroundStyle(.orange)

                    permissionRow(
                        title: "屏幕录制（抓屏 + 声音）",
                        granted: server.permissions.screenRecording,
                        actionTitle: "去开启",
                        action: { server.requestScreenRecordingPermission() }
                    )
                    permissionRow(
                        title: "辅助功能（触控模拟鼠标）",
                        granted: server.permissions.accessibility,
                        actionTitle: "去开启",
                        action: { server.requestAccessibilityPermission() }
                    )

                    Text("若列表里没看到 TouchMac，点「定位程序」将其拖入系统设置列表，开启后重启即可。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Button("定位程序") {
                            server.revealExecutableInFinder()
                        }
                        Button("刷新状态") {
                            server.refreshPermissions()
                            Task { await server.refreshSources() }
                        }
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.1))
                .cornerRadius(8)
            }

            // LAN URL + QR code
            if server.isRunning {
                HStack(spacing: 12) {
                    QRCodeView(text: server.lanURL)
                        .frame(width: 116, height: 116)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("iPad 扫码或 Safari 打开")
                            .font(.caption.bold())
                        Text(server.lanURL)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)

                        Button(copied ? "已复制地址" : "复制地址") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(server.lanURL, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        }
                        .controlSize(.small)

                        Text("Safari 分享 →「添加到主屏幕」可全屏游玩")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Divider()

            // Source selector
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("捕获画面")
                        .font(.caption.bold())
                    Spacer()
                    Button("刷新窗口") {
                        Task { await server.refreshSources() }
                    }
                    .controlSize(.mini)
                }

                Picker("捕获源", selection: Binding(
                    get: { server.config.sourceId ?? server.sources.first?.id ?? "" },
                    set: { server.selectSource($0) }
                )) {
                    ForEach(server.sources) { src in
                        Text("\(src.kind == "display" ? "🖥️" : "🪟") \(src.title)")
                            .tag(src.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            // Mode & Audio quick controls
            HStack {
                Picker("模式", selection: Binding(
                    get: { server.config.mode },
                    set: { mode in
                        var c = server.config
                        c.mode = mode
                        server.applyConfig(c)
                    }
                )) {
                    Text("锐利直出").tag(VideoMode.jpeg)
                    Text("H.264 流").tag(VideoMode.h264)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Toggle("声音", isOn: Binding(
                    get: { server.config.audioEnabled },
                    set: { enabled in
                        var c = server.config
                        c.audioEnabled = enabled
                        server.applyConfig(c)
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            Toggle("连接时自动静音 Mac 扬声器（断开恢复）", isOn: Binding(
                get: { server.config.muteMacWhileConnected },
                set: { enabled in
                    var c = server.config
                    c.muteMacWhileConnected = enabled
                    server.applyConfig(c)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle("连接时允许合盖继续玩（需插电，断开恢复休眠）", isOn: Binding(
                get: { server.config.allowClamshellWhileConnected },
                set: { enabled in
                    var c = server.config
                    c.allowClamshellWhileConnected = enabled
                    server.applyConfig(c)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle("连接时自动调黑 Mac 屏幕（断开恢复亮度）", isOn: Binding(
                get: { server.config.dimMacScreenWhileConnected },
                set: { enabled in
                    var c = server.config
                    c.dimMacScreenWhileConnected = enabled
                    server.applyConfig(c)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            if server.config.dimMacScreenWhileConnected {
                HStack {
                    Text("手动调亮(F2)后自动再黑")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("自动再黑", selection: Binding(
                        get: { server.config.autoRedimDelaySeconds },
                        set: { sec in
                            var c = server.config
                            c.autoRedimDelaySeconds = sec
                            server.applyConfig(c)
                        }
                    )) {
                        Text("15 秒").tag(15)
                        Text("30 秒").tag(30)
                        Text("60 秒").tag(60)
                        Text("不再自动黑").tag(0)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(width: 110)
                }
                .padding(.leading, 8)
            }

            Toggle("iPad 断开后自动锁屏 Mac", isOn: Binding(
                get: { server.config.lockMacOnDisconnect },
                set: { enabled in
                    var c = server.config
                    c.lockMacOnDisconnect = enabled
                    server.applyConfig(c)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle("新设备连接需要 Mac 确认", isOn: $server.requireApproval)
                .toggleStyle(.switch)
                .controlSize(.small)

            // Pending approval banner (also shown in floating confirmation window)
            if let pending = server.pendingRequests.first {
                VStack(alignment: .leading, spacing: 6) {
                    Text("待确认连接：\(pending.deviceName)（核对码 \(pending.verificationCode)）")
                        .font(.caption.bold())
                        .foregroundStyle(.blue)
                    HStack {
                        Button("始终允许") { server.approveRequest(id: pending.id, trustPermanently: true) }
                            .buttonStyle(.borderedProminent)
                        Button("仅本次") { server.approveRequest(id: pending.id, trustPermanently: false) }
                        Button("拒绝", role: .destructive) { server.denyRequest(id: pending.id) }
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.blue.opacity(0.1))
                .cornerRadius(8)
            }

            // Trusted devices summary
            if !server.trustedDevices.isEmpty {
                HStack {
                    Text("已信任设备：\(server.trustedDevices.count) 台")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("全部撤销") {
                        server.revokeAllTrustedDevices()
                    }
                    .controlSize(.mini)
                }
            }

            Divider()

            // Footer actions
            HStack {
                Button(server.isRunning ? "停止服务" : "启动服务") {
                    if server.isRunning { server.stop() } else { server.start() }
                }
                if server.connectedClientCount > 0 {
                    Button("断开设备") {
                        server.disconnectAllClients()
                    }
                }
                Spacer()
                Button("退出") {
                    server.stop()
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 344)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(permissionPollTimer) { _ in
            guard hasMissingPermission else { return }
            server.refreshPermissions()
        }
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
                .font(.caption)
            Text(title)
                .font(.caption)
            Spacer()
            if !granted {
                Button(actionTitle, action: action)
                    .controlSize(.mini)
            }
        }
    }
}
