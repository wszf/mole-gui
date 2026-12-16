import Foundation

// MARK: - Incremental Clean Text Parser (O(N) Streaming, Off-MainActor Friendly)

/// Line-buffered incremental parser for `mo clean` / `mo clean --dry-run` streaming output.
/// Processes only newly arrived lines in O(chunk.count) instead of reparsing the entire log per chunk.
public struct IncrementalCleanTextParser: Sendable {
    private var lineBuffer: String = ""
    private var completedSections: [CleanSection] = []
    private var currentSectionTitle: String?
    private var currentItems: [CleanCategoryItem] = []
    private var currentNothingToClean = false
    private var notes: [String] = []
    private var freeSpaceText: String?
    private var whitelistSummary: String?
    private var summaryPotentialBytes: Int64?
    private var summaryHasUnmeasured = false

    // Debug metadata tracking
    private var activeDebugCategory: String?
    private var riskByCategory: [String: (RiskLevel, String)] = [:]
    private var keptNotesByCategory: [String: [String]] = [:]

    // Incremental execution progress tracking
    private var localizedCurrentSection: String?
    private var latestLine: String = ""
    private var recentLines: [String] = []
    private var completedCheckCategories: Int = 0
    private var measuredItemBytesSum: Int64 = 0
    private var parsedCategoryCount: Int = 0
    private var accumulatedCleanLog: String = ""

    public init() {}

    public mutating func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        let cleaned = ANSIStripper.clean(chunk)
        accumulatedCleanLog += cleaned
        lineBuffer += cleaned

