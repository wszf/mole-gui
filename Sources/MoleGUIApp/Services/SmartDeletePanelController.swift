import AppKit
import MoleCore
import SwiftUI

/// Manages the native non-modal floating `NSPanel` shown when SmartDelete detects a trashed/removed app
/// that still has leftover files in `~/Library` or `/Library`.
@MainActor
final class SmartDeletePanelController {
    private var panel: NSPanel?
    private var activeCandidate: SmartDeleteCandidate?

    func close() {
        panel?.orderOut(nil)
        panel = nil
        activeCandidate = nil
    }

    func present(
        candidate: SmartDeleteCandidate,
        source: SmartDeleteDetectionSource,
        appearance: AppAppearance,
        allowlist: UninstallPathAllowlist,
        coordinator: CompositeTrashCoordinator,
        restorer: TrashRestoring = LiveTrashRestorer(),
        trashEmptier: TrashEmptying = LiveTrashEmptier(),
        fallbackTrashBytes: Int64? = nil,
        fallbackTrashIsApprox: Bool = false,
        autoConfirmDummy: Bool = false,
        onIgnoreApp: @escaping @MainActor (String) -> Void,
        onBeforeUndoRestore: @escaping @MainActor (String, String?) -> Void = { _, _ in },
        onOpenFullDiskAccessSettings: @escaping @MainActor () -> Void = {},
        onTrashEmptied: @escaping @MainActor (TrashEmptyResult) -> Void = { _ in },
        onTrashCompleted: @escaping @MainActor (TrashRemovalResult) -> Void
    ) {
        activeCandidate = candidate
        let rootView = SmartDeletePanelView(
            candidate: candidate,
            source: source,
            allowlist: allowlist,
            coordinator: coordinator,
            restorer: restorer,
            trashEmptier: trashEmptier,
            fallbackTrashBytes: fallbackTrashBytes,
            fallbackTrashIsApprox: fallbackTrashIsApprox,
            autoConfirmDummy: autoConfirmDummy,
            onLater: { [weak self] in
                self?.close()
            },
            onIgnoreApp: { [weak self] bundleID in
                onIgnoreApp(bundleID)
                self?.close()
            },
            onBeforeUndoRestore: onBeforeUndoRestore,
            onOpenFullDiskAccessSettings: onOpenFullDiskAccessSettings,
            onTrashEmptied: onTrashEmptied,
            onTrashCompleted: { result in
                onTrashCompleted(result)
            }
        )
        .preferredColorScheme(appearance.colorScheme)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(x: 0, y: 0, width: 560, height: 520)

        let panel: NSPanel
        if let existing = self.panel {
            panel = existing
            panel.contentView = hosting
        } else {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            newPanel.title = "SmartDelete 残留清理提示"
            newPanel.titleVisibility = .hidden
            newPanel.titlebarAppearsTransparent = true
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.isMovableByWindowBackground = true
            newPanel.hidesOnDeactivate = false
            newPanel.isReleasedWhenClosed = false
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.backgroundColor = .clear
            newPanel.contentView = hosting
            newPanel.center()
            self.panel = newPanel
            panel = newPanel
        }

        panel.orderFrontRegardless()
    }

    #if DEBUG
    /// Faithfully renders the SmartDelete floating panel at 2x Retina for automated visual verification.
    func capturePanelSnapshot(
        candidate: SmartDeleteCandidate,
        source: SmartDeleteDetectionSource,
        appearance: AppAppearance,
        allowlist: UninstallPathAllowlist,
        to path: String
    ) {
        let scheme: ColorScheme = (appearance == .light) ? .light : .dark
        let palette = MolePalette(colorScheme: scheme)

        let canvas = ZStack {
            MoleCanvasBackground()
            SmartDeletePanelView(
                candidate: candidate,
                source: source,
                allowlist: allowlist,
                coordinator: CompositeTrashCoordinator(),
                autoConfirmDummy: false,
                onLater: {},
                onIgnoreApp: { _ in },
                onTrashCompleted: { _ in }
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.45), radius: 28, x: 0, y: 12)
            .padding(32)
        }
        .frame(width: 640, height: 590)
        .environment(\.colorScheme, scheme)
        .environment(\.moleStaticSnapshotMode, true)
        .preferredColorScheme(scheme)

        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 2.0
        renderer.proposedSize = ProposedViewSize(width: 640, height: 590)
        if let cgImage = renderer.cgImage {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            if let png = rep.representation(using: .png, properties: [:]) {
                let url = URL(fileURLWithPath: path)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? png.write(to: url)
            }
        }
    }
    #endif
}

