import CryptoKit
import Darwin
import Foundation

public struct FolderScanSummary: Equatable, Sendable {
    public var scannedFiles: Int
    public var indexedItems: Int
    public var skippedUnchanged: Int
}

/// Watches configured folders (default ~/Downloads) on a background utility queue
/// and indexes supported files into SQLiteStore when they change.
public final class FolderWatcher: @unchecked Sendable {
    private let store: SQLiteStore
    private let queue = DispatchQueue(label: "com.nearhand.folder-watcher", qos: .utility)
    private var sources: [DispatchSourceFileSystemObject] = []
    private var descriptors: [Int32] = []
    private var pendingWorkItem: DispatchWorkItem?
    private let maxFileBytes: Int64 = 25 * 1024 * 1024

    public var folders: [URL]
    public var onScanCompleted: ((FolderScanSummary) -> Void)?

    public init(store: SQLiteStore, folders: [URL]) {
        self.store = store
        self.folders = folders
    }

    deinit {
        stop()
    }

    public func start() {
        stop()
        for folder in folders {
            let fd = open(folder.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            descriptors.append(fd)
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete],
                queue: queue
            )
            source.setEventHandler { [weak self] in
                self?.scheduleDebouncedScan()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            sources.append(source)
        }
        queue.async { [weak self] in
            guard let self else { return }
            let summary = self.scanAll()
            self.onScanCompleted?(summary)
        }
    }

    public func stop() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
        descriptors.removeAll()
    }

    private func scheduleDebouncedScan() {
        pendingWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let summary = self.scanAll()
            self.onScanCompleted?(summary)
        }
        pendingWorkItem = work
        queue.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    @discardableResult
    public func scanAll() -> FolderScanSummary {
        var scanned = 0
        var indexed = 0
        var skipped = 0
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .isDirectoryKey]

        for folder in folders {
            let sourceKind: MemorySource = folder.lastPathComponent.lowercased() == "documents" ? .documents : .downloads
            let files = collectFiles(in: folder, maxDepth: 1, fm: fm, keys: keys)
            for fileURL in files {
                let ext = fileURL.pathExtension.lowercased()
                guard DocumentExtractor.supportedExtensions.contains(ext) else { continue }
                guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true
                else { continue }
                let size = Int64(values.fileSize ?? 0)
                guard size > 0, size <= maxFileBytes else { continue }

                scanned += 1
                let hash = fingerprint(for: fileURL, size: size, mtime: values.contentModificationDate ?? Date())
                if store.contentHash(forFilePath: fileURL.path) == hash {
                    skipped += 1
                    continue
                }

                let text = DocumentExtractor.extractText(from: fileURL)
                let items = DocumentExtractor.extractItems(
                    fromText: text,
                    fileURL: fileURL,
                    source: sourceKind,
                    updatedAt: values.contentModificationDate ?? Date()
                )
                try? store.deleteByFilePath(fileURL.path)
                for item in items {
                    do {
                        try store.upsert(item, searchableBody: text, contentHash: hash)
                        indexed += 1
                    } catch {
                        continue
                    }
                }
            }
        }
        return FolderScanSummary(scannedFiles: scanned, indexedItems: indexed, skippedUnchanged: skipped)
    }

    private func collectFiles(in root: URL, maxDepth: Int, fm: FileManager, keys: [URLResourceKey]) -> [URL] {
        var result: [URL] = []
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return result
        }
        for child in children {
            let name = child.lastPathComponent
            if name.hasPrefix(".") || name.hasSuffix(".crdownload") || name.hasSuffix(".download")
                || name.hasSuffix(".part") || name.hasSuffix(".tmp")
            {
                continue
            }
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                result.append(child)
            } else if values?.isDirectory == true && maxDepth > 0 {
                result.append(contentsOf: collectFiles(in: child, maxDepth: maxDepth - 1, fm: fm, keys: keys))
            }
        }
        return result
    }

    private func fingerprint(for url: URL, size: Int64, mtime: Date) -> String {
        var prefix = Data()
        if let handle = try? FileHandle(forReadingFrom: url) {
            prefix = (try? handle.read(upToCount: 4096)) ?? Data()
            try? handle.close()
        }
        var hasher = SHA256()
        hasher.update(data: Data("\(size):\(Int64(mtime.timeIntervalSince1970)):".utf8))
        hasher.update(data: prefix)
        return hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
