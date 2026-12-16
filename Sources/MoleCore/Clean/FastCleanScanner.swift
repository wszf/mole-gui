import Darwin
import Foundation

// MARK: - Scanner Configuration, Metrics & Streaming Events

public struct FastCleanScanConfiguration: Sendable {
    public let homeDirectory: String
    public let rootPrefix: String
    public let darwinUserCacheDirectory: String?
    public let currentUID: uid_t
    public let environment: [String: String]
    public let ruleSource: MoleRuleSource
    public let whitelistURL: URL?
    public let processSnapshotProvider: CleanProcessSnapshotProviding
    public let appNameResolver: AppBundleNameResolving
    public let nowProvider: @Sendable () -> Date
    public let sections: [FastCleanSectionKind]
    public let sizeMode: FastCleanSizeMode
    public let maxConcurrency: Int
    public let perTargetTimeout: TimeInterval
    public let enableProjectCacheScan: Bool
    public let projectCacheScanTimeout: TimeInterval
    public let isAppleSilicon: Bool

    public init(
        homeDirectory: String = NSHomeDirectory(),
        rootPrefix: String = "",
        darwinUserCacheDirectory: String? = CleanPathValidator.detectDarwinUserCacheDir(),
        currentUID: uid_t = geteuid(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        ruleSource: MoleRuleSource = .defaultBundled(),
        whitelistURL: URL? = nil,
        processSnapshotProvider: CleanProcessSnapshotProviding = LiveCleanProcessSnapshotProvider(),
        appNameResolver: AppBundleNameResolving = CachedAppBundleNameResolver.shared,
        nowProvider: @Sendable @escaping () -> Date = { Date() },
        sections: [FastCleanSectionKind] = FastCleanSectionKind.canonicalOrder,
        sizeMode: FastCleanSizeMode = .apfsPrivateSize,
        maxConcurrency: Int = 8,
        perTargetTimeout: TimeInterval = 15.0,
        enableProjectCacheScan: Bool = true,
        projectCacheScanTimeout: TimeInterval = 12.0,
        isAppleSilicon: Bool = {
            #if arch(arm64)
            return true
            #else
            return false
            #endif
        }()
    ) {
        self.homeDirectory = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        self.rootPrefix = rootPrefix
        self.darwinUserCacheDirectory = darwinUserCacheDirectory
        self.currentUID = currentUID
        self.environment = environment
        self.ruleSource = ruleSource
        self.whitelistURL = whitelistURL
        self.processSnapshotProvider = processSnapshotProvider
        self.appNameResolver = appNameResolver
        self.nowProvider = nowProvider
        self.sections = sections
        self.sizeMode = sizeMode
        self.maxConcurrency = max(1, maxConcurrency)
        self.perTargetTimeout = perTargetTimeout
        self.enableProjectCacheScan = enableProjectCacheScan
        self.projectCacheScanTimeout = projectCacheScanTimeout
        self.isAppleSilicon = isAppleSilicon
    }
}

public struct FastCleanSectionTiming: Sendable, Equatable {
    public let section: FastCleanSectionKind
    public let candidateCount: Int
    public let enumerateDuration: TimeInterval
    public let sizeDuration: TimeInterval
    public let totalDuration: TimeInterval

    public init(
        section: FastCleanSectionKind,
        candidateCount: Int,
        enumerateDuration: TimeInterval,
        sizeDuration: TimeInterval,
        totalDuration: TimeInterval
    ) {
        self.section = section
        self.candidateCount = candidateCount
        self.enumerateDuration = enumerateDuration
        self.sizeDuration = sizeDuration
        self.totalDuration = totalDuration
    }
}

public struct FastCleanScanMetrics: Sendable, Equatable {
    public let totalDuration: TimeInterval
    public let rulesLoadDuration: TimeInterval
    public let processSnapshotDuration: TimeInterval
    public let sectionTimings: [FastCleanSectionTiming]
    public let rulesLoadedFromRuntime: Bool
    public let activeWhitelistCount: Int
    public let processCount: Int
    public let sizeMode: FastCleanSizeMode

