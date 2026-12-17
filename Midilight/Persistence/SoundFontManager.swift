import CryptoKit
import Foundation
import Observation

public enum SoundFontDownloadState: Equatable, Sendable {
    case idle
    case downloading(progress: Double)
    case verifying
    case installed
    case failed(String)
}

/// Manages curated SoundFont catalog downloads from GitHub Releases
/// with progress reporting, cancellation, SHA-256 verification, and archive extraction.
@Observable
@MainActor
public final class SoundFontManager: NSObject {
    public private(set) var catalogEntries: [SoundFontCatalogEntry] = []
    public private(set) var downloadStates: [String: SoundFontDownloadState] = [:]

    @ObservationIgnored private let registry: AssetRegistry
    @ObservationIgnored private var activeTasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var taskEntryMap: [Int: SoundFontCatalogEntry] = [:]
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public static let remoteCatalogURL = URL(string: "https://github.com/midilight-audio/soundfonts/releases/latest/download/catalog.json")!

    public init(registry: AssetRegistry) {
        self.registry = registry
        super.init()
        loadBundledCatalog()
        refreshInstalledStates()
    }

    public func loadBundledCatalog() {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Resources/catalog.json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(SoundFontCatalog.self, from: data) else {
            return
        }
        catalogEntries = catalog.entries
    }

    public func refreshInstalledStates() {
        let installedIDs = Set(registry.pianos.map(\.id))
        for entry in catalogEntries {
            if installedIDs.contains(entry.id) {
                downloadStates[entry.id] = .installed
            } else if downloadStates[entry.id] == nil || downloadStates[entry.id] == .installed {
                downloadStates[entry.id] = .idle
            }
        }
    }

