import CloudKit
import OSLog
import SwiftData
import SwiftUI
import UIKit

enum ReadingAnnotationKey: Hashable {
    case note(UUID)
    case highlight(UUID)

    init?(recordName: String) {
        let parts = recordName.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        case "note": self = .note(id)
        case "highlight": self = .highlight(id)
        default: return nil
        }
    }

    var recordName: String {
        switch self {
        case .note(let id): return "note.\(id.uuidString)"
        case .highlight(let id): return "highlight.\(id.uuidString)"
        }
    }
}

@Model
final class ReadingAnnotationDeletion {
    var recordName: String
    var modifiedAt: Date

    init(key: ReadingAnnotationKey, modifiedAt: Date) {
        recordName = key.recordName
        self.modifiedAt = modifiedAt
    }
}

enum ReadingCloudRecord: Codable, Equatable {
    case note(ReadingBackup.Note)
    case highlight(ReadingBackup.Highlight)
    case deleted(Date)

    var modifiedAt: Date {
        switch self {
        case .note(let note): return note.modifiedAt
        case .highlight(let highlight): return highlight.modifiedAt
        case .deleted(let date): return date
        }
    }

    var isDeleted: Bool {
        if case .deleted = self { return true }
        return false
    }

    func isValid(for key: ReadingAnnotationKey) -> Bool {
        switch self {
        case .note(let note):
            return key == .note(note.id) && !note.messageID.isEmpty && !note.section.isEmpty
        case .highlight(let highlight):
            return key == .highlight(highlight.id) && highlight.isValid
        case .deleted:
            return true
        }
    }

    func isNewer(than other: Self) -> Bool {
        if modifiedAt != other.modifiedAt { return modifiedAt > other.modifiedAt }
        return isDeleted && !other.isDeleted
    }
}

@MainActor
enum ReadingCloudMerge {
    static func apply(_ remote: [ReadingAnnotationKey: ReadingCloudRecord],
                      in context: ModelContext) throws -> [ReadingAnnotationKey: ReadingCloudRecord] {
        let notes = try context.fetch(FetchDescriptor<ReadingNote>())
        let highlights = try context.fetch(FetchDescriptor<ReadingHighlight>())
        let deletions = try context.fetch(FetchDescriptor<ReadingAnnotationDeletion>())
        var local: [ReadingAnnotationKey: ReadingCloudRecord] = [:]
        var notesByKey: [ReadingAnnotationKey: ReadingNote] = [:]
        var highlightsByKey: [ReadingAnnotationKey: ReadingHighlight] = [:]
        var deletionsByKey: [ReadingAnnotationKey: [ReadingAnnotationDeletion]] = [:]

        for note in notes {
            let snapshot = ReadingBackup.Note.snapshot(note)
            let key = ReadingAnnotationKey.note(snapshot.id)
            let value = ReadingCloudRecord.note(snapshot)
            if local[key].map({ value.isNewer(than: $0) }) ?? true {
                local[key] = value
                notesByKey[key] = note
            }
        }
        for highlight in highlights {
            let snapshot = ReadingBackup.Highlight.snapshot(highlight)
            let key = ReadingAnnotationKey.highlight(snapshot.id)
            let value = ReadingCloudRecord.highlight(snapshot)
            if local[key].map({ value.isNewer(than: $0) }) ?? true {
                local[key] = value
                highlightsByKey[key] = highlight
            }
        }
        for deletion in deletions {
            guard let key = ReadingAnnotationKey(recordName: deletion.recordName) else { continue }
            deletionsByKey[key, default: []].append(deletion)
            let value = ReadingCloudRecord.deleted(deletion.modifiedAt)
            if local[key].map({ value.isNewer(than: $0) }) ?? true { local[key] = value }
        }

        for (key, value) in remote {
            if let existing = local[key], existing == value || existing.isNewer(than: value) { continue }
            for deletion in deletionsByKey[key, default: []] { context.delete(deletion) }
            switch value {
            case .note(let record):
                if let note = notesByKey[key] {
                    record.apply(to: note)
                } else {
                    context.insert(record.makeModel())
                }
            case .highlight(let record):
                if let highlight = highlightsByKey[key] {
                    record.apply(to: highlight)
                } else {
                    context.insert(record.makeModel())
                }
            case .deleted(let date):
                if let note = notesByKey[key] { context.delete(note) }
                if let highlight = highlightsByKey[key] { context.delete(highlight) }
                context.insert(ReadingAnnotationDeletion(key: key, modifiedAt: date))
            }
        }

        do {
            if context.hasChanges { try context.save() }
        } catch {
            context.rollback()
            throw error
        }

        return local.filter { key, value in
            remote[key].map { value.isNewer(than: $0) } ?? true
        }
    }
}

