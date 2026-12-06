import CoreServices
import Darwin
import Foundation
import os

// MARK: - FSEvents History Replay Reader (Stage p17)

public struct FSEventsReplayResult: Sendable, Equatable {
    public let isAvailable: Bool
    /// When `true`, history could not be reliably replayed (UUID mismatch, wrapped IDs,
    /// kernel/user dropped events, or timeout) — caller should fall back to mtime walk.
    public let requiresFallbackWalk: Bool
    /// Specific directories reported as changed since `sinceEventID`.
    public let changedDirectories: Set<String>
    /// Directories whose entire subtrees must be rescanned (`MustScanSubDirs` / `RootChanged`).
    public let mustScanSubtrees: Set<String>
    /// Latest volume FSEvents ID captured for the next incremental cursor.
    public let latestEventID: UInt64
    /// Current FSEvents volume UUID string.
    public let volumeUUID: String?

    public init(
        isAvailable: Bool,
        requiresFallbackWalk: Bool,
        changedDirectories: Set<String> = [],
        mustScanSubtrees: Set<String> = [],
        latestEventID: UInt64 = 0,
        volumeUUID: String? = nil
    ) {
        self.isAvailable = isAvailable
        self.requiresFallbackWalk = requiresFallbackWalk
        self.changedDirectories = changedDirectories
        self.mustScanSubtrees = mustScanSubtrees
        self.latestEventID = latestEventID
        self.volumeUUID = volumeUUID
    }
}

public protocol FSEventsHistoryReading: Sendable {
    func currentCursor(forPath path: String, device: UInt64) -> (uuid: String?, eventID: UInt64)
    func replayChanges(
        rootPath: String,
        device: UInt64,
        storedUUID: String?,
        sinceEventID: UInt64,
        timeoutSeconds: TimeInterval,
        shouldCancel: @escaping @Sendable () -> Bool
    ) -> FSEventsReplayResult
}

/// Live macOS FSEvents history replay reader using `FSEventsCopyUUIDForDevice`,
/// `FSEventsGetCurrentEventId`, and `FSEventStreamCreate(..., sinceWhen:, kFSEventStreamCreateFlagNone)`.
public struct LiveFSEventsHistoryReader: FSEventsHistoryReading {
    public init() {}

    public func currentCursor(forPath path: String, device: UInt64) -> (uuid: String?, eventID: UInt64) {
        let dev = dev_t(Int32(truncatingIfNeeded: Int64(bitPattern: device)))
        let uuidStr: String? = FSEventsCopyUUIDForDevice(dev).map { cfUUID in
            CFUUIDCreateString(kCFAllocatorDefault, cfUUID) as String
        }
        let currentID = FSEventsGetCurrentEventId()
        return (uuidStr, currentID)
    }

    private final class ReplayBox: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        let rootPath: String
        let lock = OSAllocatedUnfairLock(initialState: State())

        struct State {
            var historyDone = false
            var requiresFallback = false
            var changedDirs: Set<String> = []
            var mustScanSubtrees: Set<String> = []
        }

