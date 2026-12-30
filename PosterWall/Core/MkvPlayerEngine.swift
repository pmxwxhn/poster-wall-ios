import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import AudioToolbox
import UIKit

// MARK: - 设备端 MKV 播放引擎
//
// 思路：不依赖服务端转封装。App 自己用 HTTP Range 读取 MKV，解析 EBML/Matroska 结构拿到
// 视频块与音频块，H.264/HEVC 走 VideoToolbox 硬件解码（AVSampleBufferDisplayLayer），
// AAC 走 AVSampleBufferAudioRenderer，由 AVSampleBufferRenderSynchronizer 统一时钟同步。
// 这样 NAS 只负责按 Range 透传原始字节，不消耗 CPU、不落盘。

enum MkvError: Error, LocalizedError {
    case io(String)
    case unsupported(String)
    case eof

    var errorDescription: String? {
        switch self {
        case .io(let m): return m
        case .unsupported(let m): return m
        case .eof: return "文件结束"
        }
    }
}

// MARK: - 小工具

@inline(__always) private func byteAt(_ d: Data, _ i: Int) -> UInt8 {
    d[d.startIndex + i]
}

private func beUInt(_ d: Data) -> UInt64 {
    var v: UInt64 = 0
    for i in 0..<min(d.count, 8) { v = (v << 8) | UInt64(byteAt(d, i)) }
    return v
}

private func beInt(_ d: Data) -> Int64 {
    guard !d.isEmpty else { return 0 }
    var v: Int64 = Int64(Int8(bitPattern: byteAt(d, 0)))
    for i in 1..<min(d.count, 8) { v = (v << 8) | Int64(byteAt(d, i)) }
    return v
}

private func beFloat(_ d: Data) -> Double {
    if d.isEmpty { return 0 }
    var raw: UInt64 = 0
    for i in 0..<min(d.count, 8) { raw = (raw << 8) | UInt64(byteAt(d, i)) }
    if d.count == 8 { return Double(bitPattern: raw) }
    if d.count == 4 { return Double(Float(bitPattern: UInt32(raw))) }
    return Double(raw)
}

// MARK: - 随机读取（HTTP Range + 分块缓存）

final class MkvByteReader {
    let url: URL
    private let session: URLSession
    private var total: Int64 = 0
    private var cacheStart: Int64 = -1
    private var cache = Data()
    private let chunkSize: Int64 = 2 * 1024 * 1024
    private var closed = false
    private let lock = NSLock()

    init(url: URL) {
        self.url = url
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = .shared
        cfg.httpShouldSetCookies = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: cfg)
    }

    var totalLength: Int64 { total }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if closed { return }
        closed = true
        session.invalidateAndCancel()
    }

    func open() throws {
        lock.lock()
        defer { lock.unlock() }
        let (data, resp) = try fetchRaw(offset: 0, length: Int(chunkSize))
        guard let http = resp as? HTTPURLResponse else { throw MkvError.io("服务器无响应") }
        guard (200..<300).contains(http.statusCode) else {
            throw MkvError.io(http.statusCode == 401 ? "需要登录公网访问口令" : "服务器返回 HTTP \(http.statusCode)")
        }
        let mime = (http.mimeType ?? "").lowercased()
        if mime.contains("html") || mime.contains("json") {
            throw MkvError.io("服务器返回了非视频内容")
        }
        total = Self.totalLength(http)
        cacheStart = 0
        cache = data
    }

    func read(offset: Int64, length: Int) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw MkvError.io("已取消") }
        if length <= 0 { return Data() }
        if total > 0 && offset >= total { return Data() }
        if cacheStart < 0 || offset < cacheStart || offset + Int64(length) > cacheStart + Int64(cache.count) {
            try loadChunk(start: max(0, offset), need: length)
        }
        let local = Int(offset - cacheStart)
        guard local >= 0, local < cache.count else { return Data() }
        let end = min(cache.count, local + length)
        return cache.subdata(in: (cache.startIndex + local)..<(cache.startIndex + end))
    }

    private func loadChunk(start: Int64, need: Int) throws {
        let len = max(Int(chunkSize), need)
        let (data, resp) = try fetchRaw(offset: start, length: len)
        guard let http = resp as? HTTPURLResponse else { throw MkvError.io("服务器无响应") }
        guard (200..<300).contains(http.statusCode) else {
            throw MkvError.io(http.statusCode == 401 ? "需要登录公网访问口令" : "服务器返回 HTTP \(http.statusCode)")
        }
        if total <= 0 { total = Self.totalLength(http) }
        if http.statusCode == 200 && start > 0 {
            // 服务端忽略 Range 返回了整段数据，裁掉起始偏移前的内容
            let cut = Int(min(start, Int64(data.count)))
            cache = data.subdata(in: (data.startIndex + cut)..<data.endIndex)
            cacheStart = start
        } else {
            cache = data
            cacheStart = start
        }
    }

    private func fetchRaw(offset: Int64, length: Int) throws -> (Data, URLResponse) {
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 30
        req.setValue("bytes=\(offset)-\(offset + Int64(max(1, length)) - 1)", forHTTPHeaderField: "Range")
        let sem = DispatchSemaphore(value: 0)
        var outData = Data()
        var outResp: URLResponse?
        var outErr: Error?
        let task = session.dataTask(with: req) { d, r, e in
            outData = d ?? Data()
            outResp = r
            outErr = e
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 40) == .timedOut {
            task.cancel()
            throw MkvError.io("读取超时")
        }
        if let e = outErr { throw MkvError.io(e.localizedDescription) }
        guard let r = outResp else { throw MkvError.io("无响应") }
        return (outData, r)
    }

    private static func totalLength(_ http: HTTPURLResponse) -> Int64 {
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/") {
            let tail = cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if let n = Int64(tail), n > 0 { return n }
        }
        if http.statusCode == 200 && http.expectedContentLength > 0 { return http.expectedContentLength }
        return 0
    }
}