@MainActor
@Observable
final class ReadingCloudSync {
    private static let enabledKey = "readingCloudSyncEnabled"
    private static let accountKey = "readingCloudSyncAccount"
    private static let lastSyncKey = "readingCloudLastSync"
    private static let containerID = "iCloud.com.CXD.ReadFreshTest"
    private static let recordType = "ReadingAnnotationV1"
    private static let logger = Logger(subsystem: "com.CXD.ReadFreshTest", category: "ReadingCloudSync")

    private(set) var isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
    private(set) var status = "等待同步"
    private(set) var lastSync = UserDefaults.standard.object(forKey: lastSyncKey) as? Date
    private(set) var failureDetails: String?

    @ObservationIgnored private var isForeground = false
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var hasPendingChange = false
    @ObservationIgnored private var retryNotBefore: Date?
    @ObservationIgnored private var changeToken: CKServerChangeToken?
    @ObservationIgnored private var serverRecords: [ReadingAnnotationKey: ServerRecord] = [:]
    @ObservationIgnored private var syncStep: SyncStep = .account

    private let zone = CKRecordZone(zoneName: "ReadFreshReadingAnnotations")

    private struct ServerRecord {
        let record: CKRecord
        let value: ReadingCloudRecord
    }

    private enum SyncError: Error {
        case accountUnavailable
        case differentAccount
        case invalidRecord
    }

    private enum SyncStep: String {
        case account = "檢查 iCloud 帳號"
        case fetch = "讀取雲端資料"
        case createZone = "建立雲端儲存區"
        case merge = "合併本機資料"
        case upload = "上傳筆記與畫重點"
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled {
            requestSync(allowBackgroundCompletion: true)
        } else {
            stop()
            status = "已關閉"
        }
    }

    func setForeground(_ active: Bool) {
        isForeground = active
        if active {
            requestSync()
        } else if backgroundTask != .invalid {
            if scheduled != nil { schedule(after: 0) }
        } else {
            scheduled?.cancel()
            scheduled = nil
        }
    }

    func accountChanged() {
        stop()
        if isEnabled { requestSync() }
    }