// MARK: - SmartDelete Floating Panel View

struct SmartDeletePanelView: View {
    @Environment(\.colorScheme) private var colorScheme

    let candidate: SmartDeleteCandidate
    let source: SmartDeleteDetectionSource
    let allowlist: UninstallPathAllowlist
    let coordinator: CompositeTrashCoordinator
    let restorer: TrashRestoring
    let trashEmptier: TrashEmptying
    let fallbackTrashBytes: Int64?
    let fallbackTrashIsApprox: Bool
    let autoConfirmDummy: Bool
    let onLater: () -> Void
    let onIgnoreApp: (String) -> Void
    let onBeforeUndoRestore: (String, String?) -> Void
    let onOpenFullDiskAccessSettings: () -> Void
    let onTrashEmptied: (TrashEmptyResult) -> Void
    let onTrashCompleted: (TrashRemovalResult) -> Void

    @State private var selectedFileIDs: Set<String>
    @State private var pendingConfirmation: DestructiveConfirmationRequest?
    @State private var isTrashing = false
    @State private var isUndoing = false
    @State private var trashResult: TrashRemovalResult?
    @State private var restoreResult: TrashRestoreResult?
    @State private var showingEmptyTrashSheet = false
    @State private var emptyTrashSummary: TrashSummary?
    @State private var isInspectingTrash = false
    @State private var isEmptyingTrash = false
    @State private var trashEmptyResult: TrashEmptyResult?
    @State private var didAutoConfirm = false

    init(
        candidate: SmartDeleteCandidate,
        source: SmartDeleteDetectionSource,
        allowlist: UninstallPathAllowlist,
        coordinator: CompositeTrashCoordinator,
        restorer: TrashRestoring = LiveTrashRestorer(),
        trashEmptier: TrashEmptying = LiveTrashEmptier(),
        fallbackTrashBytes: Int64? = nil,
        fallbackTrashIsApprox: Bool = false,
        autoConfirmDummy: Bool = false,
        onLater: @escaping () -> Void,
        onIgnoreApp: @escaping (String) -> Void,
        onBeforeUndoRestore: @escaping (String, String?) -> Void = { _, _ in },
        onOpenFullDiskAccessSettings: @escaping () -> Void = {},
        onTrashEmptied: @escaping (TrashEmptyResult) -> Void = { _ in },
        onTrashCompleted: @escaping (TrashRemovalResult) -> Void
    ) {
        self.candidate = candidate
        self.source = source
        self.allowlist = allowlist
        self.coordinator = coordinator
        self.restorer = restorer
        self.trashEmptier = trashEmptier
        self.fallbackTrashBytes = fallbackTrashBytes
        self.fallbackTrashIsApprox = fallbackTrashIsApprox
        self.autoConfirmDummy = autoConfirmDummy
        self.onLater = onLater
        self.onIgnoreApp = onIgnoreApp
        self.onBeforeUndoRestore = onBeforeUndoRestore
        self.onOpenFullDiskAccessSettings = onOpenFullDiskAccessSettings
        self.onTrashEmptied = onTrashEmptied
        self.onTrashCompleted = onTrashCompleted
        self._selectedFileIDs = State(initialValue: candidate.report.defaultSelectedIDs)
    }

    private var app: InstalledApp { candidate.report.app }