    public init(
        totalDuration: TimeInterval,
        rulesLoadDuration: TimeInterval,
        processSnapshotDuration: TimeInterval,
        sectionTimings: [FastCleanSectionTiming],
        rulesLoadedFromRuntime: Bool,
        activeWhitelistCount: Int,
        processCount: Int,
        sizeMode: FastCleanSizeMode
    ) {
        self.totalDuration = totalDuration
        self.rulesLoadDuration = rulesLoadDuration
        self.processSnapshotDuration = processSnapshotDuration
        self.sectionTimings = sectionTimings
        self.rulesLoadedFromRuntime = rulesLoadedFromRuntime
        self.activeWhitelistCount = activeWhitelistCount
        self.processCount = processCount
        self.sizeMode = sizeMode
    }
}

public struct FastCleanScanResult: Sendable, Equatable {
    public let snapshot: CleanSnapshot
    public let metrics: FastCleanScanMetrics

    public init(snapshot: CleanSnapshot, metrics: FastCleanScanMetrics) {
        self.snapshot = snapshot
        self.metrics = metrics
    }
}

public enum FastCleanScanEvent: Sendable {
    /// Emitted as each section finishes enumerating and sizing its candidates, along with an
    /// up-to-date deduplicated `partialSnapshot` so UIs can render fast sections immediately.
    case sectionCompleted(timing: FastCleanSectionTiming, partialSnapshot: CleanSnapshot)
    /// Final event emitted once all sections have finished and been deduplicated in canonical order.
    case completed(FastCleanScanResult)
}

// MARK: - Fast Native Clean Scanner

/// Protocol abstraction over `FastCleanScanner` so stores, coordinators, and unit tests
/// can inject fake/controllable streaming scanners cleanly.
public protocol FastCleanScanning: Sendable {
    func scanStream() -> AsyncThrowingStream<FastCleanScanEvent, Error>
}

/// High-speed native Swift preview scanner that replaces `mo clean --dry-run` for MoleGUI previews.
///
/// Key properties:
/// - Loads Mole 1.75.0 protection & default-whitelist arrays directly from the bundled runtime.
/// - Takes a single native process snapshot before sizing and skips running-app targets up front.
/// - Sizes candidates in parallel with `MacOSBulkDirReader` (`getattrlistbulk(2)`) + optional APFS private size.
/// - Streams per-section results via `AsyncThrowingStream` and supports cooperative cancellation.
/// - Produces a `CleanSnapshot` 100% compatible with `CleanSelectionModel` and `CleanPathValidator`.
public struct FastCleanScanner: FastCleanScanning, Sendable {
    public let configuration: FastCleanScanConfiguration

    public init(configuration: FastCleanScanConfiguration = FastCleanScanConfiguration()) {
        self.configuration = configuration
    }

    /// Runs a full scan and returns the final deduplicated `CleanSnapshot` and timing metrics.
    public func scan() async throws -> FastCleanScanResult {
        var finalResult: FastCleanScanResult?
        for try await event in scanStream() {
            if case .completed(let result) = event {
                finalResult = result
            }
        }
        if let finalResult {
            return finalResult
        }
        throw CancellationError()
    }

