import Foundation
import CoreGraphics

public enum VideoMode: String, Codable, Sendable, CaseIterable {
    case jpeg
    case h264
}

public struct CaptureSourceInfo: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: String // "display" | "window"
    public let title: String
    public let appName: String
    public let width: Int
    public let height: Int
    public let x: Double
    public let y: Double
    public let pid: Int32?

    public var frame: CGRect {
        CGRect(x: x, y: y, width: Double(width), height: Double(height))
    }

    public init(
        id: String,
        kind: String,
        title: String,
        appName: String,
        width: Int,
        height: Int,
        x: Double,
        y: Double,
        pid: Int32? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.appName = appName
        self.width = width
        self.height = height
        self.x = x
        self.y = y
        self.pid = pid
    }
}

public struct StreamConfig: Codable, Equatable, Sendable {
    public var mode: VideoMode
    public var quality: Int // 45...98
    public var fps: Int // 15...60
    public var maxWidth: Int // 960...3840
    public var audioEnabled: Bool
    public var muteMacWhileConnected: Bool
    public var allowClamshellWhileConnected: Bool
    public var dimMacScreenWhileConnected: Bool
    public var autoRedimDelaySeconds: Int // 0 = off, 15/30/60 = re-dim after manual F2 brighten
    public var lockMacOnDisconnect: Bool
    public var losslessStill: Bool
    public var sourceId: String?

    public init(
        mode: VideoMode = .jpeg,
        quality: Int = 92,
        fps: Int = 30,
        maxWidth: Int = 2560,
        audioEnabled: Bool = true,
        muteMacWhileConnected: Bool = true,
        allowClamshellWhileConnected: Bool = false,
        dimMacScreenWhileConnected: Bool = false,
        autoRedimDelaySeconds: Int = 15,
        lockMacOnDisconnect: Bool = false,
        losslessStill: Bool = true,
        sourceId: String? = nil
    ) {
        self.mode = mode
        self.quality = quality
        self.fps = fps
        self.maxWidth = maxWidth
        self.audioEnabled = audioEnabled
        self.muteMacWhileConnected = muteMacWhileConnected
        self.allowClamshellWhileConnected = allowClamshellWhileConnected
        self.dimMacScreenWhileConnected = dimMacScreenWhileConnected
        self.autoRedimDelaySeconds = autoRedimDelaySeconds
        self.lockMacOnDisconnect = lockMacOnDisconnect
        self.losslessStill = losslessStill
        self.sourceId = sourceId
    }

    public mutating func clamp() {
        quality = min(max(quality, 45), 98)
        fps = min(max(fps, 15), 60)
        maxWidth = min(max(maxWidth, 960), 3840)
        autoRedimDelaySeconds = min(max(autoRedimDelaySeconds, 0), 300)
    }
}

public struct PermissionStatus: Codable, Equatable, Sendable {
    public let screenRecording: Bool
    public let accessibility: Bool

    public init(screenRecording: Bool, accessibility: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
    }
}

public struct TrustedDevice: Codable, Identifiable, Equatable, Sendable {
    public let id: String // client deviceId
    public let name: String
    public let lastIP: String
    public let approvedAt: Date

    public init(id: String, name: String, lastIP: String, approvedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.lastIP = lastIP
        self.approvedAt = approvedAt
    }
}

public struct PendingConnectionRequest: Identifiable, Equatable, Sendable {
    public let id: UUID // WebSocketClient.id
    public let deviceId: String
    public let deviceName: String
    public let remoteIP: String
    public let verificationCode: String
    public let requestedAt: Date

    public init(
        id: UUID,
        deviceId: String,
        deviceName: String,
        remoteIP: String,
        verificationCode: String,
        requestedAt: Date = Date()
    ) {
        self.id = id
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.remoteIP = remoteIP
        self.verificationCode = verificationCode
        self.requestedAt = requestedAt
    }
}

// MARK: - Client -> Server JSON messages

