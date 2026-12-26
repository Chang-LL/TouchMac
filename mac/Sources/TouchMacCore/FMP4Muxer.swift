import Foundation

/// Minimal, spec-compliant ISO BMFF fragmented MP4 (fMP4) muxer for low-latency H.264 streaming
/// compatible with iPadOS Safari ManagedMediaSource / MediaSource Extensions.
public final class FMP4Muxer {
    public let timescale: UInt32 = 90_000

    private var sequenceNumber: UInt32 = 1
    private var baseDecodeTime: UInt64 = 0

    public init() {}

    public func resetTimeline() {
        sequenceNumber = 1
        baseDecodeTime = 0
    }

    /// Computes RFC 6381 codec string (e.g. "avc1.64002a") from raw H.264 SPS NAL bytes.
    public static func codecString(fromSPS sps: Data) -> String {
        guard sps.count >= 4 else { return "avc1.64002a" }
        let profile = sps[sps.startIndex + 1]
        let compat = sps[sps.startIndex + 2]
        let level = sps[sps.startIndex + 3]
        return String(format: "avc1.%02x%02x%02x", profile, compat, level)
    }

    /// Builds `ftyp` + `moov` initialization segment for an H.264 track.
    public func makeInitSegment(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        var out = Data()
        out.append(makeFtyp())
        out.append(makeMoov(width: width, height: height, sps: sps, pps: pps))
        return out
    }

    /// Builds a single-sample `moof` + `mdat` media fragment from AVCC length-prefixed H.264 payload.
    public func makeMediaSegment(
        avccSampleData: Data,
        durationSeconds: Double,
        isKeyframe: Bool
    ) -> (data: Data, sequenceNumber: UInt32) {
        let seq = sequenceNumber
        sequenceNumber &+= 1

        let sampleDuration = max(UInt32(1), UInt32((durationSeconds * Double(timescale)).rounded()))
        let decodeTime = baseDecodeTime
        baseDecodeTime &+= UInt64(sampleDuration)

        // ISO/IEC 14496-12 sample_flags:
        // Keyframe (sync): depends_on = 2 (does not depend on others), is_non_sync = 0 -> 0x02000000
        // Delta frame: depends_on = 1 (depends on others), is_non_sync = 1 -> 0x01010000
        let sampleFlags: UInt32 = isKeyframe ? 0x0200_0000 : 0x0101_0000

        let moof = makeMoof(
            sequenceNumber: seq,
            baseMediaDecodeTime: decodeTime,
            sampleDuration: sampleDuration,
            sampleSize: UInt32(avccSampleData.count),
            sampleFlags: sampleFlags
        )
        let mdat = box("mdat", body: avccSampleData)

        var fragment = Data(capacity: moof.count + mdat.count)
        fragment.append(moof)
        fragment.append(mdat)
        return (fragment, seq)
    }

    // MARK: - Init Boxes

    private func makeFtyp() -> Data {
        var body = Data()
        body.appendFourCC("isom")
        body.appendUInt32BE(0x0000_0200) // minor_version
        body.appendFourCC("isom")
        body.appendFourCC("iso5")
        body.appendFourCC("iso6")
        body.appendFourCC("avc1")
        body.appendFourCC("mp41")
        return box("ftyp", body: body)
    }

    private func makeMoov(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        var body = Data()
        body.append(makeMvhd())
        body.append(makeTrak(width: width, height: height, sps: sps, pps: pps))
        body.append(makeMvex())
        return box("moov", body: body)
    }

    private func makeMvhd() -> Data {
        var body = Data()
        body.appendUInt32BE(0) // creation_time
        body.appendUInt32BE(0) // modification_time
        body.appendUInt32BE(timescale)
        body.appendUInt32BE(0) // duration = 0 (fragmented)
        body.appendUInt32BE(0x0001_0000) // rate 1.0
        body.appendUInt16BE(0x0100) // volume 1.0
        body.append(Data(repeating: 0, count: 10)) // reserved
        // unity matrix (9 * 4 bytes)
        let matrix: [UInt32] = [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000]
        for v in matrix { body.appendUInt32BE(v) }
        body.append(Data(repeating: 0, count: 24)) // pre_defined
        body.appendUInt32BE(2) // next_track_ID
        return fullBox("mvhd", version: 0, flags: 0, body: body)
    }

    private func makeTrak(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        var body = Data()
        body.append(makeTkhd(width: width, height: height))
        body.append(makeMdia(width: width, height: height, sps: sps, pps: pps))
        return box("trak", body: body)
    }