    private var selectedFiles: [RelatedFile] {
        candidate.report.relatedFiles.filter { selectedFileIDs.contains($0.id) && $0.isSelectable }
    }

    private var selectedBytes: Int64 {
        selectedFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    private var selectedAdminCount: Int {
        selectedFiles.filter(\.needsAdmin).count
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .top, spacing: 12) {
                SquircleIcon(
                    symbol: "sparkles.rectangle.stack.fill",
                    colors: [Color(hex: 0x373AAA), Color(hex: 0x3DD6F5)],
                    size: 44,
                    iconScale: 0.48
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("检测到你删除了「\(app.name)」，发现 \(candidate.leftoverCount) 项残留文件 · 共 \(ByteSizeParser.formatDecimal(candidate.leftoverBytes))")
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Text(app.bundleIdentifier == "unknown" ? "未知 Bundle ID" : app.bundleIdentifier)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.accentCyan)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(source == .trashDirectory ? "来源：废纸篓监听" : "来源：目录快照检测")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(palette.bgSubtleSurface))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Post-trash Result Card replaces the leftover checklist (no stale list of deleted files!)
            if let result = trashResult {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: result.hasPartialFailure ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(result.hasPartialFailure ? palette.review : palette.safe)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已将 \(result.trashedPaths.count) 项残留移至废纸篓 · 释放 \(ByteSizeParser.formatDecimal(result.freedBytes))")
                                .font(.system(size: 13.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textPrimary)
                            Text("已移入废纸篓的项目可随时点击下方「撤销」还原，或「在废纸篓中显示」。")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textSecondary)
                        }
                        Spacer()
                    }

                    if let restore = restoreResult {
                        HStack(spacing: 6) {
                            Image(systemName: restore.isFullSuccess ? "arrow.uturn.backward.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(restore.isFullSuccess ? palette.safe : palette.review)
                            Text(
                                restore.isFullSuccess
                                    ? "已撤销并还原 \(restore.restoredPaths.count) 项残留至原路径"
                                    : "已还原 \(restore.restoredPaths.count) 项，\(restore.failures.count) 项未能还原"
                            )
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 9).fill(palette.bgCard))
                    }

                    if let emptyRes = trashEmptyResult {
                        HStack(spacing: 6) {
                            Image(systemName: emptyRes.isFullSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(emptyRes.isFullSuccess ? palette.safe : palette.review)
                            Text(emptyRes.summaryToastMessage)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(2)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 9).fill(palette.bgCard))
                    }