        var startIdx = lineBuffer.startIndex
        while let newlineIdx = lineBuffer[startIdx...].firstIndex(of: "\n") {
            let line = String(lineBuffer[startIdx..<newlineIdx])
            processLine(line)
            startIdx = lineBuffer.index(after: newlineIdx)
        }
        if startIdx > lineBuffer.startIndex {
            lineBuffer = String(lineBuffer[startIdx...])
        }
    }

    public mutating func finish() {
        if !lineBuffer.isEmpty {
            let remaining = lineBuffer
            lineBuffer = ""
            processLine(remaining)
        }
    }

    public var cleanedLog: String {
        accumulatedCleanLog
    }

    public func currentPreviewReport() -> CleanPreviewReport {
        var allSections = completedSections
        if let title = currentSectionTitle {
            allSections.append(
                CleanSection(
                    title: title,
                    items: currentItems,
                    nothingToClean: currentNothingToClean && currentItems.isEmpty
                )
            )
        }
        return CleanPreviewReport(
            sections: allSections,
            notes: notes,
            freeSpaceText: freeSpaceText,
            whitelistSummary: whitelistSummary,
            summaryPotentialBytes: summaryPotentialBytes,
            summaryHasUnmeasured: summaryHasUnmeasured,
            rawLog: accumulatedCleanLog
        )
    }

    public func currentExecutionProgress(
        estimatedTotalBytes: Int64 = 0,
        estimatedTotalCategories: Int = 0,
        elapsed: TimeInterval = 0,
        isHeartbeat: Bool = false
    ) -> CleanExecutionProgress {
        let completedCount = max(completedCheckCategories, parsedCategoryCount)
        let freedBytes = summaryPotentialBytes ?? measuredItemBytesSum
        return CleanExecutionProgress(
            completed: completedCount,
            total: max(0, estimatedTotalCategories),
            processedBytes: freedBytes,
            totalBytes: max(0, estimatedTotalBytes),
            currentPath: latestLine.isEmpty ? "正在等待 Mole 输出…" : latestLine,
            currentDisplayName: localizedCurrentSection ?? "用户级清理（mo clean）",
            currentItemBytes: nil,
            currentSection: localizedCurrentSection,
            phaseLabel: "正在执行用户级清理（永久删除）",
            elapsed: elapsed,
            currentItemStartedAt: nil,
            isHeartbeat: isHeartbeat,
            isIndeterminate: true,
            recentCompletedPaths: recentLines
        )
    }

    private mutating func flushSection() {
        if let title = currentSectionTitle {
            completedSections.append(
                CleanSection(
                    title: title,
                    items: currentItems,
                    nothingToClean: currentNothingToClean && currentItems.isEmpty
                )
            )
        }
        currentSectionTitle = nil
        currentItems = []
        currentNothingToClean = false
    }

    private mutating func processLine(_ rawLine: String) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return }

        // Execution live-line tracking
        if !trimmed.hasPrefix("$ ") {
            if trimmed.hasPrefix("➤ ") {
                let rawSec = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                localizedCurrentSection = MoleMessageLocalizer.localizeSectionTitle(rawSec)
                latestLine = "分节：\(localizedCurrentSection ?? rawSec)"
            } else if trimmed.hasPrefix("✓ ") {
                let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !body.localizedCaseInsensitiveContains("Nothing to clean") {
                    completedCheckCategories += 1
                    recentLines.append(body)
                    if recentLines.count > 6 { recentLines.removeFirst() }
                }
                latestLine = body
            } else if !trimmed.hasPrefix("[DEBUG]") && !trimmed.hasPrefix("====") {
                latestLine = trimmed
            }
        }

        // Header / notes
        if trimmed.hasPrefix("◎ ") {
            notes.append(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            return
        }
        if trimmed.hasPrefix("⚙ ") {
            let body = String(trimmed.dropFirst(2))
            if let range = body.range(of: "Free space:") {
                freeSpaceText = body[range.upperBound...].trimmingCharacters(in: .whitespaces)
            } else if body.localizedCaseInsensitiveContains("Whitelist:") {
                whitelistSummary = body.trimmingCharacters(in: .whitespaces)
            }
            return
        }

        // Debug metadata lines
        if trimmed.hasPrefix("[DEBUG]") {
            let debugBody = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            if debugBody.hasPrefix("=== ") && debugBody.hasSuffix(" ===") {
                let cat = String(debugBody.dropFirst(4).dropLast(4)).trimmingCharacters(in: .whitespaces)
                activeDebugCategory = cat
            } else if debugBody.hasPrefix("Risk Level:"), let cat = activeDebugCategory {
                let rest = String(debugBody.dropFirst("Risk Level:".count)).trimmingCharacters(in: .whitespaces)
                riskByCategory[cat] = (RiskLevel.fromMoleDebug(rest), rest)
            } else if (debugBody.contains("keep:") || debugBody.contains("kept ") || debugBody.contains("Keeping ")),
                      let cat = activeDebugCategory {
                var arr = keptNotesByCategory[cat, default: []]
                if arr.count < 8 {
                    arr.append(debugBody)
                    keptNotesByCategory[cat] = arr
                }
            }
            return
        }

        // Section header: `➤ User essentials`
        if trimmed.hasPrefix("➤ ") {
            flushSection()
            currentSectionTitle = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return
        }

        // Summary lines
        if trimmed.hasPrefix("Potential space:") {
            let rest = String(trimmed.dropFirst("Potential space:".count)).trimmingCharacters(in: .whitespaces)
            if rest.contains("+") { summaryHasUnmeasured = true }
            summaryPotentialBytes = ByteSizeParser.parseBytes(rest)
            return
        }

        // Nothing to clean inside section
        if trimmed.hasPrefix("✓ Nothing to clean") || trimmed == "Nothing to clean" {
            currentNothingToClean = true
            return
        }

        // Category item line
        if trimmed.hasPrefix("○ ") || trimmed.hasPrefix("✓ ") {
            let content = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if content.localizedCaseInsensitiveContains("Nothing to clean") {
                currentNothingToClean = true
                return
            }
            if let parsed = CleanDryRunTextParser.parseCleanItemLine(
                content,
                section: currentSectionTitle ?? "其他",
                riskInfo: riskByCategory,
                keptNotes: keptNotesByCategory
            ) {
                if currentSectionTitle == nil {
                    currentSectionTitle = "清理项目"
                }
                currentItems.append(parsed)
                parsedCategoryCount += 1
                if let b = parsed.sizeBytes {
                    measuredItemBytesSum += b
                }
            }
        }
    }
}

/// Thread-safe actor wrapper around `IncrementalCleanTextParser` for off-MainActor streaming parsing.
public actor IncrementalCleanTextStreamProcessor {
    private var parser = IncrementalCleanTextParser()

    public init() {}

    public func append(_ chunk: String) {
        parser.append(chunk)
    }

    public func finish() {
        parser.finish()
    }

    public func previewReport() -> CleanPreviewReport {
        parser.currentPreviewReport()
    }

    public func executionProgress(
        estimatedTotalBytes: Int64 = 0,
        estimatedTotalCategories: Int = 0,
        elapsed: TimeInterval = 0,
        isHeartbeat: Bool = false
    ) -> CleanExecutionProgress {
        parser.currentExecutionProgress(
            estimatedTotalBytes: estimatedTotalBytes,
            estimatedTotalCategories: estimatedTotalCategories,
            elapsed: elapsed,
            isHeartbeat: isHeartbeat
        )
    }

    public func cleanedLog() -> String {
        parser.cleanedLog
    }
}