    /// Streams per-section completions as each section finishes, followed by a final `.completed` event.
    /// Cancelling the consuming Task cancels all in-flight enumeration and sizing workers.
    public func scanStream() -> AsyncThrowingStream<FastCleanScanEvent, Error> {
        let config = self.configuration
        return AsyncThrowingStream { continuation in
            let runnerTask = Task.detached(priority: .userInitiated) {
                do {
                    try await Self.executeScan(config: config, yield: { event in
                        continuation.yield(event)
                    })
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                runnerTask.cancel()
            }
        }
    }

    // MARK: - Execution Pipeline

    private struct SectionMeasuredOutput: Sendable {
        let section: FastCleanSectionKind
        let records: [MeasuredCandidateRecord]
        let timing: FastCleanSectionTiming
    }

    private struct MeasuredCandidateRecord: Sendable {
        let section: FastCleanSectionKind
        let path: String
        let targetKind: FastCleanTargetKind
        let sizeBytes: Int64?
        let fileCount: Int?
    }

    private static func executeScan(
        config: FastCleanScanConfiguration,
        yield: @Sendable (FastCleanScanEvent) -> Void
    ) async throws {
        let scanStart = DispatchTime.now().uptimeNanoseconds
        let scannedAt = config.nowProvider()

        try Task.checkCancellation()

        // 1. Load Mole rule data & user whitelist once (fail closed on unreadable whitelist).
        let rulesStart = DispatchTime.now().uptimeNanoseconds
        let rules = try MoleProtectionRules.load(
            homeDirectory: config.homeDirectory,
            ruleSource: config.ruleSource,
            whitelistURL: config.whitelistURL
        )
        let protection = MolePathProtectionEngine(homeDirectory: config.homeDirectory, rules: rules)
        let rulesDuration = Self.elapsedSeconds(since: rulesStart)

        try Task.checkCancellation()

        // 2. Capture one-shot process snapshot once before enumerating/sizing any target.
        let procStart = DispatchTime.now().uptimeNanoseconds
        let processSnapshot = config.processSnapshotProvider.captureSnapshot()
        let procDuration = Self.elapsedSeconds(since: procStart)

        // Capture a single per-scan app bundle name map off the main actor.
        let perScanResolver: AppBundleNameResolving = (config.appNameResolver as? CachedAppBundleNameResolver)?.snapshotForScan()
            ?? config.appNameResolver

        try Task.checkCancellation()

        let enumContext = FastCleanEnumerationContext(
            homeDirectory: config.homeDirectory,
            darwinUserCacheDirectory: config.darwinUserCacheDirectory,
            currentUID: config.currentUID,
            environment: config.environment,
            now: scannedAt,
            protection: protection,
            processSnapshot: processSnapshot,
            enableProjectCacheScan: config.enableProjectCacheScan,
            projectCacheScanTimeout: config.projectCacheScanTimeout,
            isAppleSilicon: config.isAppleSilicon
        )

        // Validator used for risk classification in CleanSnapshot (matches CleanSnapshotLoader).
        let validator = CleanPathValidator(
            homeDirectory: config.homeDirectory,
            rootPrefix: config.rootPrefix,
            userCacheVarFolderPrefix: config.darwinUserCacheDirectory,
            whitelistPatterns: rules.activeWhitelistPatterns
        )

        // 3. Run sections concurrently; fast sections stream immediately upon completion.
        var completedBySection: [FastCleanSectionKind: [MeasuredCandidateRecord]] = [:]
        var timings: [FastCleanSectionTiming] = []
        let canonicalSections = config.sections

        let perSectionConcurrency = max(2, min(config.maxConcurrency, 6))

        try await withThrowingTaskGroup(of: SectionMeasuredOutput.self) { group in
            for section in canonicalSections {
                group.addTask {
                    try Task.checkCancellation()
                    let secStart = DispatchTime.now().uptimeNanoseconds

                    let candidates: [FastCleanCandidate] = await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            let found = FastCleanTargets.enumerateCandidates(for: section, context: enumContext)
                            continuation.resume(returning: found)
                        }
                    }
                    let afterEnum = DispatchTime.now().uptimeNanoseconds
                    try Task.checkCancellation()

                    // Partition candidates that require sizing vs skipSizing (>100 bulk AppSupport dirs).
                    var pathsToSize: [String] = []
                    var sizeIndexByCandidate: [Int?] = Array(repeating: nil, count: candidates.count)
                    for (idx, cand) in candidates.enumerated() where !cand.skipSizing {
                        sizeIndexByCandidate[idx] = pathsToSize.count
                        pathsToSize.append(cand.path)
                    }

                    let measurements = await FastCleanSizer.measurePaths(
                        pathsToSize,
                        mode: config.sizeMode,
                        maxConcurrency: perSectionConcurrency,
                        perTargetTimeout: config.perTargetTimeout
                    )
                    try Task.checkCancellation()

                    var records: [MeasuredCandidateRecord] = []
                    records.reserveCapacity(candidates.count)
                    for (idx, cand) in candidates.enumerated() {
                        if let mIdx = sizeIndexByCandidate[idx] {
                            let m = measurements[mIdx]
                            records.append(
                                MeasuredCandidateRecord(
                                    section: section,
                                    path: cand.path,
                                    targetKind: cand.targetKind,
                                    sizeBytes: m.kibRoundedBytes,
                                    fileCount: nil
                                )
                            )
                        } else {
                            records.append(
                                MeasuredCandidateRecord(
                                    section: section,
                                    path: cand.path,
                                    targetKind: cand.targetKind,
                                    sizeBytes: nil,
                                    fileCount: nil
                                )
                            )
                        }
                    }

                    let secEnd = DispatchTime.now().uptimeNanoseconds
                    let timing = FastCleanSectionTiming(
                        section: section,
                        candidateCount: records.count,
                        enumerateDuration: Self.secondsBetween(secStart, afterEnum),
                        sizeDuration: Self.secondsBetween(afterEnum, secEnd),
                        totalDuration: Self.secondsBetween(secStart, secEnd)
                    )
                    return SectionMeasuredOutput(section: section, records: records, timing: timing)
                }
            }

            for try await output in group {
                try Task.checkCancellation()
                completedBySection[output.section] = output.records
                timings.append(output.timing)

                let partialSnapshot = Self.buildDeduplicatedSnapshot(
                    canonicalSections: canonicalSections,
                    recordsBySection: completedBySection,
                    homeDirectory: config.homeDirectory,
                    validator: validator,
                    appNameResolver: perScanResolver,
                    scannedAt: scannedAt
                )
                yield(.sectionCompleted(timing: output.timing, partialSnapshot: partialSnapshot))
            }
        }