public struct ClientControlMessage: Decodable, Sendable {
    public let type: String
    public let action: String?
    public let x: Double?
    public let y: Double?
    public let dx: Double?
    public let dy: Double?
    public let keyCode: UInt16?
    public let flags: [String]?
    public let text: String?
    public let deviceId: String?
    public let deviceName: String?
    public let mode: VideoMode?
    public let quality: Int?
    public let fps: Int?
    public let maxWidth: Int?
    public let audioEnabled: Bool?
    public let muteMacWhileConnected: Bool?
    public let allowClamshellWhileConnected: Bool?
    public let dimMacScreenWhileConnected: Bool?
    public let autoRedimDelaySeconds: Int?
    public let lockMacOnDisconnect: Bool?
    public let losslessStill: Bool?
    public let sourceId: String?
}

// MARK: - Server -> Client JSON messages

public struct HelloMessage: Encodable, Sendable {
    public let type = "hello"
    public let hostName: String
    public let sources: [CaptureSourceInfo]
    public let activeSourceId: String?
    public let mode: VideoMode
    public let quality: Int
    public let fps: Int
    public let maxWidth: Int
    public let audioEnabled: Bool
    public let muteMacWhileConnected: Bool
    public let allowClamshellWhileConnected: Bool
    public let dimMacScreenWhileConnected: Bool
    public let autoRedimDelaySeconds: Int
    public let lockMacOnDisconnect: Bool
    public let losslessStill: Bool
    public let codec: String?
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let permissions: PermissionStatus
}

public struct SourcesMessage: Encodable, Sendable {
    public let type = "sources"
    public let sources: [CaptureSourceInfo]
    public let activeSourceId: String?
}

public struct StreamInfoMessage: Encodable, Sendable {
    public let type = "streamInfo"
    public let mode: VideoMode
    public let codec: String?
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let activeSourceId: String?
    public let audioEnabled: Bool
}

public struct ErrorMessage: Encodable, Sendable {
    public let type = "error"
    public let message: String
}

public struct AuthPendingMessage: Encodable, Sendable {
    public let type = "authPending"
    public let hostName: String
    public let verificationCode: String
}

public struct AuthDeniedMessage: Encodable, Sendable {
    public let type = "authDenied"
    public let message: String
}

// MARK: - Binary Packet Framing (Protocol v1)

public enum BinaryPacketType: UInt8 {
    case jpegFrame = 0x01
    case h264Init = 0x02
    case h264Fragment = 0x03
    case audioPCM = 0x04
    case pngFrame = 0x05
}

public enum PacketBuilder {
    public static func makeJPEGFrame(width: UInt16, height: UInt16, seq: UInt32, jpegData: Data) -> Data {
        var packet = Data(capacity: 9 + jpegData.count)
        packet.append(BinaryPacketType.jpegFrame.rawValue)
        appendUInt16BE(&packet, width)
        appendUInt16BE(&packet, height)
        appendUInt32BE(&packet, seq)
        packet.append(jpegData)
        return packet
    }

    public static func makePNGFrame(width: UInt16, height: UInt16, seq: UInt32, pngData: Data) -> Data {
        var packet = Data(capacity: 9 + pngData.count)
        packet.append(BinaryPacketType.pngFrame.rawValue)
        appendUInt16BE(&packet, width)
        appendUInt16BE(&packet, height)
        appendUInt32BE(&packet, seq)
        packet.append(pngData)
        return packet
    }

    public static func makeH264Init(width: UInt16, height: UInt16, initSegment: Data) -> Data {
        var packet = Data(capacity: 5 + initSegment.count)
        packet.append(BinaryPacketType.h264Init.rawValue)
        appendUInt16BE(&packet, width)
        appendUInt16BE(&packet, height)
        packet.append(initSegment)
        return packet
    }

    public static func makeH264Fragment(isKeyframe: Bool, seq: UInt32, fragmentData: Data) -> Data {
        var packet = Data(capacity: 6 + fragmentData.count)
        packet.append(BinaryPacketType.h264Fragment.rawValue)
        packet.append(isKeyframe ? 0x01 : 0x00)
        appendUInt32BE(&packet, seq)
        packet.append(fragmentData)
        return packet
    }

    public static func makeAudioPCM(sampleRate: UInt32, channels: UInt8, pcmData: Data) -> Data {
        var packet = Data(capacity: 6 + pcmData.count)
        packet.append(BinaryPacketType.audioPCM.rawValue)
        appendUInt32BE(&packet, sampleRate)
        packet.append(channels)
        packet.append(pcmData)
        return packet
    }

    private static func appendUInt16BE(_ data: inout Data, _ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}