/// Lock-protected `Sendable` wrapper around `IncrementalCleanTextParser` for strictly ordered
/// synchronous off-MainActor pipe callbacks without sending non-`Sendable` `AsyncStream` values
/// across Swift 6.0 isolation boundaries.
public final class LockedIncrementalCleanTextParser: @unchecked Sendable {
    private let lock = NSLock()
    private var parser = IncrementalCleanTextParser()
    private var pendingRawLog = ""

    public init() {}

    public func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        parser.append(chunk)
        pendingRawLog += chunk
        lock.unlock()
    }

    public func finish() {
        lock.lock()
        parser.finish()
        lock.unlock()
    }

    public func drainPendingRawLog() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard !pendingRawLog.isEmpty else { return "" }
        let drained = pendingRawLog
        pendingRawLog = ""
        return drained
    }

    public func previewReport() -> CleanPreviewReport {
        lock.lock()
        defer { lock.unlock() }
        return parser.currentPreviewReport()
    }

    public func executionProgress(
        estimatedTotalBytes: Int64 = 0,
        estimatedTotalCategories: Int = 0,
        elapsed: TimeInterval = 0,
        isHeartbeat: Bool = false
    ) -> CleanExecutionProgress {
        lock.lock()
        defer { lock.unlock() }
        return parser.currentExecutionProgress(
            estimatedTotalBytes: estimatedTotalBytes,
            estimatedTotalCategories: estimatedTotalCategories,
            elapsed: elapsed,
            isHeartbeat: isHeartbeat
        )
    }

    public func cleanedLog() -> String {
        lock.lock()
        defer { lock.unlock() }
        return parser.cleanedLog
    }
}

// MARK: - Clean Dry-Run & Execution Text Parser

public enum CleanDryRunTextParser {
    public static func parse(_ raw: String) -> CleanPreviewReport {
        var incremental = IncrementalCleanTextParser()
        incremental.append(raw)
        incremental.finish()
        return incremental.currentPreviewReport()
    }

    fileprivate static func parseCleanItemLine(
        _ content: String,
        section: String,
        riskInfo: [String: (RiskLevel, String)],
        keptNotes: [String: [String]]
    ) -> CleanCategoryItem? {
        // Expect separator `·` (or fallback ` - `)
        let parts = content.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return nil }

        let name = parts[0]
        let meta = parts.dropFirst().joined(separator: " · ")

        let inferredRisk = riskInfo[name] ?? inferRisk(section: section, name: name)
        let kept = keptNotes[name] ?? []

        if meta.localizedCaseInsensitiveContains("would clean") {
            return CleanCategoryItem(
                section: section,
                name: name,
                itemCount: nil,
                sizeBytes: nil,
                sizeText: "将按命令清理",
                wouldCleanOnly: true,
                riskLevel: inferredRisk.0,
                riskDetail: inferredRisk.1,
                keptNotes: kept
            )
        }

        // Remove trailing ` dry` marker if present
        var metaClean = meta
        if metaClean.hasSuffix(" dry") {
            metaClean = String(metaClean.dropLast(4)).trimmingCharacters(in: .whitespaces)
        }

        var itemCount: Int?
        var sizeText = metaClean
        var sizeBytes: Int64?

        // Pattern: `50 items, 314.3MB` or `1 item, 12KB` or `766KB`
        if let countMatch = metaClean.range(of: #"([0-9]+)\s+items?"#, options: .regularExpression) {
            let digits = metaClean[countMatch].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            itemCount = Int(digits)
        }

        let commaParts = metaClean.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if let lastPart = commaParts.last, let parsedBytes = ByteSizeParser.parseBytes(lastPart) {
            sizeBytes = parsedBytes
            sizeText = ByteSizeParser.formatDecimal(parsedBytes)
        } else if let parsedBytes = ByteSizeParser.parseBytes(metaClean) {
            sizeBytes = parsedBytes
            sizeText = ByteSizeParser.formatDecimal(parsedBytes)
        }