// MARK: - EBML / Matroska 解析

struct MkvTrackInfo {
    var number: UInt64 = 0
    var type: Int = 0
    var codecID: String = ""
    var codecPrivate = Data()
    var width: Int = 0
    var height: Int = 0
    var sampleRate: Double = 0
    var channels: Int = 0
}

struct MkvIndexInfo {
    var timecodeScale: Int64 = 1_000_000
    var durationSeconds: Double = 0
    var tracks: [MkvTrackInfo] = []
    var segmentStart: Int64 = 0
    var segmentEnd: Int64 = 0
    var firstClusterOffset: Int64 = 0
    var cues: [(time: Double, offset: Int64)] = []
}

struct MkvElemHeader {
    let id: UInt64
    let headerLen: Int
    let size: Int64
    let dataOffset: Int64
}

struct MkvRawFrame {
    let track: UInt64
    let relTicks: Int64
    let key: Bool
    let data: Data
}

enum MkvParse {
    static func vintLen(_ first: UInt8) -> Int {
        var len = 1
        var mask: UInt8 = 0x80
        while len <= 8 && (first & mask) == 0 {
            mask >>= 1
            len += 1
        }
        return len
    }

    /// 解析元素头（ID + 变长长度），size = -1 表示未知长度
    static func parseHeader(_ d: Data, _ p: Int) throws -> (id: UInt64, size: Int64, len: Int) {
        guard p >= 0, p < d.count else { throw MkvError.eof }
        let idLen = vintLen(byteAt(d, p))
        guard idLen >= 1, idLen <= 4, p + idLen <= d.count else { throw MkvError.io("EBML 标识无效") }
        var idVal: UInt64 = 0
        for i in 0..<idLen { idVal = (idVal << 8) | UInt64(byteAt(d, p + i)) }
        var q = p + idLen
        guard q < d.count else { throw MkvError.eof }
        let szLen = vintLen(byteAt(d, q))
        guard szLen >= 1, szLen <= 8, q + szLen <= d.count else { throw MkvError.io("EBML 长度无效") }
        var sizeVal = UInt64(byteAt(d, q) & (0xFF >> szLen))
        for i in 1..<szLen { sizeVal = (sizeVal << 8) | UInt64(byteAt(d, q + i)) }
        let bits = 7 * szLen
        let allOnes: UInt64 = bits >= 64 ? UInt64.max : ((UInt64(1) << bits) - 1)
        let size: Int64 = sizeVal == allOnes ? -1 : Int64(sizeVal)
        return (idVal, size, idLen + szLen)
    }

    /// 把一段容器负载拆成 (id, payload)
    static func children(_ d: Data) -> [(id: UInt64, payload: Data)] {
        var out: [(id: UInt64, payload: Data)] = []
        var p = 0
        while p < d.count {
            guard let h = try? parseHeader(d, p) else { break }
            guard h.size >= 0 else { break }
            let start = p + h.len
            let end = start + Int(h.size)
            guard start >= 0, end <= d.count, end >= start else { break }
            out.append((h.id, d.subdata(in: (d.startIndex + start)..<(d.startIndex + end))))
            p = end
        }
        return out
    }

    static func parseTracks(_ payload: Data) -> [MkvTrackInfo] {
        var out: [MkvTrackInfo] = []
        for entry in children(payload) where entry.id == 0xAE {
            var t = MkvTrackInfo()
            for c in children(entry.payload) {
                switch c.id {
                case 0xD7: t.number = beUInt(c.payload)
                case 0x83: t.type = Int(beUInt(c.payload))
                case 0x86: t.codecID = String(data: c.payload, encoding: .utf8) ?? ""
                case 0x63A2: t.codecPrivate = c.payload
                case 0xE0:
                    for v in children(c.payload) {
                        if v.id == 0xB0 { t.width = Int(beUInt(v.payload)) }
                        if v.id == 0xBA { t.height = Int(beUInt(v.payload)) }
                    }
                case 0xE1:
                    for a in children(c.payload) {
                        if a.id == 0xB5 { t.sampleRate = beFloat(a.payload) }
                        if a.id == 0x9F { t.channels = Int(beUInt(a.payload)) }
                    }
                default:
                    break
                }
            }
            out.append(t)
        }
        return out
    }

