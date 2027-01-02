import SwiftData
import SwiftUI

@Model
final class ReadingNote {
    var backupID: UUID?
    var messageID: String
    var section: String
    var text: String
    var excerpt: String?
    var colorValue: String?
    var modifiedAt: Date
    var readingTitle: String?
    var readingWeek: String?
    var readingDate: Date?

    init(messageID: String, section: String, text: String, excerpt: String? = nil, origin: ReadingNoteOrigin? = nil, colorValue: String? = nil) {
        backupID = UUID()
        self.messageID = messageID
        self.section = section
        self.text = text
        self.excerpt = excerpt
        self.colorValue = colorValue
        self.modifiedAt = .now
        readingTitle = origin?.title
        readingWeek = origin?.week
        readingDate = origin?.date
    }

    var origin: ReadingNoteOrigin {
        ReadingNoteOrigin(title: readingTitle ?? "找不到原訊息", week: readingWeek, date: readingDate)
    }
}

struct ReadingNoteOrigin: Codable, Hashable {
    let title: String
    let week: String?
    let date: Date?

    init(title: String, week: String?, date: Date?) {
        self.title = title
        self.week = week
        self.date = date
    }

    init(read: ReadData_v2) {
        self.init(title: read.section_name, week: read.section_number, date: read.started_day)
    }

    var heading: String {
        guard let week, !week.isEmpty else { return title }
        return "\(week) · \(title)"
    }

    var dateLabel: String? {
        date?.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted,
                                         timeZone: TimeZone(identifier: "Asia/Taipei") ?? .current))
    }
}

struct ReadingNoteScope: Identifiable, Hashable {
    let id = UUID()
    let messageID: String
    let origin: ReadingNoteOrigin
    let section: String
    let legacyMessageIDs: [String]
    let excerpt: String?
}

@MainActor
enum ReadingAnnotationStore {
    static let didChange = Notification.Name("ReadFreshReadingAnnotationsDidChange")

    static let container = Result {
        let schema = Schema([ReadingNote.self, ReadingHighlight.self, ReadingAnnotationDeletion.self])
        let configuration = ModelConfiguration("ReadingNotes", schema: schema, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    static func save(_ context: ModelContext) throws {
        try context.save()
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

struct ReadingNotesSheet: View {
    let scope: ReadingNoteScope
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            switch ReadingAnnotationStore.container {
            case .success(let container):
                ReadingNoteEditor(scope: scope, note: nil)
                    .modelContainer(container)
                    .task {
                        linkLegacyNotes(in: container.mainContext)
                    }
            case .failure:
                ContentUnavailableView("無法開啟筆記", systemImage: "note.text")
                    .navigationTitle("筆記")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("關閉") { dismiss() }
                        }
                    }
            }
        }
    }

    private func linkLegacyNotes(in context: ModelContext) {
        let aliases = scope.legacyMessageIDs
        guard !aliases.isEmpty else { return }
        let descriptor = FetchDescriptor<ReadingNote>(predicate: #Predicate {
            aliases.contains($0.messageID)
        })
        do {
            let notes = try context.fetch(descriptor)
            guard !notes.isEmpty else { return }
            for note in notes {
                note.messageID = scope.messageID
            }
            try ReadingAnnotationStore.save(context)
        } catch {
            context.rollback()
            // The list can still read these notes through their legacy IDs.
        }
    }
}

struct ReadingNotesLibrary: View {
    let reads: [ReadData_v2]

    var body: some View {
        switch ReadingAnnotationStore.container {
        case .success(let container):
            NavigationStack {
                ReadingNotesLibraryList(reads: reads)
            }
            .modelContainer(container)
        case .failure:
            NavigationStack {
                ContentUnavailableView("無法開啟筆記", systemImage: "note.text",
                                       description: Text("請重新開啟 App 再試一次。"))
                    .navigationTitle("筆記")
            }
        }
    }
}

struct ReadingNoteSource: Identifiable {
    let read: ReadData_v2
    let identity: ReadingMessageIdentity

