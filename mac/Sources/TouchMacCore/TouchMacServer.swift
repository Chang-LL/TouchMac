import Foundation
import Combine
import CoreGraphics
import AppKit

@MainActor
public final class TouchMacServer: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var isCapturing: Bool = false
    @Published public private(set) var connectedClientCount: Int = 0
    @Published public private(set) var lanURL: String = ""
    @Published public private(set) var sources: [CaptureSourceInfo] = []
    @Published public private(set) var activeSource: CaptureSourceInfo?
    @Published public private(set) var permissions: PermissionStatus
    @Published public private(set) var statusMessage: String = "未启动"
    @Published public var config: StreamConfig = StreamConfig()

    public let port: UInt16
    public let pwaDirectory: URL

    private let captureEngine = ScreenCaptureEngine()
    private let videoEncoder = DualVideoEncoder()
    private let inputInjector = InputInjector()
    private let audioController = SystemAudioController()
    private var webServer: LocalWebServer?
    private var stopCaptureTask: Task<Void, Never>?

    public init(port: UInt16 = 8765, pwaDirectory: URL? = nil) {
        self.port = port
        self.pwaDirectory = pwaDirectory ?? Self.resolvePWADirectory()
        self.permissions = PermissionStatus(
            screenRecording: ScreenCaptureEngine.hasScreenRecordingPermission(),
            accessibility: InputInjector.hasAccessibilityPermission()
        )
        wireCallbacks()
    }

    public static func resolvePWADirectory() -> URL {
        let fm = FileManager.default
        if let envPath = ProcessInfo.processInfo.environment["TOUCHMAC_PWA_DIR"] {
            let url = URL(fileURLWithPath: envPath)
            if fm.fileExists(atPath: url.appendingPathComponent("index.html").path) {
                return url
            }
        }

        if let resourceURL = Bundle.main.resourceURL?.appendingPathComponent("pwa"),
           fm.fileExists(atPath: resourceURL.appendingPathComponent("index.html").path) {
            return resourceURL
        }

        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let candidates = [
            cwd.appendingPathComponent("pwa"),
            cwd.deletingLastPathComponent().appendingPathComponent("pwa"),
            cwd.appendingPathComponent("../pwa").standardizedFileURL
        ]
        for candidate in candidates {
            if fm.fileExists(atPath: candidate.appendingPathComponent("index.html").path) {
                return candidate
            }
        }

        // Walk upward from executable path
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        for _ in 0..<8 {
            let pwa = dir.appendingPathComponent("pwa")
            if fm.fileExists(atPath: pwa.appendingPathComponent("index.html").path) {
                return pwa
            }
            dir = dir.deletingLastPathComponent()
        }
        return cwd.appendingPathComponent("pwa")
    }

    public func refreshPermissions() {
        permissions = PermissionStatus(
            screenRecording: ScreenCaptureEngine.hasScreenRecordingPermission(),
            accessibility: InputInjector.hasAccessibilityPermission()
        )
    }

    public func requestPermissions() {
        if !ScreenCaptureEngine.hasScreenRecordingPermission() {
            requestScreenRecordingPermission()
        } else if !InputInjector.hasAccessibilityPermission() {
            requestAccessibilityPermission()
        }
        refreshPermissions()
    }

    public func requestScreenRecordingPermission() {
        ScreenCaptureEngine.requestScreenRecordingPermission()
        // Triggering SCShareableContent also prompts macOS on Sequoia/Tahoe+
        Task {
            _ = try? await captureEngine.listSources()
            refreshPermissions()
        }
        openPrivacySettings(anchor: "Privacy_ScreenCapture")
    }

    public func requestAccessibilityPermission() {
        InputInjector.requestAccessibilityPermission()
        openPrivacySettings(anchor: "Privacy_Accessibility")
    }

    public func openPrivacySettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    public func revealExecutableInFinder() {
        let targetURL: URL
        if Bundle.main.bundlePath.hasSuffix(".app") {
            targetURL = Bundle.main.bundleURL
        } else {
            targetURL = URL(fileURLWithPath: CommandLine.arguments[0])
        }
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
    }

    public func start() {
        guard !isRunning else { return }
        refreshPermissions()

        let ip = NetworkUtils.primaryLANIP()
        lanURL = "http://\(ip):\(port)"

        let server = LocalWebServer(port: port, pwaDirectory: pwaDirectory)
        server.onClientConnected = { [weak self] client in
            Task { @MainActor [weak self] in
                self?.handleClientConnected(client)
            }
        }
        server.onClientDisconnected = { [weak self] client in
            Task { @MainActor [weak self] in
                self?.handleClientDisconnected(client)
            }
        }
        server.onClientTextMessage = { [weak self] client, text in
            self?.handleClientText(client: client, text: text)
        }

        do {
            try server.start()
            webServer = server
            isRunning = true
            statusMessage = "等待 iPad 连接（\(lanURL)）"
            Task { await refreshSources() }
        } catch {
            statusMessage = "启动失败：\(error.localizedDescription)"
        }
    }

    public func stop() {
        stopCaptureTask?.cancel()
        stopCaptureTask = nil
        inputInjector.releaseAllKeys()
        audioController.restoreMacMuteStateIfNeeded()
        webServer?.stop()
        webServer = nil
        isRunning = false
        connectedClientCount = 0
        Task {
            await captureEngine.stopCapture()
            isCapturing = false
            statusMessage = "已停止"
        }
    }

    public func refreshSources() async {
        refreshPermissions()
        do {
            let list = try await captureEngine.listSources()
            sources = list
            if config.sourceId == nil, let first = list.first {
                config.sourceId = first.id
            }
            broadcastJSON(SourcesMessage(sources: list, activeSourceId: activeSource?.id ?? config.sourceId))
        } catch {
            statusMessage = "无法枚举窗口：请先授予「屏幕录制」权限"
        }
    }

    public func selectSource(_ sourceId: String) {
        config.sourceId = sourceId
        if isCapturing || connectedClientCount > 0 {
            Task { await restartCapture() }
        }
    }

    public func applyConfig(_ newConfig: StreamConfig) {
        var clamped = newConfig
        clamped.clamp()
        let needsCaptureRestart =
            clamped.sourceId != config.sourceId ||
            clamped.fps != config.fps ||
            clamped.maxWidth != config.maxWidth ||
            clamped.audioEnabled != config.audioEnabled

        config = clamped
        videoEncoder.updateConfig(
            mode: config.mode,
            quality: config.quality,
            fps: config.fps,
            losslessStill: config.losslessStill
        )

        syncMacMuteState()

        if connectedClientCount > 0 {
            if needsCaptureRestart || !isCapturing {
                Task { await restartCapture() }
            } else {
                broadcastStreamInfo()
                videoEncoder.requestKeyframe()
            }
        }
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        videoEncoder.updateConfig(
            mode: config.mode,
            quality: config.quality,
            fps: config.fps,
            losslessStill: config.losslessStill
        )

        captureEngine.onVideoFrame = { [weak self] pixelBuffer, pts in
            self?.videoEncoder.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts)
        }

        captureEngine.onAudioPCM = { [weak self] pcmData, sampleRate, channels in
            guard let self, let clients = self.webServer?.connectedClients(), !clients.isEmpty else { return }
            let packet = PacketBuilder.makeAudioPCM(sampleRate: sampleRate, channels: channels, pcmData: pcmData)
            for client in clients {
                client.sendAudioPCM(packet)
            }
        }

        captureEngine.onCaptureError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.statusMessage = message
                self?.isCapturing = false
                self?.broadcastJSON(ErrorMessage(message: message))
            }
        }

        videoEncoder.onJPEGFrame = { [weak self] jpegData, width, height, seq in
            guard let self, let clients = self.webServer?.connectedClients(), !clients.isEmpty else { return }
            let packet = PacketBuilder.makeJPEGFrame(width: width, height: height, seq: seq, jpegData: jpegData)
            for client in clients {
                client.sendJPEGFrameIfReady(packet)
            }
        }

        videoEncoder.onPNGFrame = { [weak self] pngData, width, height, seq in
            guard let self, let clients = self.webServer?.connectedClients(), !clients.isEmpty else { return }
            let packet = PacketBuilder.makePNGFrame(width: width, height: height, seq: seq, pngData: pngData)
            for client in clients {
                client.sendLosslessStillFrame(packet)
            }
        }

        videoEncoder.onH264Init = { [weak self] initData, codec, width, height in
            guard let self else { return }
            let packet = PacketBuilder.makeH264Init(width: width, height: height, initSegment: initData)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let info = StreamInfoMessage(
                    mode: .h264,
                    codec: codec,
                    sourceWidth: Int(width),
                    sourceHeight: Int(height),
                    activeSourceId: self.activeSource?.id ?? self.config.sourceId,
                    audioEnabled: self.config.audioEnabled
                )
                for client in self.webServer?.connectedClients() ?? [] {
                    client.sendJSON(info)
                    client.sendH264Init(packet)
                }
            }
        }

        videoEncoder.onH264Fragment = { [weak self] fragmentData, isKeyframe, seq in
            guard let self, let clients = self.webServer?.connectedClients(), !clients.isEmpty else { return }
            let packet = PacketBuilder.makeH264Fragment(isKeyframe: isKeyframe, seq: seq, fragmentData: fragmentData)
            var shouldRequestKeyframe = false
            for client in clients {
                if client.sendH264Fragment(packet, isKeyframe: isKeyframe) {
                    shouldRequestKeyframe = true
                }
            }
            if shouldRequestKeyframe {
                self.videoEncoder.requestKeyframe()
            }
        }
    }

    private func handleClientConnected(_ client: WebSocketClient) {
        stopCaptureTask?.cancel()
        stopCaptureTask = nil
        connectedClientCount = webServer?.clientCount ?? 0
        statusMessage = "已连接 \(connectedClientCount) 台设备"
        refreshPermissions()
        syncMacMuteState()

        Task {
            if sources.isEmpty {
                await refreshSources()
            }
            if !isCapturing {
                await restartCapture()
            }
            let h264Init = videoEncoder.currentH264Init()
            let hello = HelloMessage(
                hostName: Host.current().localizedName ?? "Mac",
                sources: sources,
                activeSourceId: activeSource?.id ?? config.sourceId,
                mode: config.mode,
                quality: config.quality,
                fps: config.fps,
                maxWidth: config.maxWidth,
                audioEnabled: config.audioEnabled,
                muteMacWhileConnected: config.muteMacWhileConnected,
                losslessStill: config.losslessStill,
                codec: h264Init?.codec,
                sourceWidth: activeSource?.width ?? 1920,
                sourceHeight: activeSource?.height ?? 1080,
                permissions: permissions
            )
            client.sendJSON(hello)
            if config.mode == .h264, let initSeg = h264Init {
                client.sendH264Init(PacketBuilder.makeH264Init(width: initSeg.width, height: initSeg.height, initSegment: initSeg.data))
                videoEncoder.requestKeyframe()
            }
        }
    }

    private func handleClientDisconnected(_ client: WebSocketClient) {
        inputInjector.releaseAllKeys()
        connectedClientCount = webServer?.clientCount ?? 0
        if connectedClientCount == 0 {
            audioController.restoreMacMuteStateIfNeeded()
            statusMessage = "等待 iPad 连接（\(lanURL)）"
            // Brief grace period so page reloads don't thrash ScreenCaptureKit
            stopCaptureTask?.cancel()
            stopCaptureTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self, self.connectedClientCount == 0 else { return }
                await self.captureEngine.stopCapture()
                self.isCapturing = false
            }
        } else {
            statusMessage = "已连接 \(connectedClientCount) 台设备"
        }
    }

    private nonisolated func handleClientText(client: WebSocketClient, text: String) {
        guard let data = text.data(using: .utf8),
              let msg = try? JSONDecoder().decode(ClientControlMessage.self, from: data) else {
            return
        }

        // Fast-path input events directly without hopping to MainActor!
        switch msg.type {
        case "mouse":
            if let action = msg.action, let x = msg.x, let y = msg.y,
               let frame = captureEngine.currentSourceFrame() {
                inputInjector.handleMouse(action: action, nx: x, ny: y, sourceFrame: frame)
            }
            return

        case "scroll":
            if let x = msg.x, let y = msg.y,
               let frame = captureEngine.currentSourceFrame() {
                inputInjector.handleScroll(nx: x, ny: y, dx: msg.dx ?? 0, dy: msg.dy ?? 0, sourceFrame: frame)
            }
            return

        case "key":
            if let action = msg.action, let keyCode = msg.keyCode {
                inputInjector.handleKey(action: action, keyCode: keyCode, flags: msg.flags)
            }
            return

        case "text":
            if let text = msg.text, !text.isEmpty {
                inputInjector.handleText(text)
            }
            return

        case "releaseAllKeys":
            inputInjector.releaseAllKeys()
            return

        default:
            break
        }

        // Config / control messages handled on MainActor
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch msg.type {
            case "config":
                var updated = self.config
                if let mode = msg.mode { updated.mode = mode }
                if let q = msg.quality { updated.quality = q }
                if let fps = msg.fps { updated.fps = fps }
                if let mw = msg.maxWidth { updated.maxWidth = mw }
                if let audio = msg.audioEnabled { updated.audioEnabled = audio }
                if let muteMac = msg.muteMacWhileConnected { updated.muteMacWhileConnected = muteMac }
                if let ls = msg.losslessStill { updated.losslessStill = ls }
                if let sid = msg.sourceId { updated.sourceId = sid }
                self.applyConfig(updated)

            case "refreshSources":
                await self.refreshSources()

            case "requestKeyframe":
                self.videoEncoder.requestKeyframe()

            default:
                break
            }
        }
    }

    private func restartCapture() async {
        videoEncoder.updateConfig(
            mode: config.mode,
            quality: config.quality,
            fps: config.fps,
            losslessStill: config.losslessStill
        )
        do {
            let source = try await captureEngine.startCapture(config: config)
            activeSource = source
            config.sourceId = source.id
            isCapturing = true
            statusMessage = "串流中：\(source.title)（\(connectedClientCount) 台设备）"
            broadcastStreamInfo()
            videoEncoder.requestKeyframe()
        } catch {
            isCapturing = false
            let errText = "无法开始捕获：\(error.localizedDescription)。请确认已在系统设置授予「屏幕录制」权限。"
            statusMessage = errText
            broadcastJSON(ErrorMessage(message: errText))
        }
    }

    private func syncMacMuteState() {
        if connectedClientCount > 0 && config.audioEnabled && config.muteMacWhileConnected {
            audioController.muteMacIfNeeded()
        } else {
            audioController.restoreMacMuteStateIfNeeded()
        }
    }

    private func broadcastStreamInfo() {
        let h264Init = videoEncoder.currentH264Init()
        let info = StreamInfoMessage(
            mode: config.mode,
            codec: h264Init?.codec,
            sourceWidth: activeSource?.width ?? 1920,
            sourceHeight: activeSource?.height ?? 1080,
            activeSourceId: activeSource?.id ?? config.sourceId,
            audioEnabled: config.audioEnabled
        )
        broadcastJSON(info)
    }

    private func broadcastJSON<T: Encodable>(_ value: T) {
        for client in webServer?.connectedClients() ?? [] {
            client.sendJSON(value)
        }
    }
}