        return CleanCategoryItem(
            section: section,
            name: name,
            itemCount: itemCount,
            sizeBytes: sizeBytes,
            sizeText: sizeText,
            wouldCleanOnly: false,
            riskLevel: inferredRisk.0,
            riskDetail: inferredRisk.1,
            keptNotes: kept
        )
    }

    private static func inferRisk(section: String, name: String) -> (RiskLevel, String) {
        let lower = "\(section) \(name)".lowercased()
        if lower.contains("system") || lower.contains("help") || lower.contains("crash") {
            return (.review, "系统或诊断数据")
        }
        if lower.contains("download") || lower.contains("backup") || lower.contains("archive") {
            return (.caution, "可能包含重要历史文件")
        }
        return (.safe, "缓存或日志文件，可自动重建")
    }

    /// Parses incremental live execution output of `mo clean` into a `CleanExecutionProgress` snapshot.
    /// Does not invent fake percentages; marks `isIndeterminate: true` while reporting real parsed
    /// section names, completed categories/items, running freed bytes, and recent lines.
    public static func parseLiveExecutionProgress(
        _ raw: String,
        estimatedTotalBytes: Int64 = 0,
        estimatedTotalCategories: Int = 0,
        elapsed: TimeInterval = 0,
        isHeartbeat: Bool = false
    ) -> CleanExecutionProgress {
        var incremental = IncrementalCleanTextParser()
        incremental.append(raw)
        incremental.finish()
        return incremental.currentExecutionProgress(
            estimatedTotalBytes: estimatedTotalBytes,
            estimatedTotalCategories: estimatedTotalCategories,
            elapsed: elapsed,
            isHeartbeat: isHeartbeat
        )
    }

    /// Parses the output of a real `mo clean` execution to extract freed space & before/after free space.
    public static func parseExecutionResult(
        _ raw: String,
        freeSpaceBefore: Int64? = nil,
        wasCancelled: Bool = false
    ) -> CleanExecutionResult {
        let cleaned = ANSIStripper.clean(raw)
        let lines = cleaned.components(separatedBy: "\n")

        var removedBytes: Int64 = 0
        var removedText = "0 B"
        var itemsRemoved: Int?
        var freeAfterBytes: Int64?
        var freeAfterText: String?
        var failures: [String] = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Removed:") || trimmed.hasPrefix("Space freed:") {
                let valuePart = trimmed.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                if let parsed = ByteSizeParser.parseBytes(valuePart) {
                    removedBytes = parsed
                    removedText = ByteSizeParser.formatDecimal(parsed, includePlus: valuePart.contains("+"))
                } else {
                    removedText = valuePart
                }
                if let match = valuePart.range(of: #"([0-9]+)\s+items?"#, options: .regularExpression) {
                    let digits = valuePart[match].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
                    itemsRemoved = Int(digits)
                }
            } else if trimmed.hasPrefix("Free space:") {
                let valuePart = String(trimmed.dropFirst("Free space:".count)).trimmingCharacters(in: .whitespaces)
                freeAfterText = valuePart
                freeAfterBytes = ByteSizeParser.parseBytes(valuePart)
            } else if trimmed.hasPrefix("✗ ") || trimmed.hasPrefix("× ") || trimmed.localizedCaseInsensitiveContains("failed to remove") || trimmed.localizedCaseInsensitiveContains("permission denied") {
                failures.append(trimmed)
            }
        }

        // Fallback: sum individual ✓ lines if summary wasn't found
        if removedBytes == 0 {
            let preview = parse(cleaned)
            if preview.measuredTotalBytes > 0 {
                removedBytes = preview.measuredTotalBytes
                removedText = ByteSizeParser.formatDecimal(removedBytes)
            }
            if itemsRemoved == nil && preview.totalItemCount > 0 {
                itemsRemoved = preview.totalItemCount
            }
        }

        return CleanExecutionResult(
            removedBytes: removedBytes,
            removedText: removedText,
            itemsRemoved: itemsRemoved,
            freeSpaceBefore: freeSpaceBefore,
            freeSpaceAfter: freeAfterBytes,
            freeSpaceAfterText: freeAfterText,
            failures: failures,
            wasCancelled: wasCancelled,
            rawLog: cleaned
        )
    }
}

// MARK: - Purge Dry-Run Text Parser

