import Foundation
import MoleCore

// Parity & performance harness comparing bundled `mo clean --dry-run` (parsed via CleanListParser)
// against MoleCore's native `FastCleanScanner` in the exact same terminal/environment context.
// Strictly read-only: only runs `mo clean --dry-run`, never deletes or modifies user files.

struct CLIOptions {
    var moleBin: String = "vendor/mole-runtime/mo"
    var runtimeDir: String = "vendor/mole-runtime"
    var moleRuns: Int = 1
    var fastRuns: Int = 3
    var existingMoleListPath: String? = nil
    var existingMoleDuration: Double? = nil
    var sizeMode: FastCleanSizeMode = .apfsPrivateSize
    var saveMoleListTo: String? = nil
    var saveFastListTo: String? = nil
}

func parseOptions() -> CLIOptions {
    var opts = CLIOptions()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--mole-bin":
            i += 1; if i < args.count { opts.moleBin = args[i] }
        case "--runtime-dir":
            i += 1; if i < args.count { opts.runtimeDir = args[i] }
        case "--mole-runs":
            i += 1; if i < args.count, let v = Int(args[i]) { opts.moleRuns = max(0, v) }
        case "--fast-runs":
            i += 1; if i < args.count, let v = Int(args[i]) { opts.fastRuns = max(1, v) }
        case "--mole-list":
            i += 1; if i < args.count { opts.existingMoleListPath = args[i] }
        case "--mole-duration":
            i += 1; if i < args.count, let v = Double(args[i]) { opts.existingMoleDuration = v }
        case "--size-mode":
            i += 1
            if i < args.count {
                opts.sizeMode = args[i] == "allocated" ? .allocatedBlocks : .apfsPrivateSize
            }
        case "--save-mole-list":
            i += 1; if i < args.count { opts.saveMoleListTo = args[i] }
        case "--save-fast-list":
            i += 1; if i < args.count { opts.saveFastListTo = args[i] }
        default:
            break
        }
        i += 1
    }
    return opts
}

func runMoleDryRun(binPath: String) throws -> (duration: TimeInterval, stdout: String, stderr: String, exitCode: Int32, cleanListText: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binPath)
    process.arguments = ["clean", "--dry-run"]

    let env = ProcessInfo.processInfo.environment
    var childEnv: [String: String] = [
        "HOME": env["HOME"] ?? NSHomeDirectory(),
        "USER": env["USER"] ?? NSUserName(),
        "LOGNAME": env["LOGNAME"] ?? NSUserName(),
        "SHELL": env["SHELL"] ?? "/bin/zsh",
        "TMPDIR": env["TMPDIR"] ?? "/tmp",
        "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "NO_COLOR": "1",
        "TERM": "dumb",
        "CLICOLOR": "0",
    ]
    if let lang = env["LANG"] { childEnv["LANG"] = lang }
    process.environment = childEnv
    process.standardInput = FileHandle.nullDevice

    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe

    let t0 = DispatchTime.now().uptimeNanoseconds
    try process.run()

    final class DataBox: @unchecked Sendable {
        var data = Data()
    }
    let outBox = DataBox()
    let errBox = DataBox()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async {
        outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }
    group.enter()
    DispatchQueue.global().async {
        errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }

    process.waitUntilExit()
    group.wait()
    let t1 = DispatchTime.now().uptimeNanoseconds
    let duration = Double(t1 - t0) / 1_000_000_000.0

    let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
    let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
    let cleanListURL = CleanSnapshotLoader.defaultCleanListURL()
    let cleanListText = (try? String(contentsOf: cleanListURL, encoding: .utf8)) ?? ""
    return (duration, stdout, stderr, process.terminationStatus, cleanListText)
}

func fmtSec(_ s: Double) -> String { String(format: "%.3fs", s) }
func fmtBytes(_ b: Int64) -> String { ByteSizeParser.formatDecimal(b) }

