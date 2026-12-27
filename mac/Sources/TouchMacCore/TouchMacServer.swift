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
    @Published public var requireApproval: Bool {
        didSet { UserDefaults.standard.set(requireApproval, forKey: Self.requireApprovalKey) }
    }
    @Published public private(set) var trustedDevices: [TrustedDevice] = []
    @Published public private(set) var pendingRequests: [PendingConnectionRequest] = []

    public var onPendingRequestsChanged: (([PendingConnectionRequest]) -> Void)?

    public let port: UInt16
    public let pwaDirectory: URL

    private static let requireApprovalKey = "TouchMac.requireApproval"
    private static let trustedDevicesKey = "TouchMac.trustedDevices"
    private static let allowClamshellKey = "TouchMac.allowClamshellWhileConnected"
    private static let dimMacScreenKey = "TouchMac.dimMacScreenWhileConnected"
    private static let autoRedimDelayKey = "TouchMac.autoRedimDelaySeconds"
    private static let lockMacOnDisconnectKey = "TouchMac.lockMacOnDisconnect"

    private let captureEngine = ScreenCaptureEngine()
    private let videoEncoder = DualVideoEncoder()
    private let inputInjector = InputInjector()
    private let audioController = SystemAudioController()
    private let sleepController = SleepPreventionController()
    private let displayController = DisplayControlService()
    private var webServer: LocalWebServer?
    private var stopCaptureTask: Task<Void, Never>?
    private var explicitDisconnectClientIDs: Set<UUID> = []

    public init(port: UInt16 = 8765, pwaDirectory: URL? = nil) {
        self.port = port
        self.pwaDirectory = pwaDirectory ?? Self.resolvePWADirectory()
        self.permissions = PermissionStatus(
            screenRecording: ScreenCaptureEngine.hasScreenRecordingPermission(),
            accessibility: InputInjector.hasAccessibilityPermission()
        )
        if UserDefaults.standard.object(forKey: Self.requireApprovalKey) != nil {
            self.requireApproval = UserDefaults.standard.bool(forKey: Self.requireApprovalKey)
        } else {
            self.requireApproval = true
        }
        if UserDefaults.standard.object(forKey: Self.allowClamshellKey) != nil {
            self.config.allowClamshellWhileConnected = UserDefaults.standard.bool(forKey: Self.allowClamshellKey)
        }
        if UserDefaults.standard.object(forKey: Self.dimMacScreenKey) != nil {
            self.config.dimMacScreenWhileConnected = UserDefaults.standard.bool(forKey: Self.dimMacScreenKey)
        }
        if UserDefaults.standard.object(forKey: Self.autoRedimDelayKey) != nil {
            self.config.autoRedimDelaySeconds = UserDefaults.standard.integer(forKey: Self.autoRedimDelayKey)
        }
        if UserDefaults.standard.object(forKey: Self.lockMacOnDisconnectKey) != nil {
            self.config.lockMacOnDisconnect = UserDefaults.standard.bool(forKey: Self.lockMacOnDisconnectKey)
        }
        self.trustedDevices = Self.loadTrustedDevices()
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
        // CGPreflightScreenCaptureAccess() can return a stale false until process restart even after
        // ScreenCaptureKit succeeds; treat active capture or non-empty shareable sources as verified.
        let screenGranted = ScreenCaptureEngine.hasScreenRecordingPermission() || isCapturing || !sources.isEmpty
        permissions = PermissionStatus(
            screenRecording: screenGranted,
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
        pendingRequests.removeAll()
        onPendingRequestsChanged?([])
        inputInjector.releaseAllKeys()
        audioController.restoreMacMuteStateIfNeeded()
        displayController.restoreBrightnessIfNeeded()
        sleepController.deactivateAll()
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

    // MARK: - Device Approval & Trust Management

    public func approveRequest(id: UUID, trustPermanently: Bool) {
        guard let idx = pendingRequests.firstIndex(where: { $0.id == id }) else { return }
        let request = pendingRequests.remove(at: idx)
        onPendingRequestsChanged?(pendingRequests)

        if trustPermanently {
            upsertTrustedDevice(TrustedDevice(id: request.deviceId, name: request.deviceName, lastIP: request.remoteIP))
        }

        if let client = webServer?.client(withID: id) {
            authorizeClient(client)
        }
    }

    public func denyRequest(id: UUID) {
        if let idx = pendingRequests.firstIndex(where: { $0.id == id }) {
            pendingRequests.remove(at: idx)
            onPendingRequestsChanged?(pendingRequests)
        }
        if let client = webServer?.client(withID: id) {
            client.sendJSON(AuthDeniedMessage(message: "Mac 端已拒绝本次连接请求"))
            client.close()
        }
        syncDisplayState()
    }

    public func revokeTrustedDevice(id: String) {
        trustedDevices.removeAll { $0.id == id }
        saveTrustedDevices()
    }

    public func revokeAllTrustedDevices() {
        trustedDevices.removeAll()
        saveTrustedDevices()
        disconnectAllClients()
    }

    public func disconnectAllClients() {
        for client in webServer?.connectedClients() ?? [] {
            client.close()
        }
        pendingRequests.removeAll()
        onPendingRequestsChanged?([])
        displayController.restoreBrightnessIfNeeded()
        sleepController.deactivateAll()
    }

    private func upsertTrustedDevice(_ device: TrustedDevice) {
        trustedDevices.removeAll { $0.id == device.id }
        trustedDevices.insert(device, at: 0)
        saveTrustedDevices()
    }

    private func saveTrustedDevices() {
        if let data = try? JSONEncoder().encode(trustedDevices) {
            UserDefaults.standard.set(data, forKey: Self.trustedDevicesKey)
        }
    }

    private static func loadTrustedDevices() -> [TrustedDevice] {
        guard let data = UserDefaults.standard.data(forKey: Self.trustedDevicesKey),
              let list = try? JSONDecoder().decode([TrustedDevice].self, from: data) else {
            return []
        }
        return list
    }

    public func refreshSources() async {
        do {
            let list = try await captureEngine.listSources()
            sources = list
            if config.sourceId == nil, let first = list.first {
                config.sourceId = first.id
            }
            refreshPermissions()
            if connectedClientCount == 0 && pendingRequests.isEmpty && isRunning {
                statusMessage = "等待 iPad 连接（\(lanURL)）"
            }
            broadcastJSON(SourcesMessage(sources: list, activeSourceId: activeSource?.id ?? config.sourceId))
        } catch {
            refreshPermissions()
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
        UserDefaults.standard.set(config.allowClamshellWhileConnected, forKey: Self.allowClamshellKey)
        UserDefaults.standard.set(config.dimMacScreenWhileConnected, forKey: Self.dimMacScreenKey)
        UserDefaults.standard.set(config.autoRedimDelaySeconds, forKey: Self.autoRedimDelayKey)
        UserDefaults.standard.set(config.lockMacOnDisconnect, forKey: Self.lockMacOnDisconnectKey)
        videoEncoder.updateConfig(
            mode: config.mode,
            quality: config.quality,
            fps: config.fps,
            losslessStill: config.losslessStill
        )

        syncMacMuteState()
        syncSleepState()
        syncDisplayState()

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
            guard let self, let clients = self.webServer?.authorizedClients(), !clients.isEmpty else { return }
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
            guard let self, let clients = self.webServer?.authorizedClients(), !clients.isEmpty else { return }
            let packet = PacketBuilder.makeJPEGFrame(width: width, height: height, seq: seq, jpegData: jpegData)
            for client in clients {
                client.sendJPEGFrameIfReady(packet)
            }
        }

        videoEncoder.onPNGFrame = { [weak self] pngData, width, height, seq in
            guard let self, let clients = self.webServer?.authorizedClients(), !clients.isEmpty else { return }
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
                for client in self.webServer?.authorizedClients() ?? [] {
                    client.sendJSON(info)
                    client.sendH264Init(packet)
                }
            }
        }

        videoEncoder.onH264Fragment = { [weak self] fragmentData, isKeyframe, seq in
            guard let self, let clients = self.webServer?.authorizedClients(), !clients.isEmpty else { return }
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
        // Wait for the client's `auth` handshake before authorizing or starting screen capture.
        if !requireApproval {
            authorizeClient(client)
        }
    }

    private func handleClientAuth(client: WebSocketClient, deviceId: String, deviceName: String) {
        if client.isAuthorized { return }
        let cleanId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "iPad 设备" : deviceName

        if !requireApproval {
            authorizeClient(client)
            return
        }

        if !cleanId.isEmpty, trustedDevices.contains(where: { $0.id == cleanId }) {
            upsertTrustedDevice(TrustedDevice(id: cleanId, name: cleanName, lastIP: client.remoteAddress))
            authorizeClient(client)
            return
        }

        // Not trusted yet -> queue Mac approval prompt and send 4-digit verification code
        let code = String(format: "%04d", Int.random(in: 1000...9999))
        let req = PendingConnectionRequest(
            id: client.id,
            deviceId: cleanId.isEmpty ? client.id.uuidString : cleanId,
            deviceName: cleanName,
            remoteIP: client.remoteAddress,
            verificationCode: code
        )
        pendingRequests.removeAll { $0.id == client.id }
        pendingRequests.append(req)
        statusMessage = "待确认连接：\(cleanName)（\(code)）"
        client.sendJSON(AuthPendingMessage(
            hostName: Host.current().localizedName ?? "Mac",
            verificationCode: code
        ))
        // Temporarily restore Mac screen brightness so the user can clearly see the verification dialog.
        syncDisplayState()
        onPendingRequestsChanged?(pendingRequests)
    }

    private func authorizeClient(_ client: WebSocketClient) {
        guard !client.isAuthorized else { return }
        client.setAuthorized(true)

        stopCaptureTask?.cancel()
        stopCaptureTask = nil
        connectedClientCount = webServer?.authorizedClientCount ?? 0
        statusMessage = "已连接 \(connectedClientCount) 台设备"
        refreshPermissions()
        syncMacMuteState()
        syncSleepState()
        syncDisplayState()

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
                allowClamshellWhileConnected: config.allowClamshellWhileConnected,
                dimMacScreenWhileConnected: config.dimMacScreenWhileConnected,
                autoRedimDelaySeconds: config.autoRedimDelaySeconds,
                lockMacOnDisconnect: config.lockMacOnDisconnect,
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
        if pendingRequests.contains(where: { $0.id == client.id }) {
            pendingRequests.removeAll { $0.id == client.id }
            onPendingRequestsChanged?(pendingRequests)
        }

        let wasAuthorized = client.isAuthorized
        let wasExplicitDisconnect = explicitDisconnectClientIDs.remove(client.id) != nil
        connectedClientCount = webServer?.authorizedClientCount ?? 0
        if wasAuthorized {
            inputInjector.releaseAllKeys()
        }

        if connectedClientCount == 0 {
            audioController.restoreMacMuteStateIfNeeded()
            if pendingRequests.isEmpty {
                statusMessage = "等待 iPad 连接（\(lanURL)）"
            }
            // If iPad explicitly tapped "结束连接", finalize immediately; otherwise wait 10s so page reloads
            // do not flash Mac screen brightness or trigger accidental screen locking.
            stopCaptureTask?.cancel()
            let graceNanoseconds: UInt64 = wasExplicitDisconnect ? 0 : 10_000_000_000
            stopCaptureTask = Task { [weak self] in
                if graceNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: graceNanoseconds)
                }
                guard !Task.isCancelled, let self, self.connectedClientCount == 0 else { return }
                await self.captureEngine.stopCapture()
                self.isCapturing = false
                self.displayController.restoreBrightnessIfNeeded()
                self.sleepController.deactivateAll()
                if wasAuthorized && self.config.lockMacOnDisconnect {
                    self.displayController.lockScreenImmediately()
                }
            }
        } else {
            statusMessage = "已连接 \(connectedClientCount) 台设备"
            syncDisplayState()
        }
    }

    private nonisolated func handleClientText(client: WebSocketClient, text: String) {
        guard let data = text.data(using: .utf8),
              let msg = try? JSONDecoder().decode(ClientControlMessage.self, from: data) else {
            return
        }

        if msg.type == "auth" {
            let devId = msg.deviceId ?? ""
            let devName = msg.deviceName ?? "iPad 设备"
            Task { @MainActor [weak self] in
                self?.handleClientAuth(client: client, deviceId: devId, deviceName: devName)
            }
            return
        }

        // Strict authorization gate: ignore ALL input and config commands from unapproved clients.
        guard client.isAuthorized else { return }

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
                if let clamshell = msg.allowClamshellWhileConnected { updated.allowClamshellWhileConnected = clamshell }
                if let dimScreen = msg.dimMacScreenWhileConnected { updated.dimMacScreenWhileConnected = dimScreen }
                if let redimDelay = msg.autoRedimDelaySeconds { updated.autoRedimDelaySeconds = redimDelay }
                if let lockMac = msg.lockMacOnDisconnect { updated.lockMacOnDisconnect = lockMac }
                if let ls = msg.losslessStill { updated.losslessStill = ls }
                if let sid = msg.sourceId { updated.sourceId = sid }
                self.applyConfig(updated)

            case "disconnect":
                self.explicitDisconnectClientIDs.insert(client.id)
                client.close()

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

    private func syncSleepState() {
        sleepController.update(
            hasAuthorizedClients: connectedClientCount > 0,
            allowClamshell: config.allowClamshellWhileConnected
        )
    }

    private func syncDisplayState() {
        if connectedClientCount > 0 && config.dimMacScreenWhileConnected && pendingRequests.isEmpty {
            displayController.dimDisplaysIfNeeded(autoRedimDelaySeconds: config.autoRedimDelaySeconds)
        } else {
            displayController.restoreBrightnessIfNeeded()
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
        for client in webServer?.authorizedClients() ?? [] {
            client.sendJSON(value)
        }
    }
}
