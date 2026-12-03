import Foundation

/// A user-typed file name pattern such as `yymmdd 0x.pdf`.
///
/// Tokens (case-sensitive): `yyyy` `yy` year, `mm` month, `dd` day, `HH` hour (24 h),
/// `nn` minutes, `ss` seconds, and a running number `0x` (2 digits; `00x` = 3 digits, ...).
/// Text between single quotes is literal (`'scan'`; `''` is a quote). Everything else is
/// literal. `.pdf` is appended when missing. The running number is the lowest one whose
/// file does not exist yet in the folder.
public struct FileNamePattern: Sendable, Equatable, Codable {
    public static let defaultPattern = "yymmdd 0x.pdf"

    public var text: String

    public init(_ text: String = FileNamePattern.defaultPattern) {
        self.text = text.trimmingCharacters(in: .whitespaces).isEmpty ? Self.defaultPattern : text
    }

    enum Part: Equatable {
        case literal(String)
        case year4, year2, month, day, hour, minute, second
        case number(width: Int)
    }

    static func parse(_ s: String) -> [Part] {
        let c = Array(s)
        var parts: [Part] = []
        var lit = ""
        func flush() { if !lit.isEmpty { parts.append(.literal(lit)); lit = "" } }
        func has(_ token: String, at i: Int) -> Bool {
            let t = Array(token)
            return i + t.count <= c.count && Array(c[i..<i + t.count]) == t
        }
        var i = 0
        while i < c.count {
            if c[i] == "'" {
                if i + 1 < c.count, c[i + 1] == "'" { lit.append("'"); i += 2; continue }
                i += 1
                while i < c.count, c[i] != "'" { lit.append(c[i]); i += 1 }
                i += 1
                continue
            }
            if c[i] == "0" {
                var z = i
                while z < c.count, c[z] == "0" { z += 1 }
                if z < c.count, c[z] == "x" {
                    flush(); parts.append(.number(width: z - i + 1)); i = z + 1; continue
                }
            }
            let tokens: [(String, Part)] = [
                ("yyyy", .year4), ("yy", .year2), ("mm", .month), ("dd", .day),
                ("HH", .hour), ("nn", .minute), ("ss", .second),
            ]
            if let (t, p) = tokens.first(where: { has($0.0, at: i) }) {
                flush(); parts.append(p); i += t.count; continue
            }
            lit.append(c[i]); i += 1
        }
        flush()
        return parts
    }

    public var hasRunningNumber: Bool {
        Self.parse(text).contains { if case .number = $0 { true } else { false } }
    }

    /// The file name for `date` and running number `number` (ignored without a number token).
    public func render(date: Date, number: Int, calendar: Calendar = .current) -> String {
        let d = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ v: Int?, _ w: Int) -> String { String(format: "%0\(w)d", v ?? 0) }
        var out = ""
        for p in Self.parse(text) {
            switch p {
            case .literal(let s): out += s
            case .year4: out += pad(d.year, 4)
            case .year2: out += pad((d.year ?? 0) % 100, 2)
            case .month: out += pad(d.month, 2)
            case .day: out += pad(d.day, 2)
            case .hour: out += pad(d.hour, 2)
            case .minute: out += pad(d.minute, 2)
            case .second: out += pad(d.second, 2)
            case .number(let w): out += pad(number, w)
            }
        }
        out = out.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if !out.lowercased().hasSuffix(".pdf") { out += ".pdf" }
        return out
    }

    /// Added before `.pdf` for a scan that stopped early (the scanner failed), see `ScanJob`.
    public static let interruptedMarker = " (interrupted)"

    private static func marked(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(
            url.deletingPathExtension().lastPathComponent + interruptedMarker + "." + url.pathExtension)
    }

    /// A name is taken by the file itself or by its interrupted twin, so a running number is never reused.
    private static func isTaken(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.path) || fm.fileExists(atPath: marked(url).path)
    }

    /// First free file in `directory`. Without a running number a clash gets ` 2`, ` 3`, ...
    /// With `interrupted` the name carries `interruptedMarker`; the number it uses is still reserved for later scans.
    public func nextAvailable(in directory: URL, date: Date = Date(), calendar: Calendar = .current, interrupted: Bool = false) -> URL {
        let free = nextFree(in: directory, date: date, calendar: calendar)
        return interrupted ? Self.marked(free) : free
    }

    private func nextFree(in directory: URL, date: Date, calendar: Calendar) -> URL {
        if hasRunningNumber {
            var n = 1
            while true {
                let url = directory.appendingPathComponent(render(date: date, number: n, calendar: calendar))
                if !Self.isTaken(url) { return url }
                n += 1
            }
        }
        let base = render(date: date, number: 1, calendar: calendar)
        var url = directory.appendingPathComponent(base)
        var n = 2
        while Self.isTaken(url) {
            let stem = (base as NSString).deletingPathExtension
            url = directory.appendingPathComponent("\(stem) \(n).pdf")
            n += 1
        }
        return url
    }
}