public enum PurgeDryRunTextParser {
    public static func parse(_ raw: String) -> PurgePreviewReport {
        let cleaned = ANSIStripper.clean(raw)
        let lines = cleaned.components(separatedBy: "\n")

        var items: [PurgeArtifactItem] = []
        var skipped: [PurgeArtifactItem] = []
        var summaryBytes: Int64?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // `✓ [DRY RUN] ~/Projects/foo/build, 22.37GB` or `✓ ~/Projects/foo/build, 22.37GB`
            if trimmed.hasPrefix("✓ ") || trimmed.hasPrefix("○ ") {
                var body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if body.hasPrefix("[DRY RUN]") {
                    body = String(body.dropFirst("[DRY RUN]".count)).trimmingCharacters(in: .whitespaces)
                }
                if body.hasPrefix("DRY RUN MODE") { continue }

                // Split on last comma: `path, size`
                if let commaIdx = body.lastIndex(of: ",") {
                    let pathPart = String(body[..<commaIdx]).trimmingCharacters(in: .whitespaces)
                    let sizePart = String(body[body.index(after: commaIdx)...]).trimmingCharacters(in: .whitespaces)
                    guard !pathPart.isEmpty, pathPart.contains("/") else { continue }
                    let bytes = ByteSizeParser.parseBytes(sizePart)
                    let displaySize = bytes.map { ByteSizeParser.formatDecimal($0) } ?? sizePart
                    items.append(PurgeArtifactItem(path: pathPart, sizeText: displaySize, sizeBytes: bytes))
                }
            } else if trimmed.contains("Skipped ") {
                if let range = trimmed.range(of: "Skipped ") {
                    let rest = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    let parts = rest.components(separatedBy: " (")
                    let path = parts.first?.trimmingCharacters(in: .whitespaces) ?? rest
                    let reason = parts.count > 1 ? parts[1].replacingOccurrences(of: ")", with: "") : "已跳过"
                    skipped.append(PurgeArtifactItem(path: path, sizeText: "--", sizeBytes: nil, skippedReason: reason))
                }
            } else if trimmed.localizedCaseInsensitiveContains("Would free approximately:") ||
                      trimmed.localizedCaseInsensitiveContains("Estimated space freed:") {
                if let colonIdx = trimmed.firstIndex(of: ":") {
                    let sizePart = String(trimmed[trimmed.index(after: colonIdx)...])
                    summaryBytes = ByteSizeParser.parseBytes(sizePart)
                }
            }
        }

        return PurgePreviewReport(
            items: items,
            skippedItems: skipped,
            summarySizeBytes: summaryBytes,
            rawLog: cleaned
        )
    }

    /// Parses incremental live execution output of `mo purge --yes` into a `CleanExecutionProgress` snapshot.
    /// Does not invent fake percentages; marks `isIndeterminate: true` while displaying real parsed paths and bytes.
    public static func parseLiveExecutionProgress(
        _ raw: String,
        estimatedTotalCount: Int = 0,
        estimatedTotalBytes: Int64 = 0,
        elapsed: TimeInterval = 0,
        isHeartbeat: Bool = false
    ) -> CleanExecutionProgress {
        let preview = parse(raw)
        let lines = preview.rawLog.components(separatedBy: "\n")
        let latestLine = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !$0.hasPrefix("$ ") } ?? "正在扫描并永久删除旧构建目录…"

        let recent = preview.items.suffix(6).map { "\($0.path) · \($0.sizeText)" }
        let currentName = preview.items.last.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? "项目构建产物"

        return CleanExecutionProgress(
            completed: preview.items.count,
            total: max(0, estimatedTotalCount),
            processedBytes: preview.totalMeasuredBytes,
            totalBytes: max(0, estimatedTotalBytes),
            currentPath: preview.items.last?.path ?? latestLine,
            currentDisplayName: currentName,
            currentItemBytes: preview.items.last?.sizeBytes,
            currentSection: "项目构建产物清理（永久删除）",
            phaseLabel: "永久删除 · 不进废纸篓 · 不可撤销",
            elapsed: elapsed,
            currentItemStartedAt: nil,
            isHeartbeat: isHeartbeat,
            isIndeterminate: true,
            recentCompletedPaths: Array(recent)
        )
    }

    public static func parseExecutionResult(
        _ raw: String,
        freeSpaceBefore: Int64? = nil,
        freeSpaceAfter: Int64? = nil,
        wasCancelled: Bool = false
    ) -> PurgeExecutionResult {
        let preview = parse(raw)
        let lines = preview.rawLog.components(separatedBy: "\n")
        var failures: [String] = []
        var freeAfterText: String? = freeSpaceAfter.map { ByteSizeParser.formatDecimal($0) }
        var freeAfterBytes: Int64? = freeSpaceAfter
        var summaryBytes: Int64 = preview.totalMeasuredBytes

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("✗ ") || trimmed.hasPrefix("× ") || trimmed.localizedCaseInsensitiveContains("failed") || trimmed.localizedCaseInsensitiveContains("permission denied") {
                failures.append(trimmed)
            } else if trimmed.hasPrefix("Free space:") {
                let val = String(trimmed.dropFirst("Free space:".count)).trimmingCharacters(in: .whitespaces)
                freeAfterText = val
                freeAfterBytes = ByteSizeParser.parseBytes(val)
            } else if trimmed.localizedCaseInsensitiveContains("Space freed:") || trimmed.localizedCaseInsensitiveContains("Removed:") {
                if let colon = trimmed.firstIndex(of: ":") {
                    let val = String(trimmed[trimmed.index(after: colon)...])
                    if let bytes = ByteSizeParser.parseBytes(val), bytes > 0 {
                        summaryBytes = bytes
                    }
                }
            }
        }

        return PurgeExecutionResult(
            removedCount: preview.items.count,
            removedBytes: summaryBytes,
            removedText: ByteSizeParser.formatDecimal(summaryBytes),
            freeSpaceBefore: freeSpaceBefore,
            freeSpaceAfter: freeAfterBytes,
            freeSpaceAfterText: freeAfterText,
            failures: failures,
            wasCancelled: wasCancelled,
            rawLog: preview.rawLog
        )
    }
}