    /// 解析一个 Block / SimpleBlock 负载（lacing 展开为多帧）
    static func parseBlock(_ d: Data, keyframeFlag: Bool) -> [MkvRawFrame] {
        guard d.count >= 4 else { return [] }
        var p = 0
        let tl = vintLen(byteAt(d, p))
        guard tl >= 1, tl + 3 <= d.count else { return [] }
        var track: UInt64 = 0
        for i in 0..<tl { track = (track << 8) | UInt64(byteAt(d, p + i)) }
        p += tl
        let relBits = (UInt16(byteAt(d, p)) << 8) | UInt16(byteAt(d, p + 1))
        let rel = Int64(Int16(bitPattern: relBits))
        p += 2
        let flags = byteAt(d, p)
        p += 1
        let key = keyframeFlag || ((flags & 0x80) != 0)
        let lacing = (flags >> 1) & 0x03
        guard p <= d.count else { return [] }
        let rest = d.subdata(in: (d.startIndex + p)..<d.endIndex)
        var frames: [Data] = []
        if lacing == 0 {
            frames = [rest]
        } else if rest.isEmpty {
            return []
        } else {
            let num = Int(byteAt(rest, 0)) + 1
            var q = 1
            var sizes: [Int] = []
            if lacing == 1 {
                // Xiph lacing
                var ok = true
                for _ in 0..<(num - 1) {
                    var s = 0
                    var done = false
                    while q < rest.count {
                        let b = Int(byteAt(rest, q))
                        q += 1
                        s += b
                        if b != 255 { done = true; break }
                    }
                    if !done { ok = false; break }
                    sizes.append(s)
                }
                if !ok { sizes = [] }
            } else if lacing == 3 {
                // EBML lacing
                var prev = 0
                var ok = true
                for i in 0..<(num - 1) {
                    guard q < rest.count else { ok = false; break }
                    let len = vintLen(byteAt(rest, q))
                    guard len >= 1, len <= 8, q + len <= rest.count else { ok = false; break }
                    var raw = UInt64(byteAt(rest, q) & (0xFF >> len))
                    for k in 1..<len { raw = (raw << 8) | UInt64(byteAt(rest, q + k)) }
                    q += len
                    let bias: Int64 = (Int64(1) << (7 * len - 1)) - 1
                    let val: Int64 = (i == 0) ? Int64(raw) : (Int64(prev) + Int64(raw) - bias)
                    if val < 0 { ok = false; break }
                    prev = Int(val)
                    sizes.append(prev)
                }
                if !ok { sizes = [] }
            } else if lacing == 2 {
                // 固定长度
                let total = rest.count - q
                let each = total / max(1, num)
                if each > 0 { sizes = Array(repeating: each, count: num - 1) }
            }
            if !sizes.isEmpty || lacing == 2 {
                if lacing != 2 {
                    let sum = sizes.reduce(0, +)
                    let remain = rest.count - q - sum
                    if remain < 0 { sizes = [] } else { sizes.append(remain) }
                }
                if lacing == 2 {
                    // 固定长度共 num 段
                    let sum = sizes.reduce(0, +)
                    let remain = rest.count - q - sum
                    if remain > 0 { sizes.append(remain) }
                }
                for s in sizes {
                    let end = min(rest.count, q + s)
                    if q <= end, end <= rest.count {
                        frames.append(rest.subdata(in: (rest.startIndex + q)..<(rest.startIndex + end)))
                    }
                    q = end
                }
            } else {
                frames = [rest]
            }
        }
        return frames.filter { !$0.isEmpty }.map { f in
            MkvRawFrame(track: track, relTicks: rel, key: key, data: f)
        }
    }
}

// MARK: - 参数集 → CoreMedia 格式描述