        try Task.checkCancellation()

        // 4. Final snapshot & metrics.
        let finalSnapshot = Self.buildDeduplicatedSnapshot(
            canonicalSections: canonicalSections,
            recordsBySection: completedBySection,
            homeDirectory: config.homeDirectory,
            validator: validator,
            appNameResolver: perScanResolver,
            scannedAt: scannedAt
        )

        let totalDuration = Self.elapsedSeconds(since: scanStart)
        let orderedTimings = canonicalSections.compactMap { sec in
            timings.first(where: { $0.section == sec })
        }

        let metrics = FastCleanScanMetrics(
            totalDuration: totalDuration,
            rulesLoadDuration: rulesDuration,
            processSnapshotDuration: procDuration,
            sectionTimings: orderedTimings,
            rulesLoadedFromRuntime: rules.loadedFromRuntime,
            activeWhitelistCount: rules.activeWhitelistPatterns.count,
            processCount: processSnapshot.entries.count,
            sizeMode: config.sizeMode
        )

        yield(.completed(FastCleanScanResult(snapshot: finalSnapshot, metrics: metrics)))
    }

    // MARK: - Ledger Deduplication & Ancestor Coverage (`vendor/mole-runtime/bin/clean.sh:301-348`)

    private struct PathIdentity: Hashable {
        let dev: UInt64
        let ino: UInt64
    }