    var id: String { identity.messageID }
    var origin: ReadingNoteOrigin { ReadingNoteOrigin(read: read) }

    func scope(for section: String) -> ReadingNoteScope {
        ReadingNoteScope(messageID: id, origin: origin, section: section,
                         legacyMessageIDs: identity.legacyMessageIDs, excerpt: nil)
    }

    static func catalog(for reads: [ReadData_v2]) -> (sources: [ReadingNoteSource], byID: [String: ReadingNoteSource]) {
        let byDate = Dictionary(grouping: reads, by: \.started_day)
        let byExplicitID = Dictionary(grouping: reads.filter { $0.noteMessageID != nil }, by: \.noteMessageID)
        var sources: [ReadingNoteSource] = []
        var byID: [String: ReadingNoteSource] = [:]
        var seen: Set<String> = []

        for read in reads.sorted(by: { ($0.created_day, $0.id) > ($1.created_day, $1.id) }) {
            var candidates = byDate[read.started_day, default: []]
            if let messageID = read.noteMessageID {
                candidates += byExplicitID[messageID, default: []]
            }
            let identity = read.readingIdentity(among: candidates)
            let source = ReadingNoteSource(read: read, identity: identity)
            if seen.insert(source.id).inserted {
                sources.append(source)
            }
            for key in identity.messageIDs where byID[key] == nil {
                byID[key] = source
            }
        }

        sources.sort { ($0.read.started_day, $0.read.created_day, $0.id) > ($1.read.started_day, $1.read.created_day, $1.id) }
        return (sources, byID)
    }
}

private enum ReadingNoteRoute: Hashable {
    case week(String)
    case detail(PersistentIdentifier)
    case edit(PersistentIdentifier)
}

private struct ReadingNotesLibraryList: View {
    let reads: [ReadData_v2]
    @Query(sort: \ReadingNote.modifiedAt, order: .reverse) private var notes: [ReadingNote]
    @State private var searchText = ""
    @State private var dateFilter: ReadingNoteDateFilter = .all
    @State private var showsDatePicker = false
    @State private var showsSourcePicker = false
    @State private var showsHighlightManagement = false
    @State private var catalog: (sources: [ReadingNoteSource], byID: [String: ReadingNoteSource]) = ([], [:])

    private struct WeekGroup: Identifiable {
        let id: String
        let origin: ReadingNoteOrigin
        let notes: [ReadingNote]
        let latestEdit: Date
    }

    private func groups(using sources: [String: ReadingNoteSource], filter: ReadingNotesFilter) -> [WeekGroup] {
        let matches = notes.filter { filter.matches($0, origin: sources[$0.messageID]?.origin ?? $0.origin) }
        return Dictionary(grouping: matches, by: { sources[$0.messageID]?.id ?? $0.messageID })
            .compactMap { messageID, notes in
                guard let latest = notes.first else { return nil }
                return WeekGroup(id: messageID, origin: sources[messageID]?.origin ?? latest.origin,
                                 notes: notes, latestEdit: latest.modifiedAt)
            }
            .sorted {
                let lhs = $0.origin.date ?? .distantPast
                let rhs = $1.origin.date ?? .distantPast
                return (lhs, $0.latestEdit, $0.id) > (rhs, $1.latestEdit, $1.id)
            }
    }