enum MkvCodec {
    private static func makeFormat(parameterSets sets: [Data], hevc: Bool, nal: Int) -> CMFormatDescription? {
        let datas = sets.map { NSData(data: $0) }
        var ptrs: [UnsafePointer<UInt8>] = []
        var szs: [Int] = []
        for d in datas {
            guard let bytes = d.bytes.assumingMemoryBound(to: UInt8.self) as UnsafePointer<UInt8>? else { continue }
            ptrs.append(bytes)
            szs.append(d.length)
        }
        guard !ptrs.isEmpty else { return nil }
        var fmt: CMFormatDescription?
        let st: OSStatus
        if hevc {
            st = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: ptrs.count,
                parameterSetPointers: &ptrs,
                parameterSetSizes: &szs,
                nalUnitHeaderLength: Int32(nal),
                extensions: nil,
                formatDescriptionOut: &fmt
            )
        } else {
            st = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: ptrs.count,
                parameterSetPointers: &ptrs,
                parameterSetSizes: &szs,
                nalUnitHeaderLength: Int32(nal),
                formatDescriptionOut: &fmt
            )
        }
        return st == noErr ? fmt : nil
    }

    static func makeVideoFormat(track: MkvTrackInfo) throws -> (CMVideoFormatDescription, Int) {
        let cp = track.codecPrivate
        if track.codecID == "V_MPEG4/ISO/AVC" {
            guard cp.count >= 8 else { throw MkvError.unsupported("H.264 缺少参数集") }
            let nal = Int(byteAt(cp, 4) & 0x03) + 1
            var pos = 5
            let numSPS = Int(byteAt(cp, pos) & 0x1F)
            pos += 1
            var sets: [Data] = []
            for _ in 0..<numSPS {
                guard pos + 2 <= cp.count else { break }
                let len = Int(byteAt(cp, pos)) << 8 | Int(byteAt(cp, pos + 1))
                pos += 2
                guard len > 0, pos + len <= cp.count else { break }
                sets.append(cp.subdata(in: (cp.startIndex + pos)..<(cp.startIndex + pos + len)))
                pos += len
            }
            guard pos < cp.count else { throw MkvError.unsupported("H.264 参数集不完整") }
            let numPPS = Int(byteAt(cp, pos))
            pos += 1
            for _ in 0..<numPPS {
                guard pos + 2 <= cp.count else { break }
                let len = Int(byteAt(cp, pos)) << 8 | Int(byteAt(cp, pos + 1))
                pos += 2
                guard len > 0, pos + len <= cp.count else { break }
                sets.append(cp.subdata(in: (cp.startIndex + pos)..<(cp.startIndex + pos + len)))
                pos += len
            }
            guard sets.count >= 2 else { throw MkvError.unsupported("H.264 参数集缺失") }
            guard let f = makeFormat(parameterSets: sets, hevc: false, nal: nal) else {
                throw MkvError.unsupported("H.264 参数集创建失败")
            }
            return (f, nal)
        }
        if track.codecID == "V_MPEGH/ISO/HEVC" {
            guard cp.count >= 23 else { throw MkvError.unsupported("HEVC 缺少参数集") }
            let nal = Int(byteAt(cp, 21) & 0x03) + 1
            let numArrays = Int(byteAt(cp, 22))
            var pos = 23
            var vps: [Data] = []
            var sps: [Data] = []
            var pps: [Data] = []
            for _ in 0..<numArrays {
                guard pos + 3 <= cp.count else { break }
                let type = byteAt(cp, pos) & 0x3F
                pos += 1
                let cnt = Int(byteAt(cp, pos)) << 8 | Int(byteAt(cp, pos + 1))
                pos += 2
                for _ in 0..<cnt {
                    guard pos + 2 <= cp.count else { break }
                    let len = Int(byteAt(cp, pos)) << 8 | Int(byteAt(cp, pos + 1))
                    pos += 2
                    guard len > 0, pos + len <= cp.count else { break }
                    let nalData = cp.subdata(in: (cp.startIndex + pos)..<(cp.startIndex + pos + len))
                    pos += len
                    if type == 32 { vps.append(nalData) }
                    else if type == 33 { sps.append(nalData) }
                    else if type == 34 { pps.append(nalData) }
                }
            }
            guard !sps.isEmpty, !pps.isEmpty else { throw MkvError.unsupported("HEVC 参数集缺失") }
            let sets = vps + sps + pps
            guard let f = makeFormat(parameterSets: sets, hevc: true, nal: nal) else {
                throw MkvError.unsupported("HEVC 参数集创建失败")
            }
            return (f, nal)
        }
        throw MkvError.unsupported("视频编码 \(track.codecID) 暂不支持设备端解码")
    }

    static func makeAudioFormat(track: MkvTrackInfo) throws -> CMAudioFormatDescription {
        guard track.codecID.hasPrefix("A_AAC") else {
            throw MkvError.unsupported("音频编码 \(track.codecID) 暂不支持设备端解码")
        }
        let asc = track.codecPrivate
        var sampleRate = track.sampleRate > 0 ? track.sampleRate : 48000
        var channels = track.channels > 0 ? track.channels : 2
        if asc.count >= 2 {
            let b0 = byteAt(asc, 0)
            let b1 = byteAt(asc, 1)
            let idx = Int((b0 >> 3) & 0x1F)
            let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
            if idx < rates.count && track.sampleRate <= 0 { sampleRate = rates[idx] }
            let ch = Int(((b0 & 0x07) << 3) | ((b1 >> 5) & 0x07))
            if ch > 0 && track.channels <= 0 { channels = ch }
        }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(max(1, channels)),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var fmt: CMAudioFormatDescription?
        let st: OSStatus = asc.withUnsafeBytes { ptr -> OSStatus in
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: asc.count,
                magicCookie: ptr.baseAddress,
                extensions: nil,
                formatDescriptionOut: &fmt
            )
        }
        guard st == noErr, let f = fmt else { throw MkvError.unsupported("音频参数解析失败") }
        return f
    }
}

// MARK: - 播放引擎

final class MkvPlayerEngine {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let audioRenderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let queue = DispatchQueue(label: "pw.mkv.engine", qos: .userInitiated)
    private let playQueue = DispatchQueue(label: "pw.mkv.play", qos: .userInitiated)

    private var reader: MkvByteReader?
    private var index: MkvIndexInfo?
    private var videoTrack: MkvTrackInfo?
    private var audioTrack: MkvTrackInfo?
    private var videoFormat: CMVideoFormatDescription?
    private var audioFormat: CMAudioFormatDescription?

