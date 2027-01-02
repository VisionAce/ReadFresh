import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ReadingBackup: Codable {
    static let formatName = "ReadFreshAnnotations"
    static let currentVersion = 1
    static let maximumSize = 64 * 1024 * 1024

    let format: String
    let version: Int
    let exportedAt: Date
    let notes: [Note]
    let highlights: [Highlight]

    struct Note: Codable, Equatable {
        let id: UUID
        let messageID: String
        let section: String
        let text: String
        let excerpt: String?
        let colorValue: String?
        let modifiedAt: Date
        let origin: ReadingNoteOrigin?

        static func snapshot(_ note: ReadingNote, origin: ReadingNoteOrigin? = nil) -> Self {
            let id = note.backupID ?? UUID()
            if note.backupID == nil { note.backupID = id }
            let origin = origin ?? (note.readingTitle == nil ? nil : note.origin)
            return Self(id: id, messageID: note.messageID, section: note.section, text: note.text,
                        excerpt: note.excerpt, colorValue: note.colorValue, modifiedAt: note.modifiedAt, origin: origin)
        }

        func makeModel() -> ReadingNote {
            let note = ReadingNote(messageID: messageID, section: section, text: text)
            apply(to: note)
            return note
        }

        func apply(to note: ReadingNote) {
            note.backupID = id
            note.messageID = messageID
            note.section = section
            note.text = text
            note.excerpt = excerpt
            note.colorValue = colorValue
            note.modifiedAt = modifiedAt
            if let origin {
                note.readingTitle = origin.title
                note.readingWeek = origin.week
                note.readingDate = origin.date
            }
        }
    }

    struct Highlight: Codable, Equatable {
        let id: UUID
        let messageID: String
        let documentID: String
        let section: String
        let page: String
        let pageIndex: Int
        let paragraphIndex: Int
        let paragraphText: String
        let excerpt: String
        let location: Int
        let length: Int
        let colorValue: String?
        let modifiedAt: Date

        static func snapshot(_ highlight: ReadingHighlight) -> Self {
            let id = highlight.backupID ?? UUID()
            if highlight.backupID == nil { highlight.backupID = id }
            return Self(id: id, messageID: highlight.messageID, documentID: highlight.documentID,
                        section: highlight.section, page: highlight.page, pageIndex: highlight.pageIndex,
                        paragraphIndex: highlight.paragraphIndex, paragraphText: highlight.paragraphText,
                        excerpt: highlight.excerpt, location: highlight.location, length: highlight.length, colorValue: highlight.colorValue,
                        modifiedAt: highlight.modifiedAt ?? .distantPast)
        }

        func makeModel() -> ReadingHighlight {
            let paragraph = ReadingParagraph(id: .init(page: page, pageIndex: pageIndex, paragraphIndex: paragraphIndex),
                                             text: paragraphText)
            let highlight = ReadingHighlight(messageID: messageID, documentID: documentID, section: section,
                                             paragraph: paragraph, range: NSRange(location: location, length: length),
                                             excerpt: excerpt)
            apply(to: highlight)
            return highlight
        }

        var isValid: Bool {
            let size = paragraphText.utf16.count
            guard !messageID.isEmpty, !documentID.isEmpty, !section.isEmpty,
                  pageIndex >= 0, paragraphIndex >= 0, location >= 0, length > 0,
                  location <= size, length <= size - location,
                  let range = Range(NSRange(location: location, length: length), in: paragraphText) else {
                return false
            }
            return paragraphText[range] == excerpt
        }

        func apply(to highlight: ReadingHighlight) {
            highlight.backupID = id
            highlight.messageID = messageID
            highlight.documentID = documentID
            highlight.section = section
            highlight.page = page
            highlight.pageIndex = pageIndex
            highlight.paragraphIndex = paragraphIndex
            highlight.paragraphText = paragraphText
            highlight.excerpt = excerpt
            highlight.location = location
            highlight.length = length
            highlight.colorValue = colorValue
            highlight.modifiedAt = modifiedAt
        }
    }

    private struct Header: Decodable {
        let format: String
        let version: Int
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumSize else { throw ReadingBackupError.fileTooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> ReadingBackup {
        guard data.count <= maximumSize else { throw ReadingBackupError.fileTooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let header = try? decoder.decode(Header.self, from: data),
              header.format == formatName else { throw ReadingBackupError.invalidFile }
        guard header.version == currentVersion else { throw ReadingBackupError.unsupportedVersion }
        guard let backup = try? decoder.decode(Self.self, from: data),
              Set(backup.notes.map(\.id)).count == backup.notes.count,
              Set(backup.highlights.map(\.id)).count == backup.highlights.count,
              backup.notes.allSatisfy({ !$0.messageID.isEmpty && !$0.section.isEmpty }),
              backup.highlights.allSatisfy(\.isValid) else { throw ReadingBackupError.invalidFile }
        return backup
    }
}

private enum ReadingBackupError: LocalizedError {
    case invalidFile
    case unsupportedVersion
    case fileTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "檔案格式不正確，請選擇 ReadFresh 匯出的筆記備份。"
        case .unsupportedVersion: return "此備份版本目前無法讀取。"
        case .fileTooLarge: return "備份檔案超過 64 MB。"
        }
    }
}

@MainActor
enum ReadingBackupTransfer {
    struct MergeResult {
        var added = 0
        var updated = 0
        var kept = 0
    }

    static func export(from context: ModelContext, origins: [String: ReadingNoteOrigin]) throws -> Data {
        let notes = try context.fetch(FetchDescriptor<ReadingNote>())
        let highlights = try context.fetch(FetchDescriptor<ReadingHighlight>())

        let noteRecords = notes.map { ReadingBackup.Note.snapshot($0, origin: origins[$0.messageID]) }
        let highlightRecords = highlights.map(ReadingBackup.Highlight.snapshot)
        do {
            let backup = ReadingBackup(format: ReadingBackup.formatName, version: ReadingBackup.currentVersion,
                                       exportedAt: .now, notes: noteRecords, highlights: highlightRecords)
            let data = try backup.encoded()
            if context.hasChanges { try ReadingAnnotationStore.save(context) }
            return data
        } catch {
            context.rollback()
            throw error
        }
    }

    static func restore(_ data: Data, into context: ModelContext) throws -> MergeResult {
        let backup = try ReadingBackup.decode(data)
        let notes = try context.fetch(FetchDescriptor<ReadingNote>())
        let highlights = try context.fetch(FetchDescriptor<ReadingHighlight>())
        let deletions = Dictionary(grouping: try context.fetch(FetchDescriptor<ReadingAnnotationDeletion>()), by: \.recordName)
        let notesByID = Dictionary(notes.compactMap { note in note.backupID.map { ($0, note) } },
                                   uniquingKeysWith: { $0.modifiedAt >= $1.modifiedAt ? $0 : $1 })
        let highlightsByID = Dictionary(highlights.compactMap { mark in mark.backupID.map { ($0, mark) } },
                                        uniquingKeysWith: { ($0.modifiedAt ?? .distantPast) >= ($1.modifiedAt ?? .distantPast) ? $0 : $1 })
        var result = MergeResult()

        for record in backup.notes {
            if let note = notesByID[record.id] {
                if record.modifiedAt > note.modifiedAt {
                    record.apply(to: note)
                    result.updated += 1
                } else {
                    result.kept += 1
                }
            } else {
                let note = record.makeModel()
                if let removedAt = clearDeletions(for: .note(record.id), from: deletions, in: context) {
                    note.modifiedAt = max(.now, removedAt.addingTimeInterval(0.001), note.modifiedAt)
                }
                context.insert(note)
                result.added += 1
            }
        }

        for record in backup.highlights {
            if let highlight = highlightsByID[record.id] {
                if record.modifiedAt > (highlight.modifiedAt ?? .distantPast) {
                    record.apply(to: highlight)
                    result.updated += 1
                } else {
                    result.kept += 1
                }
            } else {
                let highlight = record.makeModel()
                if let removedAt = clearDeletions(for: .highlight(record.id), from: deletions, in: context) {
                    highlight.modifiedAt = max(.now, removedAt.addingTimeInterval(0.001), record.modifiedAt)
                }
                context.insert(highlight)
                result.added += 1
            }
        }

        do {
            if context.hasChanges { try ReadingAnnotationStore.save(context) }
            return result
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func clearDeletions(for key: ReadingAnnotationKey, from deletions: [String: [ReadingAnnotationDeletion]],
                                       in context: ModelContext) -> Date? {
        let matching = deletions[key.recordName, default: []]
        for deletion in matching { context.delete(deletion) }
        return matching.map(\.modifiedAt).max()
    }
}

private struct ReadingBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw ReadingBackupError.invalidFile }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ReadingBackupView: View {
    let reads: [ReadData_v2]
    @State private var document: ReadingBackupDocument?
    @State private var showsExporter = false
    @State private var showsImporter = false
    @State private var notice: Notice?

    private struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var body: some View {
        Form {
            Section {
                Button(action: export) {
                    Label("匯出備份", systemImage: "square.and.arrow.up")
                }
                Button {
                    showsImporter = true
                } label: {
                    Label("從備份檔還原", systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text("可選取儲存在 iCloud Drive 或其他位置的 ReadFresh JSON 備份。還原會合併筆記、摘錄和畫重點，保留裝置上較新的編輯。")
            }
        }
        .navigationTitle("備份與還原")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $showsExporter, document: document, contentType: .json,
                      defaultFilename: "ReadFresh-筆記備份-\(Date.now.ISO8601Format(.iso8601.year().month().day()))") { result in
            switch result {
            case .success:
                notice = Notice(title: "備份已匯出", message: "可在「檔案」中找到匯出的 JSON 備份。")
            case .failure(let error):
                showError("無法匯出備份", error)
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size > ReadingBackup.maximumSize {
                    throw ReadingBackupError.fileTooLarge
                }
                let data = try Data(contentsOf: url)
                let context = try ReadingAnnotationStore.container.get().mainContext
                let summary = try ReadingBackupTransfer.restore(data, into: context)
                notice = Notice(title: "還原完成",
                                message: "新增 \(summary.added) 筆、更新 \(summary.updated) 筆，保留原有版本 \(summary.kept) 筆。")
            } catch {
                showError("無法還原備份", error)
            }
        }
        .alert(item: $notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("好")))
        }
    }

    private func export() {
        do {
            let context = try ReadingAnnotationStore.container.get().mainContext
            let origins = ReadingNoteSource.catalog(for: reads).byID.mapValues(\.origin)
            let data = try ReadingBackupTransfer.export(from: context, origins: origins)
            document = ReadingBackupDocument(data: data)
            showsExporter = true
        } catch {
            showError("無法匯出備份", error)
        }
    }

    private func showError(_ title: String, _ error: Error) {
        guard (error as? CocoaError)?.code != .userCancelled else { return }
        notice = Notice(title: title, message: error.localizedDescription)
    }
}