    private func makeTkhd(width: UInt16, height: UInt16) -> Data {
        var body = Data()
        body.appendUInt32BE(0) // creation_time
        body.appendUInt32BE(0) // modification_time
        body.appendUInt32BE(1) // track_ID
        body.appendUInt32BE(0) // reserved
        body.appendUInt32BE(0) // duration
        body.append(Data(repeating: 0, count: 8)) // reserved
        body.appendUInt16BE(0) // layer
        body.appendUInt16BE(0) // alternate_group
        body.appendUInt16BE(0) // volume
        body.appendUInt16BE(0) // reserved
        let matrix: [UInt32] = [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000]
        for v in matrix { body.appendUInt32BE(v) }
        body.appendUInt32BE(UInt32(width) << 16)
        body.appendUInt32BE(UInt32(height) << 16)
        // flags: 0x000003 = track_enabled | track_in_movie
        return fullBox("tkhd", version: 0, flags: 0x000003, body: body)
    }

    private func makeMdia(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        var body = Data()
        body.append(makeMdhd())
        body.append(makeHdlr())
        body.append(makeMinf(width: width, height: height, sps: sps, pps: pps))
        return box("mdia", body: body)
    }

    private func makeMdhd() -> Data {
        var body = Data()
        body.appendUInt32BE(0) // creation_time
        body.appendUInt32BE(0) // modification_time
        body.appendUInt32BE(timescale)
        body.appendUInt32BE(0) // duration
        body.appendUInt16BE(0x55c4) // language = 'und'
        body.appendUInt16BE(0) // pre_defined
        return fullBox("mdhd", version: 0, flags: 0, body: body)
    }

    private func makeHdlr() -> Data {
        var body = Data()
        body.appendUInt32BE(0) // pre_defined
        body.appendFourCC("vide")
        body.append(Data(repeating: 0, count: 12)) // reserved
        body.append(contentsOf: "TouchMac Video\0".utf8)
        return fullBox("hdlr", version: 0, flags: 0, body: body)
    }

    private func makeMinf(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        var body = Data()
        // vmhd
        var vmhdBody = Data()
        vmhdBody.appendUInt16BE(0) // graphicsmode
        vmhdBody.append(Data(repeating: 0, count: 6)) // opcolor
        body.append(fullBox("vmhd", version: 0, flags: 1, body: vmhdBody))

        // dinf -> dref -> url
        let urlBox = fullBox("url ", version: 0, flags: 1, body: Data())
        var drefBody = Data()
        drefBody.appendUInt32BE(1) // entry_count
        drefBody.append(urlBox)
        let drefBox = fullBox("dref", version: 0, flags: 0, body: drefBody)
        body.append(box("dinf", body: drefBox))

        // stbl
        body.append(makeStbl(width: width, height: height, sps: sps, pps: pps))
        return box("minf", body: body)
    }

    private func makeStbl(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        var body = Data()
        body.append(makeStsd(width: width, height: height, sps: sps, pps: pps))
        body.append(fullBox("stts", version: 0, flags: 0, body: uint32Data(0)))
        body.append(fullBox("stsc", version: 0, flags: 0, body: uint32Data(0)))
        var stszBody = Data()
        stszBody.appendUInt32BE(0) // sample_size
        stszBody.appendUInt32BE(0) // sample_count
        body.append(fullBox("stsz", version: 0, flags: 0, body: stszBody))
        body.append(fullBox("stco", version: 0, flags: 0, body: uint32Data(0)))
        return box("stbl", body: body)
    }

    private func makeStsd(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        let avc1 = makeAvc1(width: width, height: height, sps: sps, pps: pps)
        var body = Data()
        body.appendUInt32BE(1) // entry_count
        body.append(avc1)
        return fullBox("stsd", version: 0, flags: 0, body: body)
    }

    private func makeAvc1(width: UInt16, height: UInt16, sps: Data, pps: Data) -> Data {
        var body = Data()
        body.append(Data(repeating: 0, count: 6)) // reserved
        body.appendUInt16BE(1) // data_reference_index
        body.append(Data(repeating: 0, count: 16)) // pre_defined + reserved
        body.appendUInt16BE(width)
        body.appendUInt16BE(height)
        body.appendUInt32BE(0x0048_0000) // horizresolution 72 dpi
        body.appendUInt32BE(0x0048_0000) // vertresolution 72 dpi
        body.appendUInt32BE(0) // reserved
        body.appendUInt16BE(1) // frame_count
        body.append(Data(repeating: 0, count: 32)) // compressorname
        body.appendUInt16BE(0x0018) // depth = 24
        body.appendUInt16BE(0xFFFF) // pre_defined = -1
        body.append(makeAvcC(sps: sps, pps: pps))
        return box("avc1", body: body)
    }