    private var generation = 0
    private var closed = false
    private var paused = false
    private var userRate: Float = 1.0
    private var durationSeconds: Double = 0
    private var currentClusterOffset: Int64 = 0
    private var lastPTS: Double = 0
    private var observedTime: Double = 0
    private var endedNotified = false
    /// 已入队的视频帧数（用于无画面看门狗：时间在走但没有帧输出时回退服务端）
    private(set) var framesEnqueued = 0
    /// 显示层是否真的在渲染（.rendering）
    var isRendering: Bool { displayLayer.status == .rendering }
    /// 已解析出的总时长（即使后续因编码不支持而回退 HLS，也能给出总时长）
    var duration: Double { durationSeconds }

    private var timer: DispatchSourceTimer?

    var onReady: ((Double) -> Void)?
    var onTime: ((Double) -> Void)?
    var onPlaying: ((Bool) -> Void)?
    var onEnded: (() -> Void)?
    var onError: ((String) -> Void)?

    init() {
        displayLayer.backgroundColor = UIColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
        synchronizer.addRenderer(displayLayer)
        synchronizer.addRenderer(audioRenderer)
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.2, repeating: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    deinit {
        timer?.cancel()
        generation += 1
        closed = true
        reader?.close()
    }

    // MARK: 对外控制（主线程调用）

    private func bumpGeneration() -> Int {
        generation += 1
        return generation
    }

    private func ui(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    /// 丢弃已入队/正在显示的旧帧并恢复图层（失败状态需 flushAndRemoveImage 才能重新渲染）
    private func purgeLayer() {
        displayLayer.flush()
        if displayLayer.status == .failed { displayLayer.flushAndRemoveImage() }
        audioRenderer.flush()
    }

    func prepare(url: URL, startAt: Double, autoplay: Bool, rate: Float) {
        // 主线程同步切代数并停掉旧画面/旧时钟，旧循环会立刻退出
        let myGen = bumpGeneration()
        endedNotified = false
        lastPTS = startAt
        observedTime = startAt
        ui {
            self.purgeLayer()
            self.synchronizer.setRate(0, time: CMTime(seconds: max(0, startAt), preferredTimescale: 600))
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.closed = false
            self.paused = !autoplay
            self.userRate = max(0.25, min(4, rate))
            self.endedNotified = false
            self.observedTime = startAt
            self.reader?.close()
            self.reader = nil
            guard self.generation == myGen else { return }
            do {
                let reader = MkvByteReader(url: url)
                self.reader = reader
                try reader.open()
                let idx = try self.parseIndex(reader)
                // 先记下总时长：即使后面因编码不支持而降级 HLS，进度条也能拿到总时长
                if idx.durationSeconds > 0 { self.durationSeconds = max(idx.durationSeconds, 0.1) }
                guard let v = idx.tracks.first(where: { $0.type == 1 }) else {
                    throw MkvError.unsupported("MKV 中没有视频轨道")
                }
                guard let a = idx.tracks.first(where: { $0.type == 2 }) else {
                    throw MkvError.unsupported("MKV 中没有音频轨道")
                }
                let vfmt = try MkvCodec.makeVideoFormat(track: v)
                let afmt = try MkvCodec.makeAudioFormat(track: a)
                guard self.generation == myGen else { return }
                self.index = idx
                self.videoTrack = v
                self.audioTrack = a
                self.videoFormat = vfmt.0
                self.audioFormat = afmt
                self.durationSeconds = max(idx.durationSeconds, 0.1)
                let target = min(max(0, startAt), max(0, self.durationSeconds - 1))
                self.lastPTS = target
                let startOff = try self.locateCluster(target, in: idx)
                self.currentClusterOffset = startOff
                self.observedTime = target
                DispatchQueue.main.async {
                    guard self.generation == myGen else { return }
                    self.purgeLayer()
                    self.synchronizer.setRate(0, time: CMTime(seconds: target, preferredTimescale: 600))
                    self.onReady?(self.durationSeconds)
                }
                self.startLoop(gen: myGen, startOffset: startOff, autoplay: autoplay, startTime: target)
            } catch {
                self.fail(myGen, error.localizedDescription)
            }
        }
    }

    func play() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.paused = false
            self.ui {
                guard !self.closed else { return }
                let t = self.synchronizer.currentTime()
                self.synchronizer.setRate(self.userRate, time: t)
                self.onPlaying?(true)
            }
        }
    }