    func requestSync(allowBackgroundCompletion: Bool = false) {
        guard isEnabled else { return }
        if allowBackgroundCompletion, backgroundTask == .invalid, (retryNotBefore ?? .distantPast) <= .now {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Sync reading annotations") { [weak self] in
                guard let self else { return }
                scheduled?.cancel()
                scheduled = nil
                worker?.cancel()
                finishBackgroundTask()
            }
        }
        status = "等待同步"
        schedule(after: 0.3)
    }

    private func stop() {
        scheduled?.cancel()
        scheduled = nil
        worker?.cancel()
        hasPendingChange = false
        retryNotBefore = nil
        failureDetails = nil
        clearServerCache()
        finishBackgroundTask()
    }

    private func finishBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func clearServerCache() {
        changeToken = nil
        serverRecords.removeAll()
    }

    private func schedule(after seconds: TimeInterval) {
        guard isEnabled, isForeground || backgroundTask != .invalid else { return }
        guard worker == nil else {
            hasPendingChange = true
            return
        }
        scheduled?.cancel()
        let delay = max(seconds, retryNotBefore?.timeIntervalSinceNow ?? 0)
        scheduled = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
                try Task.checkCancellation()
                self?.startSync()
            } catch {}
        }
    }

    private func startSync() {
        scheduled = nil
        guard isEnabled, isForeground || backgroundTask != .invalid, worker == nil else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            let delay = await run()
            worker = nil
            let needsFollowUp = hasPendingChange && (retryNotBefore ?? .distantPast) <= .now
            hasPendingChange = false
            if !needsFollowUp { finishBackgroundTask() }
            schedule(after: needsFollowUp ? 0.3 : delay)
        }
    }

    private func run() async -> TimeInterval {
        status = "正在同步…"
        syncStep = .account
        do {
            try await synchronize()
            try Task.checkCancellation()
            retryNotBefore = nil
            failureDetails = nil
            if serverRecords.values.contains(where: { !$0.value.isDeleted }) {
                let now = Date.now
                lastSync = now
                UserDefaults.standard.set(now, forKey: Self.lastSyncKey)
                status = "已同步"
            } else {
                lastSync = nil
                UserDefaults.standard.removeObject(forKey: Self.lastSyncKey)
                status = "此 iCloud 帳號尚無 ReadFresh 自動同步資料"
            }
            return 90
        } catch is CancellationError {
            return 30
        } catch {
            guard !Task.isCancelled else { return 30 }
            let failure = error as NSError
            let details = "\(syncStep.rawValue) · \(failure.domain) \(failure.code)"
            failureDetails = details
            Self.logger.error("Sync failed (\(details, privacy: .public)): \(failure.localizedDescription, privacy: .private)")
            switch error {
            case SyncError.accountUnavailable:
                status = "等待可用的 iCloud 帳號"
            case SyncError.differentAccount:
                status = "iCloud 帳號已變更，請切回原帳號"
            case let cloudError as CKError where cloudError.code == .missingEntitlement || cloudError.code == .badContainer:
                status = "iCloud 同步尚未完成設定"
            case let cloudError as CKError where cloudError.code == .networkUnavailable || cloudError.code == .networkFailure:
                status = "等待連線，會自動重試"
            case let cloudError as CKError where cloudError.code == .permissionFailure:
                status = "無法存取 iCloud，請檢查系統設定"
            case let cloudError as CKError where cloudError.code == .quotaExceeded:
                status = "iCloud 空間不足，已保留本機資料"
            case let cloudError as CKError where cloudError.code == .invalidArguments || cloudError.code == .serverRejectedRequest:
                status = syncStep == .upload ? "iCloud 拒絕上傳，已保留本機資料" : "iCloud 拒絕同步要求"
            default:
                status = "同步暫未完成，會自動重試"
            }
            let retryAfter = (error as? CKError)?.retryAfterSeconds ?? 0
            if retryAfter > 0 { retryNotBefore = .now.addingTimeInterval(retryAfter) }
            return (error as? CKError)?.code == .serverRecordChanged ? 2 : 30
        }
    }

    private func synchronize() async throws {
        let cloud = CKContainer(identifier: Self.containerID)
        guard try await cloud.accountStatus() == .available else { throw SyncError.accountUnavailable }
        let account = try await cloud.userRecordID()
        try Task.checkCancellation()
        if let boundAccount = UserDefaults.standard.string(forKey: Self.accountKey),
           boundAccount != account.recordName {
            throw SyncError.differentAccount
        }
        UserDefaults.standard.set(account.recordName, forKey: Self.accountKey)
        let database = cloud.privateCloudDatabase
        syncStep = .fetch
        let hasZone = try await fetch(from: database)
        guard try await cloud.userRecordID() == account else { throw SyncError.differentAccount }
        try Task.checkCancellation()

        syncStep = .merge
        let context = try ReadingAnnotationStore.container.get().mainContext
        if !hasZone {
            // A fresh install with no local data only needs to check for a backup.
            let hasNotes = try context.fetchCount(FetchDescriptor<ReadingNote>()) > 0
            let hasHighlights = try context.fetchCount(FetchDescriptor<ReadingHighlight>()) > 0
            let hasDeletions = try context.fetchCount(FetchDescriptor<ReadingAnnotationDeletion>()) > 0
            guard hasNotes || hasHighlights || hasDeletions else { return }

            syncStep = .createZone
            let result = try await database.modifyRecordZones(saving: [zone], deleting: [])
            guard let saved = result.saveResults[zone.zoneID] else { throw SyncError.invalidRecord }
            _ = try saved.get()
            try Task.checkCancellation()
            // Another device may have created the zone since the first fetch.
            syncStep = .fetch
            try await readChanges(from: database)
            guard try await cloud.userRecordID() == account else { throw SyncError.differentAccount }
            try Task.checkCancellation()
        }
        syncStep = .merge
        let outgoing = Array(try ReadingCloudMerge.apply(serverRecords.mapValues(\.value), in: context))
        syncStep = .upload
        for batchStart in stride(from: 0, to: outgoing.count, by: 25) {
            guard try await cloud.userRecordID() == account else { throw SyncError.differentAccount }
            try Task.checkCancellation()
            let batch = outgoing[batchStart..<min(batchStart + 25, outgoing.count)]
            do {
                try await send(batch, to: database)
            } catch {
                clearServerCache()
                throw error
            }
        }
    }

    private func fetch(from database: CKDatabase) async throws -> Bool {
        do {
            do {
                try await readChanges(from: database)
            } catch let error as CKError where error.code == .changeTokenExpired {
                try Task.checkCancellation()
                clearServerCache()
                try await readChanges(from: database)
            }
            return true
        } catch let error as CKError where error.code == .zoneNotFound {
            try Task.checkCancellation()
            clearServerCache()
            return false
        }
    }

    private func readChanges(from database: CKDatabase) async throws {
        var token = changeToken
        var records = serverRecords
        var more: Bool
        repeat {
            let changes = try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: token)
            try Task.checkCancellation()
            for (recordID, result) in changes.modificationResultsByID {
                guard let key = ReadingAnnotationKey(recordName: recordID.recordName) else { continue }
                let record = try result.get().record
                guard record.recordType == Self.recordType else { continue }
                let data: Data
                if let bytes = record["payload"] as? Data {
                    data = bytes
                } else if let url = (record["asset"] as? CKAsset)?.fileURL {
                    data = try Data(contentsOf: url)
                } else {
                    throw SyncError.invalidRecord
                }
                let value = try JSONDecoder().decode(ReadingCloudRecord.self, from: data)
                guard value.isValid(for: key) else { throw SyncError.invalidRecord }
                records[key] = ServerRecord(record: record, value: value)
            }
            for deletion in changes.deletions {
                if let key = ReadingAnnotationKey(recordName: deletion.recordID.recordName) {
                    records[key] = nil
                }
            }
            token = changes.changeToken
            more = changes.moreComing
        } while more
        serverRecords = records
        changeToken = token
    }

    private func send(_ batch: some Sequence<(key: ReadingAnnotationKey, value: ReadingCloudRecord)>,
                      to database: CKDatabase) async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let encoder = JSONEncoder()
        var values: [CKRecord.ID: (ReadingAnnotationKey, ReadingCloudRecord)] = [:]
        let records = try batch.map { key, value in
            guard value.isValid(for: key) else { throw SyncError.invalidRecord }
            let id = CKRecord.ID(recordName: key.recordName, zoneID: zone.zoneID)
            let record = serverRecords[key]?.record ?? CKRecord(recordType: Self.recordType, recordID: id)
            let data = try encoder.encode(value)
            if data.count > 128 * 1024 {
                try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
                let file = temporaryDirectory.appending(path: key.recordName)
                try data.write(to: file)
                record["asset"] = CKAsset(fileURL: file)
                record["payload"] = nil
            } else {
                record["payload"] = data as NSData
                record["asset"] = nil
            }
            values[id] = (key, value)
            return record
        }
        try Task.checkCancellation()
        let result = try await database.modifyRecords(saving: records, deleting: [],
                                                       savePolicy: .ifServerRecordUnchanged, atomically: false)
        try Task.checkCancellation()
        for (id, entry) in values {
            guard let response = result.saveResults[id] else { throw SyncError.invalidRecord }
            let saved = try response.get()
            serverRecords[entry.0] = ServerRecord(record: saved, value: entry.1)
        }
    }
}