// MARK: - Installer Dry-Run Text Parser

public enum InstallerDryRunTextParser {
    public static func parse(_ raw: String, homeDirectory: String = NSHomeDirectory()) -> InstallerPreviewReport {
        let cleaned = ANSIStripper.clean(raw)
        let lines = cleaned.components(separatedBy: "\n")

        var items: [InstallerFileItem] = []
        var seen = Set<String>()

        // Example lines:
        //   ➤ ○ Example.dmg                           235.3MB | Downloads
        //     ○ Example-0.2.0-macOS-arm64.zip              2.3MB | Downloads
        let pattern = #"^(?:➤\s*)?[○●✓]\s+(.+?)\s+([0-9]+(?:\.[0-9]+)?\s*(?:TB|GB|MB|KB|B))\s*\|\s*(.+)$"#
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  let regex,
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
                  let nameRange = Range(match.range(at: 1), in: trimmed),
                  let sizeRange = Range(match.range(at: 2), in: trimmed),
                  let sourceRange = Range(match.range(at: 3), in: trimmed)
            else { continue }

            let fileName = String(trimmed[nameRange]).trimmingCharacters(in: .whitespaces)
            let rawSize = String(trimmed[sizeRange]).trimmingCharacters(in: .whitespaces)
            let source = String(trimmed[sourceRange]).trimmingCharacters(in: .whitespaces)

            let key = "\(source)|\(fileName)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            let bytes = ByteSizeParser.parseBytes(rawSize)
            let formattedSize = bytes.map { ByteSizeParser.formatDecimal($0) } ?? rawSize
            let resolved = resolveInstallerPath(fileName: fileName, source: source, homeDirectory: homeDirectory)

            items.append(
                InstallerFileItem(
                    fileName: fileName,
                    sizeText: formattedSize,
                    sizeBytes: bytes,
                    source: source,
                    resolvedPath: resolved
                )
            )
        }

        return InstallerPreviewReport(items: items, rawLog: cleaned)
    }

    private static func resolveInstallerPath(fileName: String, source: String, homeDirectory: String) -> String? {
        let map: [String: String] = [
            "Downloads": "\(homeDirectory)/Downloads",
            "Desktop": "\(homeDirectory)/Desktop",
            "Documents": "\(homeDirectory)/Documents",
            "Public": "\(homeDirectory)/Public",
            "Homebrew": "\(homeDirectory)/Library/Caches/Homebrew/downloads",
            "iCloud": "\(homeDirectory)/Library/Mobile Documents/com~apple~CloudDocs/Downloads",
        ]
        if let dir = map[source] {
            return "\(dir)/\(fileName)"
        }
        return nil
    }
}