    func pause() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.paused = true
            self.ui {
                let t = self.synchronizer.currentTime()
                self.synchronizer.setRate(0, time: t)
                self.onPlaying?(false)
            }
        }
    }

    func setRate(_ r: Float) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.userRate = max(0.25, min(4, r))
            if !self.paused {
                self.ui {
                    let t = self.synchronizer.currentTime()
                    self.synchronizer.setRate(self.userRate, time: t)
                }
            }
        }
    }

    /// 跳转：主线程立即把时钟与画面归位到目标时间（进度条秒回位），后台定位簇后从关键帧重新解码，
    /// 目标之前的帧只解码不显示（DoNotDisplay），避免闪回旧画面
    func seek(to seconds: Double) {
        let target = min(max(0, seconds), max(0, durationSeconds > 0 ? durationSeconds : seconds))
        let myGen = bumpGeneration()
        endedNotified = false
        lastPTS = target
        observedTime = target
        ui {
            self.purgeLayer()
            self.synchronizer.setRate(0, time: CMTime(seconds: target, preferredTimescale: 600))
            self.onTime?(target)
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let idx = self.index else { return }
            guard self.generation == myGen else { return }
            let off = (try? self.locateCluster(target, in: idx)) ?? idx.firstClusterOffset
            guard self.generation == myGen else { return }
            self.currentClusterOffset = off
            self.lastPTS = target
            self.observedTime = target
            self.startLoop(gen: myGen, startOffset: off, autoplay: !self.paused, startTime: target)
        }
    }

    func stop() {
        let myGen = bumpGeneration()
        ui {
            guard self.generation == myGen else { return }
            self.purgeLayer()
            self.synchronizer.setRate(0, time: .zero)
            self.onPlaying?(false)
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard self.generation == myGen else { return }
            self.closed = true
            self.reader?.close()
            self.reader = nil
        }
    }

    // MARK: 状态轮询

    private func tick() {
        guard !closed, durationSeconds > 0 else { return }
        let t = synchronizer.currentTime().seconds
        if t.isFinite {
            observedTime = t
            onTime?(max(0, t))
        }
        let playing = synchronizer.rate > 0
        if playing != lastPlayState {
            lastPlayState = playing
            onPlaying?(playing)
        }
    }
    private var lastPlayState = false

    private func fail(_ gen: Int, _ message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.generation == gen else { return }
            self.onError?(message)
        }
    }

    // MARK: 索引解析

    private func readHeader(_ r: MkvByteReader, at offset: Int64) throws -> MkvElemHeader {
        let d = try r.read(offset: offset, length: 32)
        guard d.count >= 2 else { throw MkvError.eof }
        let h = try MkvParse.parseHeader(d, 0)
        return MkvElemHeader(id: h.id, headerLen: h.len, size: h.size, dataOffset: offset + Int64(h.len))
    }

    private func parseIndex(_ r: MkvByteReader) throws -> MkvIndexInfo {
        // EBML 头
        let ebml = try readHeader(r, at: 0)
        guard ebml.id == 0x1A45DFA3, ebml.size >= 0 else { throw MkvError.io("不是有效的 MKV 文件") }
        let segOff = ebml.dataOffset + ebml.size
        // Segment
        let seg = try readHeader(r, at: segOff)
        guard seg.id == 0x18538067 else { throw MkvError.io("MKV 缺少 Segment") }
        var idx = MkvIndexInfo()
        idx.segmentStart = seg.dataOffset
        var segEnd = seg.size >= 0 ? seg.dataOffset + seg.size : r.totalLength
        if segEnd <= 0 || (r.totalLength > 0 && segEnd > r.totalLength) { segEnd = r.totalLength }
        idx.segmentEnd = segEnd

        var cursor = seg.dataOffset
        var cuesSeekPos: Int64?
        var cuesOffset: Int64?
        var firstCluster: Int64?
        var loops = 0
        while cursor < segEnd && loops < 2000 {
            loops += 1
            let h = try readHeader(r, at: cursor)
            if h.id == 0x1F43B675 {
                firstCluster = cursor
                break
            }
            if h.id == 0x1C53BB6B {
                cuesOffset = cursor
                break
            }
            guard h.size >= 0, h.size < 200 * 1024 * 1024 else {
                throw MkvError.io("MKV 结构异常（未知长度或超大元素）")
            }
            if h.id == 0x114D9B74 {
                // SeekHead
                let d = try r.read(offset: h.dataOffset, length: Int(h.size))
                for seek in MkvParse.children(d) where seek.id == 0x4DBB {
                    var sid: UInt64 = 0
                    var spos: Int64 = 0
                    for c in MkvParse.children(seek.payload) {
                        if c.id == 0x53AB { sid = beUInt(c.payload) }
                        if c.id == 0x53AC { spos = Int64(beUInt(c.payload)) }
                    }
                    if sid == 0x1C53BB6B && spos > 0 { cuesSeekPos = spos }
                }
            } else if h.id == 0x1549A966 {
                let d = try r.read(offset: h.dataOffset, length: Int(h.size))
                var scale: Int64 = 1_000_000
                var dur: Double = 0
                for c in MkvParse.children(d) {
                    if c.id == 0x2AD7B1 {
                        let v = beUInt(c.payload)
                        if v > 0 { scale = Int64(v) }
                    }
                    if c.id == 0x4489 { dur = beFloat(c.payload) }
                }
                idx.timecodeScale = scale
                idx.durationSeconds = dur > 0 ? dur * Double(scale) / 1e9 : 0
            } else if h.id == 0x1654AE6B {
                let d = try r.read(offset: h.dataOffset, length: Int(h.size))
                idx.tracks = MkvParse.parseTracks(d)
            }
            cursor = h.dataOffset + h.size
        }
        guard let first = firstCluster else {
            throw MkvError.unsupported("MKV 未找到视频数据块")
        }
        idx.firstClusterOffset = first

        // Cues（索引）
        var cOff = cuesOffset
        if cOff == nil, let rel = cuesSeekPos, rel > 0 { cOff = idx.segmentStart + rel }
        if let co = cOff, let ch = try? readHeader(r, at: co), ch.id == 0x1C53BB6B,
           ch.size > 0, ch.size < 64 * 1024 * 1024,
           let d = try? r.read(offset: ch.dataOffset, length: Int(ch.size)) {
            var cues: [(time: Double, offset: Int64)] = []
            for cp in MkvParse.children(d) where cp.id == 0xBB {
                var ctime: UInt64 = 0
                var cpos: Int64 = -1
                for c in MkvParse.children(cp.payload) {
                    if c.id == 0xB3 { ctime = beUInt(c.payload) }
                    if c.id == 0xB7 {
                        for tp in MkvParse.children(c.payload) where tp.id == 0xF1 {
                            cpos = Int64(beUInt(tp.payload))
                        }
                    }
                }
                if cpos >= 0 {
                    let sec = Double(ctime) * Double(idx.timecodeScale) / 1e9
                    cues.append((sec, idx.segmentStart + cpos))
                }
            }
            cues.sort { $0.time < $1.time }
            idx.cues = cues
            if idx.durationSeconds <= 0, let last = cues.last {
                idx.durationSeconds = last.time
            }
        }
        return idx
    }

    private func locateCluster(_ target: Double, in idx: MkvIndexInfo) throws -> Int64 {
        if target <= 0.4 { return idx.firstClusterOffset }
        if !idx.cues.isEmpty {
            var best = idx.cues[0].offset
            for c in idx.cues {
                if c.time <= target + 0.8 { best = c.offset } else { break }
            }
            if best >= idx.segmentStart && best < idx.segmentEnd { return best }
            return idx.firstClusterOffset
        }
        // 无 Cues：按簇头跳转扫描
        guard let r = reader else { return idx.firstClusterOffset }
        var off = idx.firstClusterOffset
        var best = off
        var n = 0
        while off < idx.segmentEnd && n < 5000 {
            n += 1
            guard let h = try? readHeader(r, at: off), h.id == 0x1F43B675, h.size > 8 else { break }
            if let head = try? r.read(offset: h.dataOffset, length: 32) {
                if let t = clusterTimecode(head) {
                    let sec = Double(t) * Double(idx.timecodeScale) / 1e9
                    if sec > target + 0.5 { break }
                    best = off
                }
            }
            off = h.dataOffset + h.size
        }
        return best
    }

    private func clusterTimecode(_ d: Data) -> UInt64? {
        guard let h = try? MkvParse.parseHeader(d, 0), h.id == 0xE7, h.size >= 0,
              h.len + Int(h.size) <= d.count else { return nil }
        let payload = d.subdata(in: (d.startIndex + h.len)..<(d.startIndex + h.len + Int(h.size)))
        return beUInt(payload)
    }

    // MARK: 播放循环（后台队列）

    private func startLoop(gen: Int, startOffset: Int64, autoplay: Bool, startTime: Double) {
        playQueue.async { [weak self] in
            guard let self = self else { return }
            self.runLoop(gen: gen, startCursor: startOffset, autoplay: autoplay, startTime: startTime)
        }
    }

    private func runLoop(gen: Int, startCursor: Int64, autoplay: Bool, startTime: Double) {
        guard let idx = index, let r = reader, let vTrack = videoTrack, let aTrack = audioTrack else { return }
        var firstBatchSent = false
        var endReached = false
        var cursor = startCursor
        var lastPtsLocal = startTime
        // 跳转/续播时：目标时间之前的帧只解码不显示（保证解码参考帧完整，同时不闪回旧画面）
        let hideBefore: Double = startTime > 0.5 ? startTime - 0.05 : -1.0

        while !closed && gen == generation {
            let clusterOff = cursor
            if clusterOff <= 0 || clusterOff >= idx.segmentEnd {
                endReached = true
                break
            }
            guard let h = try? readHeader(r, at: clusterOff) else {
                // 读失败：把错误交给 UI
                fail(gen, "读取视频数据失败")
                return
            }
            if h.id != 0x1F43B675 {
                // 到了 Cues/Tags 等尾部元素，说明簇已经读完
                endReached = true
                break
            }
            guard h.size > 0, h.size <= 128 * 1024 * 1024 else {
                fail(gen, "MKV 数据块大小异常")
                return
            }
            guard let clusterData = try? r.read(offset: h.dataOffset, length: Int(h.size)) else {
                fail(gen, "读取视频分片超时")
                return
            }
            cursor = h.dataOffset + h.size

            var clusterTC: UInt64 = 0
            for child in MkvParse.children(clusterData) {
                if child.id == 0xE7 {
                    clusterTC = beUInt(child.payload)
                    continue
                }
                var rawFrames: [MkvRawFrame] = []
                if child.id == 0xA3 {
                    rawFrames = MkvParse.parseBlock(child.payload, keyframeFlag: false)
                } else if child.id == 0xA0 {
                    let kids = MkvParse.children(child.payload)
                    let hasRef = kids.contains(where: { $0.id == 0xFB })
                    if let b = kids.first(where: { $0.id == 0xA1 }) {
                        rawFrames = MkvParse.parseBlock(b.payload, keyframeFlag: !hasRef)
                    }
                }
                for f in rawFrames {
                    if gen != generation || closed { return }
                    let ticks = Int64(bitPattern: clusterTC) + f.relTicks
                    let ptsNs = ticks * idx.timecodeScale
                    let pts = Double(ptsNs) / 1e9
                    if f.track == vTrack.number {
                        enqueueVideo(f.data, ptsNs: ptsNs, gen: gen, hide: hideBefore > 0 && pts < hideBefore)
                    } else if f.track == aTrack.number {
                        if hideBefore <= 0 || pts >= hideBefore - 0.5 {
                            enqueueAudio(f.data, ptsNs: ptsNs, gen: gen)
                        }
                    }
                    if pts > lastPtsLocal { lastPtsLocal = pts }
                    if gen == generation && pts > lastPTS { lastPTS = pts }
                }
            }

            // 首簇入队后，如果自动播放则起播（或保持暂停）
            if !firstBatchSent {
                firstBatchSent = true
                if autoplay {
                    let t = CMTime(seconds: max(0, startTime), preferredTimescale: 600)
                    DispatchQueue.main.async {
                        guard gen == self.generation, !self.paused else { return }
                        self.synchronizer.setRate(self.userRate, time: t)
                    }
                }
            }

            // 缓冲节流：最多领先当前时间 12 秒，避免一次性读完整部片
            var waitCount = 0
            while !closed && gen == generation && waitCount < 400 {
                let cur = observedTime
                if lastPtsLocal - cur < 12 { break }
                waitCount += 1
                usleep(150_000)
            }
        }

        if endReached && !closed && gen == generation && !endedNotified {
            endedNotified = true
            // 等播放队列消耗完剩余缓冲
            var waits = 0
            while !closed && gen == generation && observedTime < lastPtsLocal - 0.4 && waits < 600 {
                waits += 1
                usleep(150_000)
            }
            guard !closed, gen == generation else { return }
            DispatchQueue.main.async {
                self.onPlaying?(false)
                self.onEnded?()
            }
        }
    }

    // MARK: 样本入队

    private func enqueueVideo(_ data: Data, ptsNs: Int64, gen: Int, hide: Bool = false) {
        guard let fmt = videoFormat else { return }
        guard let sb = Self.makeVideoSample(data, ptsNs: ptsNs, format: fmt, hide: hide) else { return }
        ui {
            guard gen == self.generation, !self.closed else { return }
            self.displayLayer.enqueue(sb)
            self.framesEnqueued += 1
            if self.displayLayer.status == .failed {
                let msg = self.displayLayer.error?.localizedDescription ?? "视频解码失败"
                self.onError?(msg)
            }
        }
    }

    private func enqueueAudio(_ data: Data, ptsNs: Int64, gen: Int) {
        guard let fmt = audioFormat else { return }
        guard let sb = Self.makeAudioSample(data, ptsNs: ptsNs, format: fmt) else { return }
        ui {
            guard gen == self.generation, !self.closed else { return }
            self.audioRenderer.enqueue(sb)
        }
    }

    private static func makeVideoSample(_ data: Data, ptsNs: Int64, format: CMVideoFormatDescription, hide: Bool = false) -> CMSampleBuffer? {
        if data.isEmpty { return nil }
        var blockBuffer: CMBlockBuffer?
        let alloc = kCFAllocatorDefault
        let st1 = CMBlockBufferCreateWithMemoryBlock(
            allocator: alloc,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: alloc,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard st1 == kCMBlockBufferNoErr, let bb = blockBuffer else { return nil }
        let st2: OSStatus = data.withUnsafeBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard st2 == noErr else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: ptsNs, timescale: 1_000_000_000),
            decodeTimeStamp: .invalid
        )
        var size = data.count
        var sb: CMSampleBuffer?
        let st3 = CMSampleBufferCreateReady(
            allocator: alloc,
            dataBuffer: bb,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sb
        )
        guard st3 == noErr, let out = sb else { return nil }
        if hide, let attachments = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0, let raw = CFArrayGetValueAtIndex(attachments, 0) {
            // 只解码、不显示：用于跳转后目标时间之前的参考帧
            let dict = unsafeBitCast(raw, to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return out
    }

    private static func makeAudioSample(_ data: Data, ptsNs: Int64, format: CMAudioFormatDescription) -> CMSampleBuffer? {
        if data.isEmpty { return nil }
        var blockBuffer: CMBlockBuffer?
        let alloc = kCFAllocatorDefault
        let st1 = CMBlockBufferCreateWithMemoryBlock(
            allocator: alloc,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: alloc,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard st1 == kCMBlockBufferNoErr, let bb = blockBuffer else { return nil }
        let st2: OSStatus = data.withUnsafeBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard st2 == noErr else { return nil }
        var pkt = AudioStreamPacketDescription(
            mStartOffset: 0,
            mVariableFramesInPacket: 0,
            mDataByteSize: UInt32(data.count)
        )
        var sb: CMSampleBuffer?
        let st3 = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: alloc,
            dataBuffer: bb,
            formatDescription: format,
            sampleCount: 1,
            presentationTimeStamp: CMTime(value: ptsNs, timescale: 1_000_000_000),
            packetDescriptions: &pkt,
            sampleBufferOut: &sb
        )
        guard st3 == noErr else { return nil }
        return sb
    }
}