    public func refreshRemoteCatalog() async {
        do {
            let (data, response) = try await URLSession.shared.data(from: Self.remoteCatalogURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            let catalog = try JSONDecoder().decode(SoundFontCatalog.self, from: data)
            catalogEntries = catalog.entries
            refreshInstalledStates()
        } catch {
            // Silently fall back to bundled catalog when offline
        }
    }

    public func startDownload(for entry: SoundFontCatalogEntry) {
        guard activeTasks[entry.id] == nil, let url = URL(string: entry.downloadURL) else { return }
        downloadStates[entry.id] = .downloading(progress: 0.0)
        let task = session.downloadTask(with: url)
        activeTasks[entry.id] = task
        taskEntryMap[task.taskIdentifier] = entry
        task.resume()
    }

    public func cancelDownload(for entryID: String) {
        if let task = activeTasks.removeValue(forKey: entryID) {
            taskEntryMap.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        downloadStates[entryID] = .idle
    }

    private func finalizeDownloadedFile(tempURL: URL, entry: SoundFontCatalogEntry) {
        // Move temp file immediately before URLSession deletes it
        let stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent("midilight_sf_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let downloadedFile = stagingDir.appendingPathComponent(URL(string: entry.downloadURL)?.lastPathComponent ?? "\(entry.id).sf2.zip")
            try FileManager.default.moveItem(at: tempURL, to: downloadedFile)

            Task { @MainActor in
                self.downloadStates[entry.id] = .verifying
            }

            // SHA-256 verification (when hash is provided in catalog)
            if !entry.sha256.isEmpty {
                let actualHash = try Self.sha256Hex(of: downloadedFile)
                if actualHash.lowercased() != entry.sha256.lowercased() {
                    throw NSError(domain: "Midilight.Download", code: -2, userInfo: [
                        NSLocalizedDescriptionKey: "SHA-256 checksum mismatch for \(entry.name)."
                    ])
                }
            }

            let targetSFURL = registry.soundFontsDir.appendingPathComponent(entry.soundFontFile)
            let lowerName = downloadedFile.lastPathComponent.lowercased()
            let isArchive = lowerName.hasSuffix(".zip")
                || lowerName.hasSuffix(".7z")
                || lowerName.hasSuffix(".tar.xz")
                || lowerName.hasSuffix(".tar.bz2")
                || lowerName.hasSuffix(".tar.gz")
                || lowerName.hasSuffix(".tgz")
                || lowerName.hasSuffix(".tar")

            if isArchive {
                let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

                // macOS bsdtar natively supports .zip, .7z, .tar.xz, .tar.bz2, .tar.gz
                let tarResult = Self.runExtractor(
                    executable: "/usr/bin/tar",
                    arguments: ["-xf", downloadedFile.path, "-C", extractDir.path]
                )
                if tarResult.status != 0 && lowerName.hasSuffix(".zip") {
                    let dittoResult = Self.runExtractor(
                        executable: "/usr/bin/ditto",
                        arguments: ["-xk", downloadedFile.path, extractDir.path]
                    )
                    guard dittoResult.status == 0 else {
                        throw NSError(domain: "Midilight.Download", code: -3, userInfo: [
                            NSLocalizedDescriptionKey: "Extraction failed: \(dittoResult.stderr.isEmpty ? tarResult.stderr : dittoResult.stderr)"
                        ])
                    }
                } else if tarResult.status != 0 {
                    throw NSError(domain: "Midilight.Download", code: -3, userInfo: [
                        NSLocalizedDescriptionKey: "Extraction failed: \(tarResult.stderr.isEmpty ? "corrupt or unsupported archive" : tarResult.stderr)"
                    ])
                }

                guard let foundSF2 = Self.findFirstSoundFont(in: extractDir) else {
                    throw NSError(domain: "Midilight.Download", code: -4, userInfo: [
                        NSLocalizedDescriptionKey: "No .sf2 or .dls file found in downloaded archive."
                    ])
                }
                if FileManager.default.fileExists(atPath: targetSFURL.path) {
                    try FileManager.default.removeItem(at: targetSFURL)
                }
                try FileManager.default.moveItem(at: foundSF2, to: targetSFURL)
            } else {
                if FileManager.default.fileExists(atPath: targetSFURL.path) {
                    try FileManager.default.removeItem(at: targetSFURL)
                }
                try FileManager.default.moveItem(at: downloadedFile, to: targetSFURL)
            }

            try? FileManager.default.removeItem(at: stagingDir)

            Task { @MainActor in
                do {
                    _ = try self.registry.registerDownloadedPiano(entry: entry, localSoundFontURL: targetSFURL)
                    self.downloadStates[entry.id] = .installed
                } catch {
                    self.downloadStates[entry.id] = .failed(error.localizedDescription)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            Task { @MainActor in
                self.downloadStates[entry.id] = .failed(error.localizedDescription)
            }
        }
    }

    nonisolated private static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 65536)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func runExtractor(executable: String, arguments: [String]) -> (status: Int32, stderr: String) {
        let proc = Process()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, errText)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    nonisolated private static func findFirstSoundFont(in dir: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if ext == "sf2" || ext == "dls" {
                return url
            }
        }
        return nil
    }
}

extension SoundFontManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        let progress: Double = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0.0
        Task { @MainActor in
            if let entry = self.taskEntryMap[taskID] {
                self.downloadStates[entry.id] = .downloading(progress: max(0.0, min(1.0, progress)))
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let code = http.statusCode
            Task { @MainActor in
                guard let entry = self.taskEntryMap.removeValue(forKey: taskID) else { return }
                self.activeTasks.removeValue(forKey: entry.id)
                self.downloadStates[entry.id] = .failed("Download failed (HTTP \(code)).")
            }
            return
        }
        // Copy out synchronously on delegate thread before URLSession deletes `location`
        let tempCopy = FileManager.default.temporaryDirectory.appendingPathComponent("midilight_dl_\(UUID().uuidString)")
        let copySucceeded = (try? FileManager.default.copyItem(at: location, to: tempCopy)) != nil

        Task { @MainActor in
            guard let entry = self.taskEntryMap.removeValue(forKey: taskID) else {
                try? FileManager.default.removeItem(at: tempCopy)
                return
            }
            self.activeTasks.removeValue(forKey: entry.id)
            guard copySucceeded else {
                self.downloadStates[entry.id] = .failed("Could not stage downloaded file.")
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                self.finalizeDownloadedFile(tempURL: tempCopy, entry: entry)
            }
        }
    }

    nonisolated public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let taskID = task.taskIdentifier
        let nsError = error as NSError
        Task { @MainActor in
            guard let entry = self.taskEntryMap.removeValue(forKey: taskID) else { return }
            self.activeTasks.removeValue(forKey: entry.id)
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                self.downloadStates[entry.id] = .idle
            } else {
                self.downloadStates[entry.id] = .failed(error.localizedDescription)
            }
        }
    }
}