                    MoleScrollContainer {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(result.itemResults) { item in
                                HStack(spacing: 6) {
                                    Text(item.outcome.statusBadge)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(badgeColor(for: item.outcome, palette: palette))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(badgeColor(for: item.outcome, palette: palette).opacity(0.14)))
                                    Text(abbreviateHomePath(item.path))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text(ByteSizeParser.formatDecimal(item.sizeBytes))
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.textSecondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.bgCard.opacity(0.65)))
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 200)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(palette.cardBorder, lineWidth: 1)
                            )
                    )
                }
            } else {
                // Grouped Related Files Checklist
                MoleScrollContainer {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(candidate.report.groupedFiles) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: group.category.symbol)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(palette.accentCyan)
                                    Text(group.category.displayName)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                    Text("(\(group.files.count))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.textMuted)
                                    Spacer()
                                    Text(ByteSizeParser.formatDecimal(group.totalBytes))
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.textSecondary)
                                }

                                ForEach(group.files) { file in
                                    leftoverRow(file: file, palette: palette)
                                }
                            }
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 270)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 1)
                        )
                )
            }

            Divider().overlay(palette.cardBorder)

            // Footer: Selection summary / Post-Trash Result Actions
            if let result = trashResult {
                let trashWasEmptied = trashEmptyResult?.isFullSuccess == true
                HStack(alignment: .center, spacing: 8) {
                    Button {
                        let urls = result.trashURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
                        if !urls.isEmpty {
                            NSWorkspace.shared.activateFileViewerSelecting(urls)
                        }
                    } label: {
                        Label("在废纸篓中显示", systemImage: "trash")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                    .disabled(!result.canRevealInTrash || trashWasEmptied)

                    Button {
                        performUndo(result: result)
                    } label: {
                        Label(isUndoing ? "正在还原…" : "撤销", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                    .disabled(!result.canUndo || isUndoing || restoreResult?.isFullSuccess == true || trashWasEmptied)

                    if !result.trashedPaths.isEmpty && restoreResult?.isFullSuccess != true && !trashWasEmptied {
                        Button {
                            openEmptyTrashSheet()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "trash.slash")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("清空废纸篓…")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(palette.accentOrange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7.5)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(palette.accentOrange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(palette.accentOrange.opacity(0.38), lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .disabled(isEmptyingTrash)
                    }

                    Spacer(minLength: 6)

                    Button("完成") {
                        onLater()
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .fixedSize()
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已勾选移至废纸篓（可恢复）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.textSecondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(ByteSizeParser.formatDecimal(selectedBytes))
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(selectedFiles.isEmpty ? palette.textMuted : palette.accentCyan)
                            Text("共 \(selectedFiles.count) 项")
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                        }
                    }

                    Spacer(minLength: 6)

                    Button("忽略此应用") {
                        onIgnoreApp(app.bundleIdentifier)
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                    .disabled(app.bundleIdentifier == "unknown" || app.bundleIdentifier.isEmpty)

                    Button("稍后") {
                        onLater()
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Button {
                        if let req = buildConfirmationRequest() {
                            pendingConfirmation = req
                        }
                    } label: {
                        Label(isTrashing ? "处理中…" : "移至废纸篓…", systemImage: "trash.fill")
                    }
                    .buttonStyle(DestructiveGradientButtonStyle())
                    .fixedSize()
                    .disabled(selectedFiles.isEmpty || isTrashing)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(palette.bgCardElevated)
        .sheet(item: $pendingConfirmation) { request in
            ConfirmationSheetView(request: request) {
                executeTrashRemoval()
            }
            .preferredColorScheme(colorScheme)
        }
        .sheet(isPresented: $showingEmptyTrashSheet) {
            EmptyTrashConfirmationSheet(
                summary: emptyTrashSummary,
                isInspecting: isInspectingTrash,
                isEmptying: isEmptyingTrash,
                onOpenFullDiskAccessSettings: onOpenFullDiskAccessSettings,
                onCancel: {
                    showingEmptyTrashSheet = false
                },
                onConfirmEmptyTrash: {
                    executeEmptyTrash()
                }
            )
            .preferredColorScheme(colorScheme)
        }
        .task {
            #if DEBUG
            if autoConfirmDummy && !didAutoConfirm {
                didAutoConfirm = true
                let candidatePaths = selectedFiles.map(\.path)
                guard DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: candidatePaths) else {
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
                executeTrashRemoval()
            }
            #endif
        }
    }

    private func leftoverRow(file: RelatedFile, palette: MolePalette) -> some View {
        let canToggle = file.isSelectable && trashResult == nil
        let isChecked = canToggle && selectedFileIDs.contains(file.id)

        return HStack(spacing: 8) {
            Button {
                guard canToggle else { return }
                if selectedFileIDs.contains(file.id) {
                    selectedFileIDs.remove(file.id)
                } else {
                    selectedFileIDs.insert(file.id)
                }
            } label: {
                Image(systemName: isChecked ? "checkmark.square.fill" : (canToggle ? "square" : "lock.square"))
                    .font(.system(size: 15))
                    .foregroundStyle(isChecked ? palette.accentCyan : (file.needsAdmin ? palette.review : palette.textMuted))
            }
            .buttonStyle(.plain)
            .disabled(!canToggle)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(file.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    if file.needsAdmin {
                        Text("需要管理员授权")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.review)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.review.opacity(0.15)))
                    }
                }
                Text(abbreviateHomePath(file.path))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            Text(file.sizeDisplay)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isChecked ? palette.accentEnd.opacity(0.12) : palette.bgCard.opacity(0.6))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard canToggle else { return }
            if selectedFileIDs.contains(file.id) {
                selectedFileIDs.remove(file.id)
            } else {
                selectedFileIDs.insert(file.id)
            }
        }
    }

    private func buildConfirmationRequest() -> DestructiveConfirmationRequest? {
        let files = selectedFiles
        guard !files.isEmpty else { return nil }
        let totalDisplay = ByteSizeParser.formatDecimal(selectedBytes)
        let adminCount = selectedAdminCount
        let itemsDisplay = files.map { file in
            let adminTag = file.needsAdmin ? " [需管理员授权]" : ""
            return "[\(file.category.displayName)] \(abbreviateHomePath(file.path)) · \(file.sizeDisplay)\(adminTag)"
        }
        return DestructiveConfirmationRequest(
            title: "确认清理「\(app.name)」的 \(files.count) 项残留？",
            subtitle: "将把已勾选的残留文件移入系统废纸篓，随时可从废纸篓恢复",
            commandDisplay: adminCount > 0
                ? "macOS Finder / NSWorkspace 移至废纸篓（\(files.count) 项，含 \(adminCount) 项管理员授权）"
                : "macOS Finder / FileManager 移至废纸篓（\(files.count) 项 · 安全白名单校验）",
            arguments: [],
            estimatedBytes: selectedBytes,
            estimatedDisplay: totalDisplay,
            categories: itemsDisplay,
            deletionBehavior: .trash,
            confirmButtonLabel: "移至废纸篓（\(files.count) 项）",
            warningNote: "所有勾选残留均仅移至系统废纸篓（绝不执行 rm 永久删除），且严格限制在允许的资料库安全白名单内。",
            adminAuthorizedCount: adminCount
        )
    }

    private func executeTrashRemoval() {
        let targets = selectedFiles
        guard !targets.isEmpty else { return }
        isTrashing = true
        Task {
            let result = await coordinator.moveToTrash(items: targets, allowlist: allowlist)
            trashResult = result
            isTrashing = false
            onTrashCompleted(result)
        }
    }

    private func performUndo(result: TrashRemovalResult) {
        guard result.canUndo, !isUndoing else { return }
        isUndoing = true
        onBeforeUndoRestore(app.path, app.bundleIdentifier)
        Task {
            let restored = await restorer.restore(records: result.trashedRecords, allowlist: allowlist)
            restoreResult = restored
            isUndoing = false
        }
    }

    private func openEmptyTrashSheet() {
        guard !isEmptyingTrash else { return }
        showingEmptyTrashSheet = true
        isInspectingTrash = true
        emptyTrashSummary = nil
        let emptier = self.trashEmptier
        let fbBytes = fallbackTrashBytes
        let fbApprox = fallbackTrashIsApprox
        Task {
            let summary = await emptier.inspectTrash(fallbackStatusBytes: fbBytes, fallbackIsApprox: fbApprox)
            emptyTrashSummary = summary
            isInspectingTrash = false
        }
    }

    private func executeEmptyTrash() {
        guard !isEmptyingTrash else { return }
        isEmptyingTrash = true
        let emptier = self.trashEmptier
        Task {
            let result = await emptier.emptyTrash()
            isEmptyingTrash = false
            showingEmptyTrashSheet = false
            trashEmptyResult = result
            onTrashEmptied(result)
        }
    }

    private func abbreviateHomePath(_ path: String) -> String {
        let home = allowlist.homeDirectory
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    private func badgeColor(for outcome: TrashItemOutcome, palette: MolePalette) -> Color {
        switch outcome {
        case .trashed: return palette.safe
        case .cancelled: return palette.review
        case .skipped: return palette.textSecondary
        case .failed: return palette.accentOrange
        }
    }
}
