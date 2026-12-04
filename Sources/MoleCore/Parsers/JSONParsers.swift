import Foundation

public enum MoleParseError: Error, LocalizedError, Sendable {
    case invalidJSON(String)
    case emptyOutput

    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail): return "JSON 解析失败：\(detail)"
        case .emptyOutput: return "命令未返回可解析的输出"
        }
    }
}

public enum StatusJSONParser {
    public static func parse(_ raw: String) throws -> StatusSnapshot {
        let data = try extractJSONData(from: raw, expectedPrefix: "{")
        do {
            return try JSONDecoder().decode(StatusSnapshot.self, from: data)
        } catch {
            throw MoleParseError.invalidJSON(error.localizedDescription)
        }
    }
}

public enum AnalyzeJSONParser {
    public static func parse(_ raw: String) throws -> AnalyzeSnapshot {
        let data = try extractJSONData(from: raw, expectedPrefix: "{")
        do {
            return try JSONDecoder().decode(AnalyzeSnapshot.self, from: data)
        } catch {
            throw MoleParseError.invalidJSON(error.localizedDescription)
        }
    }
}

public enum HistoryJSONParser {
    public static func parse(_ raw: String) throws -> HistorySnapshot {
        let data = try extractJSONData(from: raw, expectedPrefix: "{")
        do {
            return try JSONDecoder().decode(HistorySnapshot.self, from: data)
        } catch {
            throw MoleParseError.invalidJSON(error.localizedDescription)
        }
    }
}

public enum UninstallListJSONParser {
    public static func parse(_ raw: String) throws -> [UninstallAppItem] {
        let data = try extractJSONData(from: raw, expectedPrefix: "[")
        do {
            return try JSONDecoder().decode([UninstallAppItem].self, from: data)
        } catch {
            throw MoleParseError.invalidJSON(error.localizedDescription)
        }
    }
}

/// Extracts the JSON payload even if Mole prefixed warning/spinner lines before the JSON object/array.
private func extractJSONData(from raw: String, expectedPrefix: Character) throws -> Data {
    let cleaned = ANSIStripper.clean(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else {
        throw MoleParseError.emptyOutput
    }
    let closing: Character = expectedPrefix == "[" ? "]" : "}"
    guard let startIdx = cleaned.firstIndex(of: expectedPrefix),
          let endIdx = cleaned.lastIndex(of: closing),
          startIdx <= endIdx
    else {
        throw MoleParseError.invalidJSON("未找到有效的 JSON 边界")
    }
    let slice = String(cleaned[startIdx...endIdx])
    guard let data = slice.data(using: .utf8) else {
        throw MoleParseError.invalidJSON("UTF-8 编码转换失败")
    }
    return data
}
