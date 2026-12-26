import XCTest
import CoreGraphics
@testable import TouchMacCore

final class ProtocolAndMuxerTests: XCTestCase {
    func testWebSocketAcceptKeyMatchesRFC6455Vector() {
        // RFC 6455 Section 1.3 official test vector
        let accept = WebSocketCodec.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==")
        XCTAssertEqual(accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    func testWebSocketEncodeAndDecodeMaskedClientFrame() {
        let message = Data("{\"type\":\"mouse\",\"action\":\"down\",\"x\":0.5,\"y\":0.5}".utf8)
        let mask: [UInt8] = [0x37, 0xfa, 0x21, 0x3d]
        var raw = Data([0x81, UInt8(0x80 | message.count)])
        raw.append(contentsOf: mask)
        for (i, b) in message.enumerated() {
            raw.append(b ^ mask[i & 3])
        }

        let frame = WebSocketCodec.decodeNextFrame(from: &raw)
        XCTAssertNotNil(frame)
        XCTAssertEqual(frame?.fin, true)
        XCTAssertEqual(frame?.opcode, .text)
        XCTAssertEqual(frame?.payload, message)
        XCTAssertTrue(raw.isEmpty)
    }

    func testWebSocketEncodeAndDecodeExtended16BitPayload() {
        let payload = Data(repeating: 0xAB, count: 4096)
        var encoded = WebSocketCodec.encodeFrame(opcode: .binary, payload: payload)
        let decoded = WebSocketCodec.decodeNextFrame(from: &encoded)
        XCTAssertEqual(decoded?.opcode, .binary)
        XCTAssertEqual(decoded?.payload, payload)
        XCTAssertTrue(encoded.isEmpty)
    }

    func testFMP4MuxerInitAndFragmentOffsets() {
        let sps = Data([0x67, 0x64, 0x00, 0x2a, 0xac, 0xd9, 0x40])
        let pps = Data([0x68, 0xeb, 0xe3, 0xcb, 0x22, 0xc0])
        XCTAssertEqual(FMP4Muxer.codecString(fromSPS: sps), "avc1.64002a")

        let muxer = FMP4Muxer()
        let initSeg = muxer.makeInitSegment(width: 1600, height: 1000, sps: sps, pps: pps)
        XCTAssertEqual(String(data: initSeg[4..<8], encoding: .ascii), "ftyp")
        let ftypSize = Int(initSeg.readUInt32BE(at: 0))
        XCTAssertEqual(String(data: initSeg[(ftypSize + 4)..<(ftypSize + 8)], encoding: .ascii), "moov")

        let sample = Data([0x00, 0x00, 0x00, 0x04, 0x65, 0x88, 0x84, 0x00])
        let (frag, seq) = muxer.makeMediaSegment(avccSampleData: sample, durationSeconds: 1.0 / 30.0, isKeyframe: true)
        XCTAssertEqual(seq, 1)
        XCTAssertEqual(String(data: frag[4..<8], encoding: .ascii), "moof")
        let moofSize = Int(frag.readUInt32BE(at: 0))
        XCTAssertEqual(String(data: frag[(moofSize + 4)..<(moofSize + 8)], encoding: .ascii), "mdat")

        // Verify trun data_offset equals moofSize + 8 (points directly to first byte of sample payload)
        let trunMarker = Data("trun".utf8)
        let trunRange = frag.range(of: trunMarker)
        XCTAssertNotNil(trunRange)
        if let trunRange {
            // After 'trun': 4 bytes version+flags, 4 bytes sample_count, 4 bytes data_offset
            let dataOffsetPos = trunRange.upperBound + 8
            let dataOffset = Int(frag.readUInt32BE(at: dataOffsetPos))
            XCTAssertEqual(dataOffset, moofSize + 8)
            XCTAssertEqual(Data(frag[dataOffset..<(dataOffset + sample.count)]), sample)
        }
    }

    func testNormalizedCoordinateMappingAndClamping() {
        let windowFrame = CGRect(x: 100, y: 200, width: 1200, height: 800)
        let center = InputInjector.mapNormalizedPoint(x: 0.5, y: 0.25, in: windowFrame)
        XCTAssertEqual(center.x, 700, accuracy: 0.001)
        XCTAssertEqual(center.y, 400, accuracy: 0.001)

        let clampedLow = InputInjector.mapNormalizedPoint(x: -0.2, y: -1.0, in: windowFrame)
        XCTAssertEqual(clampedLow.x, 100, accuracy: 0.001)
        XCTAssertEqual(clampedLow.y, 200, accuracy: 0.001)

        let clampedHigh = InputInjector.mapNormalizedPoint(x: 1.5, y: 2.0, in: windowFrame)
        XCTAssertEqual(clampedHigh.x, 1300, accuracy: 0.001)
        XCTAssertEqual(clampedHigh.y, 1000, accuracy: 0.001)
    }

    func testBinaryPacketHeaders() {
        let jpeg = PacketBuilder.makeJPEGFrame(width: 1600, height: 1000, seq: 42, jpegData: Data([0xFF, 0xD8]))
        XCTAssertEqual(jpeg[0], BinaryPacketType.jpegFrame.rawValue)
        XCTAssertEqual(jpeg.readUInt16BE(at: 1), 1600)
        XCTAssertEqual(jpeg.readUInt16BE(at: 3), 1000)
        XCTAssertEqual(jpeg.readUInt32BE(at: 5), 42)
        XCTAssertEqual(jpeg.count, 11)

        let pcm = PacketBuilder.makeAudioPCM(sampleRate: 48000, channels: 2, pcmData: Data([1, 2, 3, 4]))
        XCTAssertEqual(pcm[0], BinaryPacketType.audioPCM.rawValue)
        XCTAssertEqual(pcm.readUInt32BE(at: 1), 48000)
        XCTAssertEqual(pcm[5], 2)
        XCTAssertEqual(pcm.count, 10)

        let png = PacketBuilder.makePNGFrame(width: 2560, height: 1600, seq: 99, pngData: Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(png[0], BinaryPacketType.pngFrame.rawValue)
        XCTAssertEqual(png.readUInt16BE(at: 1), 2560)
        XCTAssertEqual(png.readUInt16BE(at: 3), 1600)
        XCTAssertEqual(png.readUInt32BE(at: 5), 99)
        XCTAssertEqual(png.count, 13)
    }

    func testKeyboardFlagsAndUnicodeControlMessageDecoding() throws {
        let flags = InputInjector.cgEventFlags(from: ["cmd", "shift", "opt", "ctrl"])
        XCTAssertTrue(flags.contains(.maskCommand))
        XCTAssertTrue(flags.contains(.maskShift))
        XCTAssertTrue(flags.contains(.maskAlternate))
        XCTAssertTrue(flags.contains(.maskControl))

        let json = """
        {"type":"text","text":"杀戮尖塔","muteMacWhileConnected":true}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ClientControlMessage.self, from: json)
        XCTAssertEqual(decoded.type, "text")
        XCTAssertEqual(decoded.text, "杀戮尖塔")
        XCTAssertEqual(decoded.muteMacWhileConnected, true)
    }

    func testAuthHandshakeAndTrustedDeviceCodable() throws {
        let authJSON = """
        {"type":"auth","deviceId":"ipad-001","deviceName":"iPad (Safari)"}
        """.data(using: .utf8)!
        let authMsg = try JSONDecoder().decode(ClientControlMessage.self, from: authJSON)
        XCTAssertEqual(authMsg.type, "auth")
        XCTAssertEqual(authMsg.deviceId, "ipad-001")
        XCTAssertEqual(authMsg.deviceName, "iPad (Safari)")

        let trusted = TrustedDevice(id: "ipad-001", name: "iPad (Safari)", lastIP: "192.168.1.25")
        let encoded = try JSONEncoder().encode([trusted])
        let restored = try JSONDecoder().decode([TrustedDevice].self, from: encoded)
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.id, "ipad-001")
        XCTAssertEqual(restored.first?.lastIP, "192.168.1.25")
    }

    func testRemoteEventMagicTagDetection() {
        let tagged = CGEvent(source: nil)
        tagged?.setIntegerValueField(.eventSourceUserData, value: InputInjector.remoteEventMagicTag)
        XCTAssertTrue(InputInjector.isRemoteInjectedEvent(tagged))

        let physical = CGEvent(source: nil)
        XCTAssertFalse(InputInjector.isRemoteInjectedEvent(physical))
        XCTAssertFalse(InputInjector.isRemoteInjectedEvent(nil))
    }
}

private extension Data {
    func readUInt16BE(at offset: Int) -> UInt16 {
        let i = startIndex + offset
        return (UInt16(self[i]) << 8) | UInt16(self[i + 1])
    }

    func readUInt32BE(at offset: Int) -> UInt32 {
        let i = startIndex + offset
        return (UInt32(self[i]) << 24)
            | (UInt32(self[i + 1]) << 16)
            | (UInt32(self[i + 2]) << 8)
            | UInt32(self[i + 3])
    }
}