@main
struct ParityHarness {
    static func main() async {
        let opts = parseOptions()
        let home = NSHomeDirectory()
        let fm = FileManager.default
        let cwd = fm.currentDirectoryPath
        let absMoleBin = opts.moleBin.hasPrefix("/") ? opts.moleBin : (cwd as NSString).appendingPathComponent(opts.moleBin)
        let absRuntimeDir = opts.runtimeDir.hasPrefix("/") ? opts.runtimeDir : (cwd as NSString).appendingPathComponent(opts.runtimeDir)

        let whitelistPatterns = CleanPathValidator.loadWhitelistPatterns(from: CleanSnapshotLoader.defaultWhitelistURL(homeDirectory: home))
        let validator = CleanPathValidator(homeDirectory: home, whitelistPatterns: whitelistPatterns)
        let appResolver = LiveAppBundleNameResolver()

        // Step 1: Mole baseline
        var moleDurations: [TimeInterval] = []
        var moleCleanListText = ""
        var moleStdout = ""

        if let existing = opts.existingMoleListPath {
            moleCleanListText = (try? String(contentsOfFile: existing, encoding: .utf8)) ?? ""
            if let d = opts.existingMoleDuration { moleDurations.append(d) }
            print("[Baseline] Loaded existing Mole clean-list from \(existing) (\(moleCleanListText.count) bytes)")
        } else if opts.moleRuns > 0 {
            for run in 1...opts.moleRuns {
                print("[Baseline] Running Mole dry-run #\(run)/\(opts.moleRuns): \(absMoleBin) clean --dry-run ...")
                do {
                    let res = try runMoleDryRun(binPath: absMoleBin)
                    moleDurations.append(res.duration)
                    moleCleanListText = res.cleanListText
                    moleStdout = res.stdout
                    print("[Baseline] Run #\(run) finished in \(fmtSec(res.duration)) (exit=\(res.exitCode), clean-list=\(res.cleanListText.count) bytes)")
                } catch {
                    fputs("ERROR running Mole: \(error)\n", stderr)
                    exit(1)
                }
            }
        }

        if let savePath = opts.saveMoleListTo, !moleCleanListText.isEmpty {
            try? moleCleanListText.write(toFile: savePath, atomically: true, encoding: .utf8)
        }

        let moleSnapshot = CleanListParser.parse(
            moleCleanListText,
            homeDirectory: home,
            validator: validator,
            appNameResolver: appResolver
        )

        // Step 2: FastCleanScanner runs
        var fastDurations: [TimeInterval] = []
        var firstEventLatencies: [TimeInterval] = []
        var lastFastResult: FastCleanScanResult?

        var fastEnv: [String: String] = [
            "HOME": home,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        if let p = ProcessInfo.processInfo.environment["MOLE_FAST_CLEAN_PROFILE"] {
            fastEnv["MOLE_FAST_CLEAN_PROFILE"] = p
        }

        for run in 1...opts.fastRuns {
            let config = FastCleanScanConfiguration(
                homeDirectory: home,
                environment: fastEnv,
                ruleSource: MoleRuleSource(runtimeRootDirectory: absRuntimeDir),
                appNameResolver: appResolver,
                sizeMode: opts.sizeMode
            )
            let scanner = FastCleanScanner(configuration: config)
            let t0 = DispatchTime.now().uptimeNanoseconds
            var firstNonEmptySecLatency: TimeInterval?
            var result: FastCleanScanResult?
            do {
                for try await event in scanner.scanStream() {
                    switch event {
                    case .sectionCompleted(let timing, let partial):
                        if firstNonEmptySecLatency == nil && partial.totalPrimaryItemCount > 0 {
                            firstNonEmptySecLatency = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000_000.0
                        }
                        if run == opts.fastRuns && timing.candidateCount > 0 {
                            print("  [Stream] \(timing.section.title): \(timing.candidateCount) candidates (enum=\(fmtSec(timing.enumerateDuration)), size=\(fmtSec(timing.sizeDuration)), total=\(fmtSec(timing.totalDuration)))")
                        }
                    case .completed(let finalRes):
                        result = finalRes
                    }
                }
            } catch {
                fputs("ERROR running FastCleanScanner: \(error)\n", stderr)
                exit(1)
            }
            if let finalRes = result {
                fastDurations.append(finalRes.metrics.totalDuration)
                firstEventLatencies.append(firstNonEmptySecLatency ?? finalRes.metrics.totalDuration)
                lastFastResult = finalRes
                print("[FastScanner] Run #\(run) finished in \(fmtSec(finalRes.metrics.totalDuration)) (first-results=\(fmtSec(firstNonEmptySecLatency ?? finalRes.metrics.totalDuration)), rules=\(fmtSec(finalRes.metrics.rulesLoadDuration)), proc=\(fmtSec(finalRes.metrics.processSnapshotDuration)), primary=\(finalRes.snapshot.totalPrimaryItemCount), size=\(fmtBytes(finalRes.snapshot.totalMeasuredBytes)))")
            }
        }

        guard let fastResult = lastFastResult else {
            fputs("ERROR: No FastCleanScanner result produced\n", stderr)
            exit(1)
        }
        let fastSnapshot = fastResult.snapshot

        if let savePath = opts.saveFastListTo {
            try? fastSnapshot.rawSnapshotText.write(toFile: savePath, atomically: true, encoding: .utf8)
        }

        // Step 3: Parity Diff
        print("\n==================== PARITY SUMMARY ====================")
        print("Mole baseline: primary=\(moleSnapshot.totalPrimaryItemCount), covered=\(moleSnapshot.coveredItemCount), measured=\(fmtBytes(moleSnapshot.totalMeasuredBytes)) (\(moleSnapshot.totalMeasuredBytes) B)")
        print("Fast scanner : primary=\(fastSnapshot.totalPrimaryItemCount), covered=\(fastSnapshot.coveredItemCount), measured=\(fmtBytes(fastSnapshot.totalMeasuredBytes)) (\(fastSnapshot.totalMeasuredBytes) B)")
        if !moleDurations.isEmpty {
            let moleAvg = moleDurations.reduce(0, +) / Double(moleDurations.count)
            let fastWarm = fastDurations.count > 1 ? fastDurations.dropFirst().reduce(0, +) / Double(fastDurations.count - 1) : fastDurations[0]
            print("Mole wall    : \(moleDurations.map(fmtSec).joined(separator: ", ")) (avg \(fmtSec(moleAvg)))")
            print("Fast wall    : \(fastDurations.map(fmtSec).joined(separator: ", ")) (warm avg \(fmtSec(fastWarm)))")
            print("Speedup      : \(String(format: "%.1fx", moleAvg / max(0.001, fastWarm)))")
        }
        print("First results: \(firstEventLatencies.map(fmtSec).joined(separator: ", "))")
        print("Rules loaded from runtime: \(fastResult.metrics.rulesLoadedFromRuntime), whitelist=\(fastResult.metrics.activeWhitelistCount), procs=\(fastResult.metrics.processCount)")

        // Section comparison
        print("\n--- Section Breakdown ---")
        let allSectionTitles = Array(NSOrderedSet(array: moleSnapshot.sections.map(\.title) + fastSnapshot.sections.map(\.title))) as? [String] ?? []
        for title in allSectionTitles {
            let mSec = moleSnapshot.sections.first(where: { $0.title == title })
            let fSec = fastSnapshot.sections.first(where: { $0.title == title })
            let mCnt = mSec?.totalPrimaryCount ?? 0
            let fCnt = fSec?.totalPrimaryCount ?? 0
            let mBytes = mSec?.totalMeasuredBytes ?? 0
            let fBytes = fSec?.totalMeasuredBytes ?? 0
            print("  \(title): Mole=\(mCnt) (\(fmtBytes(mBytes))) | Fast=\(fCnt) (\(fmtBytes(fBytes)))")
        }

        // Compare full snapshot path sets (primary + covered) AND primary path sets
        let molePrimary = moleSnapshot.primaryPathSet
        let fastPrimary = fastSnapshot.primaryPathSet
        let onlyInNewPrimary = fastPrimary.subtracting(molePrimary).sorted()
        let onlyInMolePrimary = molePrimary.subtracting(fastPrimary).sorted()

        print("\n--- ONLY IN NEW (primary): \(onlyInNewPrimary.count) ---")
        for p in onlyInNewPrimary {
            let item = fastSnapshot.allPrimaryItemsByID[p]
            let sec = item?.section ?? "?"
            let sz = item?.sizeText ?? "?"
            let inMoleCovered = moleSnapshot.snapshotPathSet.contains(p) ? " [covered in Mole]" : ""
            print("  + [\(sec)] \(p) (\(sz))\(inMoleCovered)")
        }

        print("\n--- ONLY IN MOLE (primary): \(onlyInMolePrimary.count) ---")
        for p in onlyInMolePrimary {
            let item = moleSnapshot.allPrimaryItemsByID[p]
            let sec = item?.section ?? "?"
            let sz = item?.sizeText ?? "?"
            let inFastCovered = fastSnapshot.snapshotPathSet.contains(p) ? " [covered in Fast]" : ""
            print("  - [\(sec)] \(p) (\(sz))\(inFastCovered)")
        }

        // Section mismatches on shared primary items
        let sharedPrimary = molePrimary.intersection(fastPrimary).sorted()
        var sectionMismatches: [(String, String, String)] = []
        var sizeDeltas: [(path: String, moleBytes: Int64, fastBytes: Int64, delta: Int64)] = []
        for p in sharedPrimary {
            guard let mItem = moleSnapshot.allPrimaryItemsByID[p],
                  let fItem = fastSnapshot.allPrimaryItemsByID[p] else { continue }
            if mItem.section != fItem.section {
                sectionMismatches.append((p, mItem.section, fItem.section))
            }
            if let mb = mItem.sizeBytes, let fb = fItem.sizeBytes {
                let d = fb - mb
                if abs(d) >= 1_000_000 { // >= 1 MB delta
                    sizeDeltas.append((p, mb, fb, d))
                }
            }
        }

        print("\n--- Section Mismatches on Shared Paths: \(sectionMismatches.count) ---")
        for (p, ms, fs) in sectionMismatches.prefix(30) {
            print("  ~ \(p): Mole=[\(ms)] vs Fast=[\(fs)]")
        }

        sizeDeltas.sort { abs($0.delta) > abs($1.delta) }
        print("\n--- Size Deltas >= 1MB on Shared Paths: \(sizeDeltas.count) ---")
        for entry in sizeDeltas.prefix(25) {
            let sign = entry.delta >= 0 ? "+" : "-"
            print("  Δ \(entry.path): Mole=\(fmtBytes(entry.moleBytes)) vs Fast=\(fmtBytes(entry.fastBytes)) (\(sign)\(fmtBytes(abs(entry.delta))))")
        }

        if !moleStdout.isEmpty {
            if let skippedLine = moleStdout.components(separatedBy: "\n").first(where: { $0.contains("Skipped in this preview") }) {
                print("\n--- Mole Deferred Families ---")
                print("  \(skippedLine.trimmingCharacters(in: .whitespaces))")
            }
        }
    }
}