// MARK: - Optimize Dry-Run Text Parser

public enum OptimizeDryRunTextParser {
    public static func parse(_ raw: String) -> OptimizePreviewReport {
        let cleaned = ANSIStripper.clean(raw)
        let lines = cleaned.components(separatedBy: "\n")

        var systemSummary: String?
        var diagnosisLines: [String] = []
        var tasks: [OptimizeTaskItem] = []
        var currentSection: String?
        var wouldApplyCount = 0
        var summaryLine: String?
        var inDiagnosis = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("====") { continue }

            if trimmed.hasPrefix("⚙ ") {
                systemSummary = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if trimmed == "Performance diagnosis" {
                inDiagnosis = true
                continue
            }
            if trimmed.hasPrefix("➤ ") {
                inDiagnosis = false
                currentSection = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if inDiagnosis {
                if trimmed.hasPrefix("✓ ") || trimmed.hasPrefix("◎ ") || trimmed.hasPrefix("○ ") || trimmed.hasPrefix("- ") {
                    diagnosisLines.append(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                }
                continue
            }

            if trimmed.hasPrefix("Would apply ") {
                let digits = trimmed.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
                wouldApplyCount = Int(digits) ?? wouldApplyCount
                continue
            }
            if trimmed.contains("unchanged") && trimmed.contains("|") {
                summaryLine = trimmed
                continue
            }

            if let section = currentSection {
                if trimmed.hasPrefix("○ ") || trimmed.hasPrefix("✓ ") {
                    let detail = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    let state = classifyOptimizeDetail(detail)
                    tasks.append(OptimizeTaskItem(section: section, detail: detail, state: state))
                } else if trimmed.hasPrefix("◎ ") {
                    let detail = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    tasks.append(OptimizeTaskItem(section: section, detail: detail, state: .attention))
                } else if trimmed.hasPrefix("- ") {
                    let detail = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    tasks.append(OptimizeTaskItem(section: section, detail: detail, state: .skippedOrUnavailable))
                }
            }
        }

        if wouldApplyCount == 0 {
            wouldApplyCount = tasks.filter { $0.state == .willApply }.count
        }

        return OptimizePreviewReport(
            systemSummary: systemSummary,
            diagnosisLines: diagnosisLines,
            tasks: tasks,
            wouldApplyCount: wouldApplyCount,
            summaryLine: summaryLine,
            rawLog: cleaned
        )
    }

    private static func classifyOptimizeDetail(_ detail: String) -> OptimizeTaskState {
        let lower = detail.lowercased()
        if lower.contains("skipped") || lower.contains("not readable") || lower.contains("unavailable") || lower.contains("not available") {
            return .skippedOrUnavailable
        }
        if lower.contains("already ") || lower.contains("valid") || lower.contains("all healthy") || lower.contains("is healthy") || lower.contains("no databases") || lower.contains("no legacy") {
            return .healthy
        }
        return .willApply
    }
}

// MARK: - Uninstall Dry-Run Preview Parser

public enum UninstallDryRunTextParser {
    public static func parse(_ raw: String, appNames: [String]) -> UninstallDryRunPreview {
        let cleaned = ANSIStripper.clean(raw)
        let lines = cleaned.components(separatedBy: "\n")

        var files: [String] = []
        var warnings: [String] = []
        var estimatedSize: String?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
                files.append(trimmed)
            } else if let idx = trimmed.range(of: "/Users/") ?? trimmed.range(of: "/Applications/") ?? trimmed.range(of: "/Library/") {
                let pathCandidate = String(trimmed[idx.lowerBound...]).trimmingCharacters(in: .whitespaces)
                if !pathCandidate.isEmpty {
                    files.append(pathCandidate)
                }
            } else if trimmed.contains("⚠") || trimmed.hasPrefix("◎ ") || trimmed.localizedCaseInsensitiveContains("Steam launcher") {
                warnings.append(trimmed)
            } else if trimmed.contains("·"), let bytes = ByteSizeParser.parseBytes(trimmed) {
                estimatedSize = ByteSizeParser.formatDecimal(bytes)
            }
        }

        return UninstallDryRunPreview(
            appNames: appNames,
            filesToRemove: files,
            warnings: warnings,
            estimatedSizeText: estimatedSize,
            rawLog: cleaned
        )
    }
}