        init(rootPath: String) {
            self.rootPath = rootPath
        }
    }

    public func replayChanges(
        rootPath rawRoot: String,
        device: UInt64,
        storedUUID: String?,
        sinceEventID: UInt64,
        timeoutSeconds: TimeInterval = 5.0,
        shouldCancel: @escaping @Sendable () -> Bool
    ) -> FSEventsReplayResult {
        let normRoot = NativeDiskScanTree.normalizePath(rawRoot)
        let cursor = currentCursor(forPath: normRoot, device: device)

        guard let currentUUID = cursor.uuid,
              let storedUUID,
              !storedUUID.isEmpty,
              currentUUID == storedUUID,
              sinceEventID > 0,
              cursor.eventID >= sinceEventID
        else {
            return FSEventsReplayResult(
                isAvailable: cursor.uuid != nil,
                requiresFallbackWalk: true,
                latestEventID: cursor.eventID,
                volumeUUID: cursor.uuid
            )
        }

        // Fast path: the volume's global event counter has not advanced at all.
        if cursor.eventID == sinceEventID {
            return FSEventsReplayResult(
                isAvailable: true,
                requiresFallbackWalk: false,
                changedDirectories: [],
                mustScanSubtrees: [],
                latestEventID: cursor.eventID,
                volumeUUID: currentUUID
            )
        }

        let box = ReplayBox(rootPath: normRoot)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info else { return }
            let box = Unmanaged<ReplayBox>.fromOpaque(info).takeUnretainedValue()
            let cPaths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)

            var parsedEvents: [(path: String, flags: FSEventStreamEventFlags)] = []
            parsedEvents.reserveCapacity(numEvents)
            for i in 0 ..< numEvents {
                let flags = eventFlags[i]
                let path = String(cString: cPaths[i])
                parsedEvents.append((path, flags))
            }

            let eventsToApply = parsedEvents
            let shouldSignal: Bool = box.lock.withLock { state in
                guard !state.historyDone else { return false }
                for event in eventsToApply {
                    let flags = event.flags
                    if (flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)) != 0 {
                        state.historyDone = true
                        return true
                    }
                    if (flags & FSEventStreamEventFlags(
                        kFSEventStreamEventFlagEventIdsWrapped
                        | kFSEventStreamEventFlagKernelDropped
                        | kFSEventStreamEventFlagUserDropped
                    )) != 0 {
                        state.requiresFallback = true
                        continue
                    }

                    let normalized = WholeVolumeScanPolicy.normalizeFSEventPath(
                        event.path,
                        forScanRoot: box.rootPath
                    )

                    if (flags & FSEventStreamEventFlags(
                        kFSEventStreamEventFlagMustScanSubDirs
                        | kFSEventStreamEventFlagRootChanged
                        | kFSEventStreamEventFlagMount
                        | kFSEventStreamEventFlagUnmount
                    )) != 0 {
                        state.mustScanSubtrees.insert(normalized)
                    } else {
                        state.changedDirs.insert(normalized)
                    }
                }
                return false
            }
            if shouldSignal {
                box.semaphore.signal()
            }
        }

        // Plain C-string array callback with kFSEventStreamCreateFlagNone per Requirement 3.
        let pathsToWatch = [normRoot] as CFArray
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            sinceEventID,
            0.0,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)
        ) else {
            return FSEventsReplayResult(
                isAvailable: false,
                requiresFallbackWalk: true,
                latestEventID: cursor.eventID,
                volumeUUID: currentUUID
            )
        }

        let queue = DispatchQueue(label: "com.wszf.MoleGUI.fsevents.replay", qos: .userInitiated)
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return FSEventsReplayResult(
                isAvailable: false,
                requiresFallbackWalk: true,
                latestEventID: cursor.eventID,
                volumeUUID: currentUUID
            )
        }

        // Wait cooperatively in short slices so cancellation responds quickly.
        let deadline = CFAbsoluteTimeGetCurrent() + max(0.5, timeoutSeconds)
        var finished = false
        while !finished && !shouldCancel() && CFAbsoluteTimeGetCurrent() < deadline {
            if box.semaphore.wait(timeout: .now() + .milliseconds(50)) == .success {
                finished = true
            }
        }

        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)

        // Drain serial callback queue so `box` is guaranteed no longer referenced after this scope.
        queue.sync {}

        let finalState = box.lock.withLock { $0 }
        if !finished || !finalState.historyDone || finalState.requiresFallback || shouldCancel() {
            return FSEventsReplayResult(
                isAvailable: true,
                requiresFallbackWalk: true,
                latestEventID: cursor.eventID,
                volumeUUID: currentUUID
            )
        }

        return FSEventsReplayResult(
            isAvailable: true,
            requiresFallbackWalk: false,
            changedDirectories: finalState.changedDirs,
            mustScanSubtrees: finalState.mustScanSubtrees,
            latestEventID: cursor.eventID,
            volumeUUID: currentUUID
        )
    }
}