    var body: some View {
        let filter = ReadingNotesFilter(searchText: searchText, dateRange: dateFilter.range())
        let groups = groups(using: catalog.byID, filter: filter)
        Group {
            if notes.isEmpty {
                ContentUnavailableView("還沒有筆記", systemImage: "note.text",
                                       description: Text("可從右上角新增，或選取正文後加入筆記。"))
            } else if groups.isEmpty {
                ContentUnavailableView("找不到符合的筆記", systemImage: "magnifyingglass",
                                       description: Text("請試試其他關鍵字或日期。"))
            } else {
                List {
                    ForEach(groups) { group in
                        NavigationLink(value: ReadingNoteRoute.week(group.id)) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(group.origin.heading)
                                        .font(.headline)
                                    if let date = group.origin.dateLabel {
                                        Text(date)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text("\(group.notes.count) 則")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
        .navigationTitle("筆記")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "搜尋心得、摘錄或訊息")
        .safeAreaInset(edge: .top, spacing: 0) {
            if dateFilter != .all {
                HStack {
                    Label(dateFilter.title, systemImage: "calendar")
                    Spacer()
                    Button {
                        dateFilter = .all
                    } label: {
                        Label("清除日期篩選", systemImage: "xmark.circle.fill")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                }
                .font(.subheadline)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Section("依最後修改日期") {
                        Button("全部日期") { dateFilter = .all }
                        Button("最近 7 天") { dateFilter = .recentDays(7) }
                        Button("最近 30 天") { dateFilter = .recentDays(30) }
                        Button("自訂日期…") { showsDatePicker = true }
                    }
                } label: {
                    Label("日期篩選", systemImage: "calendar")
                }
                .accessibilityValue(dateFilter.title)

                Button {
                    showsSourcePicker = true
                } label: {
                    Label("新增筆記", systemImage: "square.and.pencil")
                }
                .disabled(catalog.sources.isEmpty)

                Menu {
                    Button("管理重點", systemImage: "highlighter") { showsHighlightManagement = true }
                } label: {
                    Label("更多筆記功能", systemImage: "ellipsis.circle")
                }
            }
        }
        .task(id: reads.map(\.id)) {
            catalog = ReadingNoteSource.catalog(for: reads)
        }
        .navigationDestination(for: ReadingNoteRoute.self) { route in
            switch route {
            case .week(let messageID):
                if let group = groups.first(where: { $0.id == messageID }) {
                    ReadingNoteWeekDetail(origin: group.origin, notes: group.notes)
                } else {
                    ContentUnavailableView("沒有符合的筆記", systemImage: "note.text")
                }
            case .detail(let noteID):
                noteDestination(noteID, editing: false)
            case .edit(let noteID):
                noteDestination(noteID, editing: true)
            }
        }
        .navigationDestination(isPresented: $showsSourcePicker) {
            ReadingNoteSourcePicker(sources: catalog.sources) {
                showsSourcePicker = false
            }
        }
        .navigationDestination(isPresented: $showsHighlightManagement) {
            ReadingHighlightManagement()
        }
        .sheet(isPresented: $showsDatePicker) {
            ReadingNoteDatePicker(current: dateFilter) { dateFilter = $0 }
        }
    }

    @ViewBuilder
    private func noteDestination(_ id: PersistentIdentifier, editing: Bool) -> some View {
        if let note = notes.first(where: { $0.persistentModelID == id }) {
            let scope = catalog.byID[note.messageID]?.scope(for: note.section)
                ?? ReadingNoteScope(messageID: note.messageID, origin: note.origin, section: note.section,
                                    legacyMessageIDs: [], excerpt: nil)
            if editing {
                ReadingNoteEditor(scope: scope, note: note)
            } else {
                ReadingNoteDetail(scope: scope, note: note)
            }
        } else {
            ContentUnavailableView("找不到這則筆記", systemImage: "note.text")
        }
    }
}

private struct ReadingNotesFilter {
    let terms: [String]
    let dateRange: Range<Date>?

    init(searchText: String, dateRange: Range<Date>?) {
        terms = searchText.split(whereSeparator: \.isWhitespace).map(String.init)
        self.dateRange = dateRange
    }

    func matches(_ note: ReadingNote, origin: ReadingNoteOrigin) -> Bool {
        guard dateRange?.contains(note.modifiedAt) ?? true else { return false }
        let fields = [note.text, note.excerpt ?? "", origin.heading, note.section]
        return terms.allSatisfy { term in fields.contains { $0.localizedStandardContains(term) } }
    }
}

private struct ReadingNoteWeekDetail: View {
    let origin: ReadingNoteOrigin
    let notes: [ReadingNote]
    @Environment(\.modelContext) private var context
    @State private var showsDeleteError = false

    var body: some View {
        let byDay = Dictionary(grouping: notes, by: \.section)
        let days = ["綱要", "週一", "週二", "週三", "週四", "週五", "週六", "週日"]
        let sections = byDay.keys.sorted {
            (days.firstIndex(of: $0) ?? days.count, $0) < (days.firstIndex(of: $1) ?? days.count, $1)
        }

        Group {
            if sections.isEmpty {
                ContentUnavailableView("沒有符合的筆記", systemImage: "note.text")
            } else {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(origin.heading)
                                .font(.title3.weight(.semibold))
                            if let date = origin.dateLabel {
                                Text(date)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    ForEach(sections, id: \.self) { day in
                        Section(day) {
                            ForEach(byDay[day, default: []]) { note in
                                noteRow(note)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(origin.week ?? "閱讀筆記")
        .navigationBarTitleDisplayMode(.inline)
        .alert("無法刪除筆記", isPresented: $showsDeleteError) {
            Button("好", role: .cancel) {}
        }
    }

    private func noteRow(_ note: ReadingNote) -> some View {
        NavigationLink(value: ReadingNoteRoute.detail(note.persistentModelID)) {
            VStack(alignment: .leading, spacing: 8) {
                if !note.text.isEmpty {
                    preview("心得", icon: "pencil.line", text: note.text)
                }
                if let excerpt = note.excerpt, !excerpt.isEmpty {
                    preview("摘錄", icon: "quote.opening", text: excerpt)
                }
                HStack(spacing: 6) {
                    if let color = ReadingAnnotationColor(note.colorValue) {
                        Circle()
                            .fill(color.swatch)
                            .overlay { Circle().strokeBorder(Color.primary.opacity(0.35)) }
                            .frame(width: 10, height: 10)
                            .accessibilityLabel("筆記顏色：\(color.title)")
                    }
                    Text(note.modifiedAt.formatted(.dateTime.month(.defaultDigits).day().locale(Locale(identifier: "zh_TW"))))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        .swipeActions(allowsFullSwipe: false) {
            Button(role: .destructive) {
                if let id = note.backupID {
                    context.insert(ReadingAnnotationDeletion(key: .note(id), modifiedAt: .now))
                }
                context.delete(note)
                do {
                    try ReadingAnnotationStore.save(context)
                } catch {
                    context.rollback()
                    showsDeleteError = true
                }
            } label: {
                Label("刪除", systemImage: "trash")
            }
        }
    }

    private func preview(_ label: String, icon: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(label, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .lineLimit(2)
        }
    }
}

private struct ReadingNoteDetail: View {
    let scope: ReadingNoteScope
    let note: ReadingNote

    var body: some View {
        List {
            Section {
                Text(scope.origin.heading)
                Text(scope.section)
                    .foregroundStyle(.secondary)
                Text(note.modifiedAt.formatted(date: .long, time: .standard))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } header: {
                Text("最後修改")
            }
            if !note.text.isEmpty {
                Section("心得") {
                    Text(note.text)
                        .textSelection(.enabled)
                }
            }
            if let excerpt = note.excerpt, !excerpt.isEmpty {
                Section("原文摘錄") {
                    Text(excerpt)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("筆記詳情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink("編輯", value: ReadingNoteRoute.edit(note.persistentModelID))
            }
        }
    }
}

private enum ReadingNoteDateFilter: Equatable {
    case all
    case recentDays(Int)
    case custom(start: Date, end: Date)

    var title: String {
        switch self {
        case .all:
            return "全部日期"
        case .recentDays(let count):
            return "最近 \(count) 天"
        case .custom(let start, let end):
            let firstDay = start.formatted(date: .abbreviated, time: .omitted)
            let lastDay = end.formatted(date: .abbreviated, time: .omitted)
            return firstDay == lastDay ? firstDay : "\(firstDay) – \(lastDay)"
        }
    }

    func range(now: Date = .now, calendar: Calendar = .current) -> Range<Date>? {
        let start: Date
        let end: Date
        switch self {
        case .all:
            return nil
        case .recentDays(let count):
            end = calendar.startOfDay(for: now)
            guard let firstDay = calendar.date(byAdding: .day, value: 1 - count, to: end) else { return nil }
            start = firstDay
        case .custom(let firstDay, let lastDay):
            start = calendar.startOfDay(for: firstDay)
            end = calendar.startOfDay(for: lastDay)
        }
        guard start <= end, let nextDay = calendar.date(byAdding: .day, value: 1, to: end) else { return nil }
        return start..<nextDay
    }
}

private struct ReadingNoteDatePicker: View {
    let onApply: (ReadingNoteDateFilter) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date

    init(current: ReadingNoteDateFilter, onApply: @escaping (ReadingNoteDateFilter) -> Void) {
        self.onApply = onApply
        if case .custom(let start, let end) = current {
            _start = State(initialValue: start)
            _end = State(initialValue: end)
        } else {
            let now = Date.now
            let firstDay = current.range(now: now)?.lowerBound ?? now
            _start = State(initialValue: firstDay)
            _end = State(initialValue: now)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("依最後修改日期") {
                    DatePicker("開始日期", selection: $start, in: ...end, displayedComponents: .date)
                    DatePicker("結束日期", selection: $end, in: start..., displayedComponents: .date)
                }
            }
            .navigationTitle("日期篩選")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("套用") {
                        onApply(.custom(start: start, end: end))
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct ReadingNoteSourcePicker: View {
    let sources: [ReadingNoteSource]
    let onSaved: () -> Void

    var body: some View {
        List(sources) { source in
            NavigationLink {
                List(["綱要"] + source.read.day_messages.map(\.day), id: \.self) { section in
                    NavigationLink(section) {
                        ReadingNoteEditor(scope: source.scope(for: section), note: nil, onSaved: onSaved)
                    }
                }
                .navigationTitle("選擇閱讀日")
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.origin.heading)
                    if let date = source.origin.dateLabel {
                        Text(date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("選擇訊息")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReadingNoteEditor: View {
    let scope: ReadingNoteScope
    let note: ReadingNote?
    let onSaved: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var draft: String
    @State private var colorValue: String?
    @State private var showsSaveError = false

    private var excerpt: String? {
        note?.excerpt ?? scope.excerpt
    }

    init(scope: ReadingNoteScope, note: ReadingNote?, onSaved: (() -> Void)? = nil) {
        self.scope = scope
        self.note = note
        self.onSaved = onSaved
        _draft = State(initialValue: note?.text ?? "")
        _colorValue = State(initialValue: ReadingAnnotationColor(note?.colorValue)?.value)
    }

    var body: some View {
        Form {
            if let excerpt {
                Section("原文摘錄") {
                    Text(excerpt)
                        .textSelection(.enabled)
                }
            }
            Section {
                TextEditor(text: $draft)
                    .frame(minHeight: 160)
                    .accessibilityLabel("筆記內容")
            } header: {
                Text("\(scope.origin.heading) · \(scope.section)")
            }
            Section("筆記顏色") {
                ReadingAnnotationPalette(selection: $colorValue, allowsNoColor: true)
            }
        }
        .navigationTitle(note == nil ? "新增筆記" : "編輯筆記")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("儲存", action: save)
                    .disabled(excerpt == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .alert("無法儲存筆記", isPresented: $showsSaveError) {
            Button("好", role: .cancel) {}
        }
    }

    private func save() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let note {
            note.messageID = scope.messageID
            note.text = text
            note.colorValue = colorValue
            note.modifiedAt = .now
            if scope.origin.date != nil {
                note.readingTitle = scope.origin.title
                note.readingWeek = scope.origin.week
                note.readingDate = scope.origin.date
            }
        } else {
            context.insert(ReadingNote(messageID: scope.messageID, section: scope.section, text: text,
                                       excerpt: excerpt, origin: scope.origin, colorValue: colorValue))
        }
        do {
            try ReadingAnnotationStore.save(context)
            if let onSaved {
                onSaved()
            } else {
                dismiss()
            }
        } catch {
            context.rollback()
            showsSaveError = true
        }
    }
}
