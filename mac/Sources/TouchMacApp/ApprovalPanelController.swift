import SwiftUI
import AppKit
import TouchMacCore

/// Manages a floating, non-blocking macOS confirmation panel that stays visible even over full-screen games.
@MainActor
final class ApprovalPanelController {
    private var panel: NSPanel?

    func sync(with requests: [PendingConnectionRequest], server: TouchMacServer) {
        guard let current = requests.first else {
            close()
            return
        }

        let contentView = ApprovalPromptView(
            request: current,
            onTrustAlways: { server.approveRequest(id: current.id, trustPermanently: true) },
            onAllowOnce: { server.approveRequest(id: current.id, trustPermanently: false) },
            onDeny: { server.denyRequest(id: current.id) }
        )

        if let panel {
            panel.contentView = NSHostingView(rootView: contentView)
            panel.orderFrontRegardless()
        } else {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 220),
                styleMask: [.titled, .nonactivatingPanel, .hudWindow],
                backing: .buffered,
                defer: false
            )
            newPanel.title = "TouchMac 连接确认"
            newPanel.level = .floating
            newPanel.isFloatingPanel = true
            newPanel.hidesOnDeactivate = false
            // Never capture or mirror this approval window in screen recording / remote streams
            newPanel.sharingType = .none
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.contentView = NSHostingView(rootView: contentView)
            newPanel.center()
            newPanel.orderFrontRegardless()
            self.panel = newPanel
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        panel?.close()
        panel = nil
    }
}

private struct ApprovalPromptView: View {
    let request: PendingConnectionRequest
    let onTrustAlways: () -> Void
    let onAllowOnce: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "ipad.landscape")
                    .font(.system(size: 32))
                    .foregroundStyle(.blue)

                VStack(alignment: .leading, spacing: 3) {
                    Text("有设备请求远程控制这台 Mac")
                        .font(.headline)
                    Text("\(request.deviceName) · \(request.remoteIP)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text("核对码")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(request.verificationCode)
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .tracking(4)
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.08))
            .cornerRadius(10)

            HStack(spacing: 8) {
                Button("拒绝", role: .destructive, action: onDeny)
                Spacer()
                Button("仅本次允许", action: onAllowOnce)
                Button("始终允许", action: onTrustAlways)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}