    private func makeAvcC(sps: Data, pps: Data) -> Data {
        let profile = sps.count >= 2 ? sps[sps.startIndex + 1] : 0x64
        let compat = sps.count >= 3 ? sps[sps.startIndex + 2] : 0x00
        let level = sps.count >= 4 ? sps[sps.startIndex + 3] : 0x2a

        var body = Data()
        body.append(1) // configurationVersion
        body.append(profile)
        body.append(compat)
        body.append(level)
        body.append(0xFF) // 6 bits reserved (111111) + lengthSizeMinusOne (3 => 4-byte NAL lengths)
        body.append(0xE1) // 3 bits reserved (111) + numOfSequenceParameterSets (1)
        body.appendUInt16BE(UInt16(sps.count))
        body.append(sps)
        body.append(1) // numOfPictureParameterSets
        body.appendUInt16BE(UInt16(pps.count))
        body.append(pps)
        return box("avcC", body: body)
    }

    private func makeMvex() -> Data {
        var trexBody = Data()
        trexBody.appendUInt32BE(1) // track_ID
        trexBody.appendUInt32BE(1) // default_sample_description_index
        trexBody.appendUInt32BE(0) // default_sample_duration
        trexBody.appendUInt32BE(0) // default_sample_size
        trexBody.appendUInt32BE(0) // default_sample_flags
        let trex = fullBox("trex", version: 0, flags: 0, body: trexBody)
        return box("mvex", body: trex)
    }

    // MARK: - Media Fragment Boxes

    private func makeMoof(
        sequenceNumber: UInt32,
        baseMediaDecodeTime: UInt64,
        sampleDuration: UInt32,
        sampleSize: UInt32,
        sampleFlags: UInt32
    ) -> Data {
        let mfhd = fullBox("mfhd", version: 0, flags: 0, body: uint32Data(sequenceNumber))

        // tfhd: flags = 0x020000 (default-base-is-moof)
        let tfhd = fullBox("tfhd", version: 0, flags: 0x020000, body: uint32Data(1))

        // tfdt version 1 (64-bit baseMediaDecodeTime)
        var tfdtBody = Data()
        tfdtBody.appendUInt64BE(baseMediaDecodeTime)
        let tfdt = fullBox("tfdt", version: 1, flags: 0, body: tfdtBody)

        // trun: flags = 0x000001 (data-offset) | 0x000100 (sample-duration) | 0x000200 (sample-size) | 0x000400 (sample-flags)
        let trunFlags: UInt32 = 0x000701
        // Compute moof size in advance so data_offset points precisely to mdat payload (moofSize + 8)
        let trunSize = 12 /* fullBox header */ + 4 /* sample_count */ + 4 /* data_offset */ + 12 /* dur+size+flags */
        let trafSize = 8 + tfhd.count + tfdt.count + trunSize
        let moofSize = 8 + mfhd.count + trafSize
        let dataOffset = UInt32(moofSize + 8)

        var trunBody = Data()
        trunBody.appendUInt32BE(1) // sample_count
        trunBody.appendUInt32BE(dataOffset)
        trunBody.appendUInt32BE(sampleDuration)
        trunBody.appendUInt32BE(sampleSize)
        trunBody.appendUInt32BE(sampleFlags)
        let trun = fullBox("trun", version: 0, flags: trunFlags, body: trunBody)

        var trafBody = Data(capacity: tfhd.count + tfdt.count + trun.count)
        trafBody.append(tfhd)
        trafBody.append(tfdt)
        trafBody.append(trun)
        let traf = box("traf", body: trafBody)

        var moofBody = Data(capacity: mfhd.count + traf.count)
        moofBody.append(mfhd)
        moofBody.append(traf)
        return box("moof", body: moofBody)
    }

    // MARK: - Box Helpers

    private func box(_ type: String, body: Data) -> Data {
        var out = Data(capacity: 8 + body.count)
        out.appendUInt32BE(UInt32(8 + body.count))
        out.appendFourCC(type)
        out.append(body)
        return out
    }

    private func fullBox(_ type: String, version: UInt8, flags: UInt32, body: Data) -> Data {
        var out = Data(capacity: 12 + body.count)
        out.appendUInt32BE(UInt32(12 + body.count))
        out.appendFourCC(type)
        let versionAndFlags = (UInt32(version) << 24) | (flags & 0x00FF_FFFF)
        out.appendUInt32BE(versionAndFlags)
        out.append(body)
        return out
    }

    private func uint32Data(_ value: UInt32) -> Data {
        var d = Data(capacity: 4)
        d.appendUInt32BE(value)
        return d
    }
}

private extension Data {
    mutating func appendFourCC(_ s: String) {
        let bytes = Array(s.utf8)
        precondition(bytes.count == 4, "FourCC must be 4 bytes")
        append(contentsOf: bytes)
    }

    mutating func appendUInt16BE(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendUInt32BE(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendUInt64BE(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}
