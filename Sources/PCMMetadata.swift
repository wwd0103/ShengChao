import Foundation

/// WAV / AIFF 的内嵌标签读取。
///
/// 为什么不用 AVAsset：打开 WAV 要几十毫秒，而整库扫描里有大量 WAV；
/// 但这些 WAV 往往带着 ID3v2（文件尾部的 `id3 ` chunk）或 LIST/INFO 块，
/// 只读几 KB 元数据区就能拿到专辑/艺人/曲名/音轨/碟号/封面 —— 实测 < 1ms。
enum PCMMetadata {
    struct Tags {
        var title: String?
        var artist: String?
        var album: String?
        var track: Int?
        var disc: Int?
        var artwork: Data?
    }

    /// 读取一个 PCM 文件的内嵌标签；没有标签返回 nil
    static func read(url: URL) -> Tags? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 12), header.count == 12 else { return nil }
        let magic = String(data: header.prefix(4), encoding: .ascii) ?? ""
        let isAIFF = (magic == "FORM")
        guard magic == "RIFF" || isAIFF else { return nil }
        let bigEndian = isAIFF

        var tags = Tags()
        var found = false
        var visited = 0

        // 顺序遍历顶层 chunk：data/SSND 直接 seek 跳过（可能是几百 MB）
        while visited < 64 {
            visited += 1
            guard let h = try? handle.read(upToCount: 8), h.count == 8 else { break }
            let id = String(data: h.prefix(4), encoding: .ascii) ?? ""
            let size = readUInt32(h, at: 4, bigEndian: bigEndian)
            if size < 0 { break }

            if id == "id3 " || id == "ID3 " {
                if let body = try? handle.read(upToCount: min(size, 4 * 1024 * 1024)) {
                    if parseID3(body, into: &tags) { found = true }
                }
                break
            }
            if id == "LIST" {
                if let body = try? handle.read(upToCount: min(size, 1 * 1024 * 1024)) {
                    if parseINFO(body, into: &tags) { found = true }
                }
                // LIST 之后可能还有 id3 chunk，继续
                try? handle.seek(toOffset: handle.offsetInFile)
                continue
            }
            // data / SSND / fmt 等：整块跳过（含奇数长度补齐字节）
            let skip = UInt64(size + (size & 1))
            if let pos = try? handle.offsetInFile {
                var next = pos + skip
                // 防御：文件比声明的还短就直接结束
                if let end = try? handle.seekToEnd(), next > end {
                    next = end
                }
                try? handle.seek(toOffset: next)
            }
        }
        return found ? tags : nil
    }

    // MARK: - ID3v2

    private static func parseID3(_ data: Data, into tags: inout Tags) -> Bool {
        guard data.count > 10, data.prefix(3) == Data("ID3".utf8) else { return false }
        let major = Int(data[3])
        let flags = data[5]
        var start = 10
        // 扩展头
        if flags & 0x40 != 0, major >= 3, data.count >= 14 {
            let extSize = major >= 4
                ? synchsafe(data, from: 10)
                : readUInt32(data, at: 10, bigEndian: true)
            start += extSize + (major >= 4 ? 0 : 4)
        }
        var p = start
        var any = false
        let frameHeader = major >= 3 ? 10 : 6
        while p + frameHeader <= data.count {
            let idLen = major >= 3 ? 4 : 3
            guard let fid = String(data: data[p..<(p + idLen)], encoding: .ascii), !fid.isEmpty else { break }
            if fid.first == "\0" { break }
            var fsize: Int
            if major >= 4 {
                fsize = synchsafe(data, from: p + 4)
            } else if major == 3 {
                fsize = readUInt32(data, at: p + 4, bigEndian: true)
            } else {
                fsize = Int(data[p + 3]) << 16 | Int(data[p + 4]) << 8 | Int(data[p + 5])
            }
            guard fsize > 0, p + frameHeader + fsize <= data.count else { break }
            let body = data.subdata(in: (p + frameHeader)..<(p + frameHeader + fsize))

            switch fid {
            case "TIT2", "TT2": tags.title = decodeText(body) ?? tags.title
            case "TPE1", "TP1": tags.artist = decodeText(body) ?? tags.artist
            case "TALB", "TAL": tags.album = decodeText(body) ?? tags.album
            case "TRCK", "TRK": tags.track = firstNumber(decodeText(body))
            case "TPOS", "TPA": tags.disc = firstNumber(decodeText(body))
            case "APIC", "PIC":
                if tags.artwork == nil { tags.artwork = decodePicture(body, isV22: major < 3) }
            default: break
            }
            if fid.hasPrefix("T") || fid.hasPrefix("A") || fid.hasPrefix("P") { any = true }
            p += frameHeader + fsize
            // 帧之间可能有填充的 0
            while p < data.count, data[p] == 0 { p += 1 }
        }
        return any
    }

    /// LIST/INFO（RIFF 常见：INAM 标题 / IART 艺人 / IPRD 专辑 / ITRK 音轨）
    private static func parseINFO(_ data: Data, into tags: inout Tags) -> Bool {
        guard data.count >= 4, data.prefix(4) == Data("INFO".utf8) else { return false }
        var p = 4
        var any = false
        while p + 8 <= data.count {
            let id = String(data: data[p..<(p + 4)], encoding: .ascii) ?? ""
            let size = readUInt32(data, at: p + 4, bigEndian: false)
            guard size >= 0, p + 8 + size <= data.count else { break }
            let body = data.subdata(in: (p + 8)..<(p + 8 + size))
            let text = String(data: body, encoding: .utf8)
                ?? String(data: body, encoding: .isoLatin1)
            if let t = text?.trimmingCharacters(in: ["\0", " "]), !t.isEmpty {
                switch id {
                case "INAM": tags.title = tags.title ?? t
                case "IART": tags.artist = tags.artist ?? t
                case "IPRD", "IALB": tags.album = tags.album ?? t
                case "ITRK", "IPRT": tags.track = tags.track ?? firstNumber(t)
                default: break
                }
                any = true
            }
            p += 8 + size + (size & 1)
        }
        return any
    }

    // MARK: - 文本 / 图片解码

    private static func decodeText(_ body: Data) -> String? {
        guard let encoding = body.first else { return nil }
        let payload = body.dropFirst()
        guard !payload.isEmpty else { return nil }
        let text: String?
        switch encoding {
        case 0: text = String(data: payload, encoding: .isoLatin1)
        case 1: text = String(data: payload, encoding: .utf16)
        case 2: text = String(data: payload, encoding: .utf16BigEndian)
        case 3: text = String(data: payload, encoding: .utf8)
        default: text = String(data: payload, encoding: .isoLatin1)
        }
        let cleaned = text?
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned?.isEmpty ?? true) ? nil : cleaned
    }

    private static func decodePicture(_ body: Data, isV22: Bool) -> Data? {
        guard let encoding = body.first else { return nil }
        var p = 1
        // MIME（v2.2 是 3 字节图片格式）
        if isV22 {
            p += 3
        } else {
            guard let nul = body[p...].firstIndex(of: 0) else { return nil }
            p = nul + 1
        }
        p += 1 // picture type
        // 描述：按编码用 0x00 或 0x0000 结尾
        let wide = (encoding == 1 || encoding == 2)
        if wide {
            while p + 1 < body.count {
                if body[p] == 0 && body[p + 1] == 0 { p += 2; break }
                p += 2
            }
        } else {
            guard let nul = body[p...].firstIndex(of: 0) else { return nil }
            p = nul + 1
        }
        guard p < body.count else { return nil }
        return body.subdata(in: p..<body.count)
    }

    // MARK: - 工具

    private static func firstNumber(_ s: String?) -> Int? {
        guard let s, !s.isEmpty else { return nil }
        let digits = s.prefix { $0.isNumber }
        return Int(digits)
    }

    private static func synchsafe(_ data: Data, from index: Int) -> Int {
        guard index + 3 < data.count else { return 0 }
        return (Int(data[index] & 0x7F) << 21)
            | (Int(data[index + 1] & 0x7F) << 14)
            | (Int(data[index + 2] & 0x7F) << 7)
            | Int(data[index + 3] & 0x7F)
    }

    private static func readUInt32(_ data: Data, at index: Int, bigEndian: Bool) -> Int {
        guard index + 3 < data.count else { return 0 }
        let b0 = Int(data[index]), b1 = Int(data[index + 1])
        let b2 = Int(data[index + 2]), b3 = Int(data[index + 3])
        return bigEndian
            ? (b0 << 24 | b1 << 16 | b2 << 8 | b3)
            : (b3 << 24 | b2 << 16 | b1 << 8 | b0)
    }
}
