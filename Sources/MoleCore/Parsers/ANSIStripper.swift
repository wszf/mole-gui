import Foundation

public enum ANSIStripper {
    /// Removes ANSI CSI/OSC escape sequences and collapses carriage-return spinner overwrites.
    public static func clean(_ input: String) -> String {
        // Strip OSC sequences (\e]...\a or \e]...\e\\)
        var text = input.replacingOccurrences(
            of: #"\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)"#,
            with: "",
            options: .regularExpression
        )
        // Strip CSI sequences (\e[...letter) and single-char escapes
        text = text.replacingOccurrences(
            of: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"\x1B[()][A-Za-z0-9]"#,
            with: "",
            options: .regularExpression
        )
        // Normalize CRLF to LF first
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        // For lines containing bare \r (spinners), keep the last non-empty segment per line
        let rawLines = text.components(separatedBy: "\n")
        let resolvedLines = rawLines.map { line -> String in
            guard line.contains("\r") else { return line }
            let parts = line.components(separatedBy: "\r")
            return parts.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        }
        return resolvedLines.joined(separator: "\n")
    }
}

public enum ByteSizeParser {
    /// Parses Mole human-readable sizes like "314.3MB", "1.11GB", "766KB", "22.37 GB", "0B", "1.50GB+"
    /// into decimal bytes (consistent with macOS Finder / DESIGN.md).
    public static func parseBytes(_ raw: String) -> Int64? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "+", with: "")
            .replacingOccurrences(of: ",", with: "")
        guard !trimmed.isEmpty, trimmed != "--", !trimmed.hasPrefix("N/A") else {
            return nil
        }
        let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB|B|TiB|GiB|MiB|KiB)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, options: [], range: nsRange),
              let numRange = Range(match.range(at: 1), in: trimmed),
              let unitRange = Range(match.range(at: 2), in: trimmed),
              let value = Double(trimmed[numRange])
        else {
            return nil
        }
        let unit = trimmed[unitRange].uppercased()
        let multiplier: Double
        switch unit {
        case "TB", "TIB": multiplier = 1_000_000_000_000
        case "GB", "GIB": multiplier = 1_000_000_000
        case "MB", "MIB": multiplier = 1_000_000
        case "KB", "KIB": multiplier = 1_000
        case "B": multiplier = 1
        default: return nil
        }
        return Int64((value * multiplier).rounded())
    }

    /// Formats bytes using decimal units (1000-based GB/MB/KB), matching Finder & DESIGN.md.
    public static func formatDecimal(_ bytes: Int64, includePlus: Bool = false) -> String {
        let suffix = includePlus ? "+" : ""
        let absBytes = Double(max(0, bytes))
        if absBytes >= 1_000_000_000_000 {
            return String(format: "%.2f TB%@", absBytes / 1_000_000_000_000, suffix)
        } else if absBytes >= 1_000_000_000 {
            let gb = absBytes / 1_000_000_000
            if gb >= 100 {
                return String(format: "%.0f GB%@", gb, suffix)
            } else if gb >= 10 {
                return String(format: "%.1f GB%@", gb, suffix)
            } else {
                return String(format: "%.2f GB%@", gb, suffix)
            }
        } else if absBytes >= 1_000_000 {
            let mb = absBytes / 1_000_000
            if mb >= 100 {
                return String(format: "%.0f MB%@", mb, suffix)
            }
            return String(format: "%.1f MB%@", mb, suffix)
        } else if absBytes >= 1_000 {
            return String(format: "%.0f KB%@", absBytes / 1_000, suffix)
        } else {
            return "\(max(0, bytes)) B\(suffix)"
        }
    }

    /// Split numeric part and unit for big hero display (e.g. ("18.4", "GB")).
    public static func splitHeroComponents(_ bytes: Int64) -> (value: String, unit: String) {
        let absBytes = Double(max(0, bytes))
        if absBytes >= 1_000_000_000_000 {
            return (String(format: "%.2f", absBytes / 1_000_000_000_000), "TB")
        } else if absBytes >= 1_000_000_000 {
            let gb = absBytes / 1_000_000_000
            let fmt = gb >= 100 ? "%.0f" : "%.1f"
            return (String(format: fmt, gb), "GB")
        } else if absBytes >= 1_000_000 {
            return (String(format: "%.1f", absBytes / 1_000_000), "MB")
        } else if absBytes >= 1_000 {
            return (String(format: "%.0f", absBytes / 1_000), "KB")
        } else {
            return ("\(max(0, bytes))", "B")
        }
    }
}