    private static func buildDeduplicatedSnapshot(
        canonicalSections: [FastCleanSectionKind],
        recordsBySection: [FastCleanSectionKind: [MeasuredCandidateRecord]],
        homeDirectory: String,
        validator: CleanPathValidator,
        appNameResolver: AppBundleNameResolving,
        scannedAt: Date
    ) -> CleanSnapshot {
        // Pass 1: Flatten in canonical section order and deduplicate by (dev, ino) identity
        // (mirrors `emit_deduplicated_dry_run_ledger` in `bin/clean.sh:319-333`).
        var seenIdentities = Set<PathIdentity>()
        var seenPaths = Set<String>()
        var deduped: [MeasuredCandidateRecord] = []
        var measuredPaths = Set<String>()

        for section in canonicalSections {
            guard let records = recordsBySection[section] else { continue }
            for rec in records {
                let normPath = CleanPathValidator.standardizeAbsolute(rec.path) ?? rec.path
                if let ident = pathIdentity(for: normPath) {
                    if !seenIdentities.insert(ident).inserted {
                        continue
                    }
                } else {
                    if !seenPaths.insert(normPath).inserted {
                        continue
                    }
                }
                deduped.append(
                    MeasuredCandidateRecord(
                        section: rec.section,
                        path: normPath,
                        targetKind: rec.targetKind,
                        sizeBytes: rec.sizeBytes,
                        fileCount: rec.fileCount
                    )
                )
                if rec.sizeBytes != nil {
                    measuredPaths.insert(normPath)
                }
            }
        }

        // Pass 2: Compute nearest measured ancestor (`coveredBy`) (`bin/clean.sh:334-345`).
        var rawRecords: [CleanRawRecord] = []
        rawRecords.reserveCapacity(deduped.count)
        var sectionOrder: [String] = []
        var seenSections = Set<String>()

        var renderedLines: [String] = [
            "# MoleGUI Fast Cleanup Preview",
        ]
        var currentRenderedSection: String?

        for rec in deduped {
            let coveredBy = nearestMeasuredAncestor(of: rec.path, in: measuredPaths)
            let secTitle = rec.section.title
            if seenSections.insert(secTitle).inserted {
                sectionOrder.append(secTitle)
            }

            let sizeText: String
            if let bytes = rec.sizeBytes {
                sizeText = ByteSizeParser.formatDecimal(bytes)
            } else {
                sizeText = "大小未知"
            }

            rawRecords.append(
                CleanRawRecord(
                    section: secTitle,
                    rawPath: rec.path,
                    sizeBytes: rec.sizeBytes,
                    sizeText: sizeText,
                    itemCount: rec.fileCount,
                    coveredBy: coveredBy,
                    targetKind: rec.targetKind
                )
            )

            // Render clean-list.txt compatible text for debugging/parity export.
            if currentRenderedSection != secTitle {
                renderedLines.append("")
                renderedLines.append("=== \(secTitle) ===")
                currentRenderedSection = secTitle
            }
            var note = rec.sizeBytes.map { formatMoleBytes($0) } ?? "size unknown"
            if let coveredBy {
                note += ", counted under \(coveredBy)"
            }
            renderedLines.append("\(rec.path)  # \(note)")
        }

        let snapshot = CleanListParser.buildSnapshot(
            sectionOrder: sectionOrder,
            rawRecords: rawRecords,
            homeDirectory: homeDirectory,
            validator: validator,
            report: nil,
            appNameResolver: appNameResolver,
            scannedAt: scannedAt,
            sourceFileMtime: scannedAt,
            rawSnapshotText: renderedLines.joined(separator: "\n")
        )
        return CleanMoleVerificationGate.applyPreVerificationTrust(snapshot)
    }

    private static func nearestMeasuredAncestor(of path: String, in measuredPaths: Set<String>) -> String? {
        var ancestor = (path as NSString).deletingLastPathComponent
        while ancestor.count > 1 {
            if measuredPaths.contains(ancestor) {
                return ancestor
            }
            let next = (ancestor as NSString).deletingLastPathComponent
            if next == ancestor { break }
            ancestor = next
        }
        return nil
    }

    private static func pathIdentity(for path: String) -> PathIdentity? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return PathIdentity(dev: UInt64(bitPattern: Int64(st.st_dev)), ino: UInt64(st.st_ino))
    }

    private static func formatMoleBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0B" }
        let d = Double(bytes)
        if bytes >= 1_000_000_000 {
            return String(format: "%.2fGB", d / 1_000_000_000)
        } else if bytes >= 1_000_000 {
            return String(format: "%.1fMB", d / 1_000_000)
        } else if bytes >= 1_000 {
            return String(format: "%.0fKB", d / 1_000)
        } else {
            return "\(bytes)B"
        }
    }

    private static func elapsedSeconds(since startNs: UInt64) -> TimeInterval {
        secondsBetween(startNs, DispatchTime.now().uptimeNanoseconds)
    }

    private static func secondsBetween(_ startNs: UInt64, _ endNs: UInt64) -> TimeInterval {
        guard endNs >= startNs else { return 0 }
        return TimeInterval(endNs - startNs) / 1_000_000_000.0
    }
}
