import AppKit
import Observation
import WebKit
import os

/// Retains transfers independently of the WebView's window hosts.
@MainActor
@Observable
final class DownloadCenter: NSObject, WKDownloadDelegate {
    struct Entry: Identifiable {
        let id: UUID
        var filename: String
        var status: Status
    }

    enum Status: Equatable {
        case downloading(Double?)
        case cancelling
        case finished(URL)
        case failed(String)
        case cancelled

        var isActive: Bool {
            switch self {
            case .downloading, .cancelling: true
            case .finished, .failed, .cancelled: false
            }
        }
    }

    private(set) var downloads: [Entry] = []
    private(set) var hasActiveDownloads = false

    var activeFractionCompleted: Double? {
        var sum = 0.0
        var count = 0
        for entry in downloads where entry.status.isActive {
            guard case .downloading(let fraction?) = entry.status else { return nil }
            sum += fraction
            count += 1
        }
        return count == 0 ? nil : sum / Double(count)
    }

    @ObservationIgnored private var active: [ObjectIdentifier: Transfer] = [:]
    @ObservationIgnored private var reservedFilenames: Set<String> = []
    @ObservationIgnored private let progressUpdatePending = OSAllocatedUnfairLock(initialState: false)
    private static let historyLimit = 20

    private final class Transfer {
        let id = UUID()
        let download: WKDownload
        let progress: Progress
        var observations: [NSKeyValueObservation] = []
        var destination: URL?
        var cancellationRequested = false

        @MainActor
        init(download: WKDownload) {
            self.download = download
            progress = download.progress
        }
    }

    func track(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard active[key] == nil else { return }
        let transfer = Transfer(download: download)
        active[key] = transfer
        download.delegate = self
        downloads.insert(
            Entry(
                id: transfer.id,
                filename: Self.safeFilename(download.originalRequest?.url?.lastPathComponent ?? ""),
                status: .downloading(Self.fraction(for: transfer.progress))
            ),
            at: 0
        )
        if !hasActiveDownloads { hasActiveDownloads = true }

        // Progress notifies on its producer's thread. Coalesce progress events
        // into one pending main-thread update even during concurrent transfers.
        let updatePending = progressUpdatePending
        let scheduleUpdate: @Sendable () -> Void = { [weak self] in
            let shouldSchedule = updatePending.withLock { pending in
                guard !pending else { return false }
                pending = true
                return true
            }
            guard shouldSchedule else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                updatePending.withLock { $0 = false }
                self?.refreshProgress()
            }
        }
        transfer.observations = [
            transfer.progress.observe(\.fractionCompleted) { _, _ in scheduleUpdate() },
            transfer.progress.observe(\.totalUnitCount) { _, _ in scheduleUpdate() }
        ]
    }

    func cancel(_ id: Entry.ID) {
        guard let transfer = active.values.first(where: { $0.id == id }),
              !transfer.cancellationRequested else { return }
        transfer.cancellationRequested = true
        updateEntry(id) { $0.status = .cancelling }
        let key = ObjectIdentifier(transfer.download)
        transfer.download.cancel { [weak self] _ in
            guard let self, active[key]?.id == id else { return }
            finish(key, status: .cancelled)
        }
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let key = ObjectIdentifier(download)
        guard let transfer = active[key], !transfer.cancellationRequested else {
            completionHandler(nil)
            return
        }
        if let destination = transfer.destination {
            completionHandler(destination)
            return
        }

        let directory: URL
        do {
            directory = try FileManager.default.url(
                for: .downloadsDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        } catch {
            updateEntry(transfer.id) { $0.filename = Self.safeFilename(suggestedFilename) }
            finish(key, status: .failed("Couldn’t open the Downloads folder. \(error.localizedDescription)"))
            completionHandler(nil)
            return
        }

        let destination = Self.availableDestination(
            for: suggestedFilename,
            in: directory,
            reservedFilenameKeys: reservedFilenames
        )
        transfer.destination = destination
        reservedFilenames.insert(Self.reservationKey(destination.lastPathComponent))
        updateEntry(transfer.id) { $0.filename = destination.lastPathComponent }
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        if let destination = active[key]?.destination {
            finish(key, status: .finished(destination))
        } else {
            finish(key, status: .failed("The download finished without a destination."))
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        guard let transfer = active[key] else { return }
        let status: Status = transfer.cancellationRequested ? .cancelled : .failed(error.localizedDescription)
        finish(key, status: status)
    }

    private func finish(_ key: ObjectIdentifier, status: Status) {
        guard let transfer = active.removeValue(forKey: key) else { return }
        transfer.observations.forEach { $0.invalidate() }
        if let filename = transfer.destination?.lastPathComponent {
            reservedFilenames.remove(Self.reservationKey(filename))
        }
        var entries = downloads
        if let index = entries.firstIndex(where: { $0.id == transfer.id }) {
            var entry = entries.remove(at: index)
            entry.status = status
            entries.insert(entry, at: 0)
        }
        Self.trimHistory(&entries)
        downloads = entries
        if active.isEmpty { hasActiveDownloads = false }
    }

    private func updateEntry(_ id: Entry.ID, update: (inout Entry) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        update(&downloads[index])
    }

    private func refreshProgress() {
        let fractions = Dictionary(uniqueKeysWithValues: active.values.map { transfer in
            (transfer.id, Self.fraction(for: transfer.progress))
        })
        var entries = downloads
        var changed = false
        for index in entries.indices {
            let entry = entries[index]
            guard case .downloading(let previous) = entry.status,
                  let fraction = fractions[entry.id], previous != fraction else { continue }
            entries[index].status = .downloading(fraction)
            changed = true
        }
        if changed { downloads = entries }
    }

    private static func fraction(for progress: Progress) -> Double? {
        guard progress.totalUnitCount > 0, !progress.isIndeterminate else { return nil }
        return min(max(progress.fractionCompleted, 0), 1)
    }

    static func trimHistory(_ entries: inout [Entry]) {
        var terminalCount = 0
        entries.removeAll { entry in
            guard !entry.status.isActive else { return false }
            terminalCount += 1
            return terminalCount > historyLimit
        }
    }

    nonisolated static func availableDestination(
        for suggestedFilename: String,
        in directory: URL,
        reservedFilenameKeys: Set<String> = []
    ) -> URL {
        let filename = safeFilename(suggestedFilename)
        let baseURL = directory.appendingPathComponent(filename, isDirectory: false)
        let stem = baseURL.deletingPathExtension().lastPathComponent
        let pathExtension = baseURL.pathExtension
        var destination = baseURL
        var counter = 1

        while reservedFilenameKeys.contains(reservationKey(destination.lastPathComponent)) ||
                (try? FileManager.default.attributesOfItem(atPath: destination.path)) != nil {
            let suffix = pathExtension.isEmpty ? "" : ".\(pathExtension)"
            destination = directory.appendingPathComponent("\(stem) (\(counter))\(suffix)", isDirectory: false)
            counter += 1
        }
        return destination
    }

    private nonisolated static func safeFilename(_ suggestedFilename: String) -> String {
        let path = suggestedFilename.replacingOccurrences(of: "\\", with: "/")
        let name = (path as NSString).lastPathComponent.replacingOccurrences(of: "\0", with: "")
        return ["", ".", "..", "/"].contains(name) ? "Download" : name
    }

    nonisolated static func reservationKey(_ filename: String) -> String {
        filename.precomposedStringWithCanonicalMapping.lowercased()
    }
}
