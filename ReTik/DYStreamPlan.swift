import Foundation





enum DYStreamPlan {

    static let reviveAfterBackground: TimeInterval = 2


    static let lookaheadWiFi: Double = 30
    static let lookaheadCellular: Double = 18

    static let headSecondsWiFi: Double = 6
    static let headSecondsCellular: Double = 4

    static let jumpWindowSeconds: Double = 8

    static let probeBytes: Int64 = 512 * 1024

    static let chunkBytes: Int64 = 1 * 1024 * 1024

    static let jumpSlack: Int64 = 512 * 1024


    static let minFetchBytes: Int64 = 512 * 1024


    static let minimumMediaBytes: Int64 = 768 * 1024


    static let minimumHeadBytes: Int64 = 384 * 1024




    static func insert(_ r: Range<Int64>, into ranges: [Range<Int64>]) -> [Range<Int64>] {
        guard !r.isEmpty else { return ranges }
        var out: [Range<Int64>] = []
        var cur = r
        for x in ranges {
            if x.upperBound < cur.lowerBound || x.lowerBound > cur.upperBound {
                out.append(x)
            } else {
                cur = min(x.lowerBound, cur.lowerBound)..<max(x.upperBound, cur.upperBound)
            }
        }
        out.append(cur)
        return out.sorted { $0.lowerBound < $1.lowerBound }
    }


    static func contiguous(from offset: Int64, in ranges: [Range<Int64>]) -> Int64 {
        for r in ranges where r.contains(offset) { return r.upperBound - offset }
        return 0
    }


    static func nextCachedStart(after offset: Int64, in ranges: [Range<Int64>]) -> Int64? {
        ranges.first { $0.lowerBound > offset }?.lowerBound
    }

    static func covered(_ ranges: [Range<Int64>]) -> Int64 {
        ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    static func isComplete(_ ranges: [Range<Int64>], total: Int64) -> Bool {
        total > 0 && ranges.count == 1 && ranges[0].lowerBound == 0 && ranges[0].upperBound >= total
    }



    struct Shape: Equatable {
        var total: Int64

        var mediaStart: Int64
        var duration: Double

        var bytesPerSecond: Double {
            let d = duration > 0.5 ? duration : 60
            return Double(max(total - mediaStart, 1)) / d
        }

        func offset(at seconds: Double) -> Int64 {
            let t = max(0, seconds)
            return min(total, mediaStart + Int64(bytesPerSecond * t))
        }
    }


    static func horizon(shape: Shape, playhead: Double?, current: Bool, cellular: Bool) -> Int64 {
        let head = cellular ? headSecondsCellular : headSecondsWiFi
        let ahead = cellular ? lookaheadCellular : lookaheadWiFi
        let seconds = current ? max(head, (playhead ?? 0) + ahead) : head
        let byTime = shape.offset(at: seconds)
        return min(shape.total, max(byTime, shape.mediaStart + max(minimumHeadBytes, minimumMediaBytes)))
    }


    static func jumpWindow(from start: Int64, shape: Shape) -> Range<Int64> {
        let bytes = max(Int64(shape.bytesPerSecond * jumpWindowSeconds), 1024 * 1024)
        return start..<min(shape.total, start + bytes)
    }


    static func allowedEnd(for offset: Int64, horizon: Int64, windows: [Range<Int64>]) -> Int64 {
        var end = horizon
        for w in windows where w.lowerBound <= offset && offset < w.upperBound { end = max(end, w.upperBound) }
        return end
    }


    static func contentRange(_ header: String?, requested: Range<Int64>) -> (range: Range<Int64>, total: Int64)? {
        guard requested.lowerBound >= 0, !requested.isEmpty, let header else { return nil }
        let fields = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard fields.count == 2, fields[0].lowercased() == "bytes" else { return nil }
        let values = fields[1].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard values.count == 2, let total = Int64(values[1]), total > 0 else { return nil }
        let bounds = values[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard bounds.count == 2,
              [bounds[0], bounds[1], values[1]].allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }),
              let lower = Int64(bounds[0]), let inclusiveUpper = Int64(bounds[1]),
              lower == requested.lowerBound, lower <= inclusiveUpper, inclusiveUpper < total,
              inclusiveUpper < Int64.max, inclusiveUpper + 1 <= requested.upperBound else { return nil }
        return (lower..<(inclusiveUpper + 1), total)
    }

    static func additionalBytes(_ range: Range<Int64>, cached: [Range<Int64>]) -> Int64 {
        var missing = range.upperBound - range.lowerBound
        for r in cached {
            let start = max(range.lowerBound, r.lowerBound)
            let end = min(range.upperBound, r.upperBound)
            if end > start { missing -= end - start }
        }
        return max(0, missing)
    }

    static func fitsCache(_ range: Range<Int64>, cached: [Range<Int64>], entryLimit: Int64,
                          diskBytes: Int64, diskLimit: Int64) -> Bool {
        guard range.lowerBound >= 0, !range.isEmpty, diskBytes >= 0, diskBytes <= diskLimit else { return false }
        let have = covered(cached), extra = additionalBytes(range, cached: cached)
        guard have <= entryLimit, extra <= entryLimit - have else { return false }
        guard extra <= Int64.max - 8192 else { return false }
        let growth = extra == 0 ? 0 : extra + 8192
        return growth <= diskLimit - diskBytes
    }

    static func nextFetch(need: Int64, ranges: [Range<Int64>], total: Int64?, allowed: Int64) -> Range<Int64>? {
        guard let total else { return need == 0 ? 0..<probeBytes : nil }
        var start = need

        start += contiguous(from: start, in: ranges)
        guard start < total, start < allowed else { return nil }
        var end = min(total, allowed, start + chunkBytes)
        let next = nextCachedStart(after: start, in: ranges)
        if let next { end = min(end, next) }
        guard end > start else { return nil }

        let hitsBoundary = end == total || end == next
        if end - start < minFetchBytes, !hitsBoundary, end == allowed { return nil }
        return start..<end
    }






    static func mediaStart(total: Int64, read: (Int64, Int) -> Data?) -> Int64? {
        var offset: Int64 = 0
        for _ in 0..<16 {
            guard total >= 8, offset <= total - 8, let h = read(offset, Int(min(16, total - offset))), h.count >= 8 else { return nil }
            var size = Int64(h.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
            let type = String(decoding: h[h.startIndex + 4..<h.startIndex + 8], as: UTF8.self)
            var header: Int64 = 8
            if size == 1 {
                guard h.count >= 16 else { return nil }
                let extended = h[h.startIndex + 8..<h.startIndex + 16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard extended <= UInt64(Int64.max) else { return nil }
                size = Int64(extended)
                header = 16
            } else if size == 0 {
                size = total - offset
            }
            guard size >= header, size <= total - offset else { return nil }
            if type == "moov" { return offset + size }
            if type == "mdat" { return offset + header }
            offset += size
        }
        return nil
    }
}

struct DYResponseBodyBudget {
    let maximum: Int64
    let expected: Int64?
    private(set) var received: Int64 = 0

    init(maximum: Int64, expected: Int64? = nil) throws {
        guard maximum > 0, expected.map({ $0 >= 0 && $0 <= maximum }) ?? true else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        self.maximum = maximum
        self.expected = expected
    }

    mutating func accept(_ count: Int) throws {
        guard count >= 0, Int64(count) <= maximum - received,
              expected.map({ Int64(count) <= $0 - received }) ?? true else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        received += Int64(count)
    }

    func finish() throws {
        guard expected.map({ received == $0 }) ?? true else { throw URLError(.badServerResponse) }
    }
}
