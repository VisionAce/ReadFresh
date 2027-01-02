import SwiftUI

struct ReadingSearchLocation: Hashable, Sendable {
    struct Match: Hashable, Sendable {
        let range: NSRange
        let originalText: String
    }

    let documentID: String
    let section: String
    let paragraphID: ReadingParagraph.ID
    var matches: [Match] = []
}

struct ReadingSearchHit: Equatable {
    let documentID: String
    let section: String
    let paragraphID: ReadingParagraph.ID
    let match: ReadingSearchLocation.Match
}

struct ReadingSearchPassage: Hashable {
    let documentID: String
    let section: String
}

private struct ReadingSearchNavigation {
    let hits: [ReadingSearchHit]
    let matchesByPassage: [ReadingSearchPassage: [ReadingParagraph.ID: [ReadingSearchLocation.Match]]]
    let startIndex: Int

    init(locations: [ReadingSearchLocation], initial: ReadingSearchLocation) {
        var hits: [ReadingSearchHit] = []
        var matches: [ReadingSearchPassage: [ReadingParagraph.ID: [ReadingSearchLocation.Match]]] = [:]
        var start = 0
        for location in locations {
            if location == initial { start = hits.count }
            let passage = ReadingSearchPassage(documentID: location.documentID, section: location.section)
            matches[passage, default: [:]][location.paragraphID] = location.matches
            hits.append(contentsOf: location.matches.map {
                ReadingSearchHit(documentID: location.documentID, section: location.section,
                                 paragraphID: location.paragraphID, match: $0)
            })
        }
        self.hits = hits
        matchesByPassage = matches
        startIndex = start
    }
}

private struct ReadingSearchReader: View {
    let reads: [ReadData_v2]
    @State private var navigation: ReadingSearchNavigation
    @State private var index: Int

    init(reads: [ReadData_v2], locations: [ReadingSearchLocation], initial: ReadingSearchLocation) {
        self.reads = reads
        let locations = locations.contains(initial) ? locations : [initial]
        let navigation = ReadingSearchNavigation(locations: locations, initial: initial)
        _navigation = State(initialValue: navigation)
        _index = State(initialValue: navigation.startIndex)
    }

    var body: some View {
        if navigation.hits.indices.contains(index) {
            let hit = navigation.hits[index]
            Group {
                if let read = reads.first(where: { $0.id == hit.documentID }) {
                    GeometryReader { geometry in
                        ArticleView(size: geometry.size, safeArea: geometry.safeAreaInsets, read: read,
                                    searchHit: hit, searchMatches: navigation.matchesByPassage)
                            .ignoresSafeArea(.all, edges: .top)
                    }
                    .id(hit.documentID)
                    .navigationTitle(read.section_number)
                } else {
                    ContentUnavailableView("找不到原文段落", systemImage: "book.closed")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    Button {
                        index -= 1
                    } label: {
                        Label("上一處", systemImage: "chevron.up")
                            .frame(minHeight: 44)
                    }
                    .disabled(index == 0)

                    Spacer()
                    Text("\(index + 1) / \(navigation.hits.count)")
                        .monospacedDigit()
                        .accessibilityLabel("第 \(index + 1) 處，共 \(navigation.hits.count) 處")
                    Spacer()

                    Button {
                        index += 1
                    } label: {
                        Label("下一處", systemImage: "chevron.down")
                            .frame(minHeight: 44)
                    }
                    .disabled(index == navigation.hits.count - 1)
                }
                .font(.subheadline)
                .padding(.horizontal)
                .background(.bar)
            }
        } else {
            ContentUnavailableView("找不到原文段落", systemImage: "book.closed")
        }
    }
}

enum ReadingSearchScope: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case current = "當週"
    case past = "已過"

    var id: Self { self }
}

private struct ReadingSearchResult: Identifiable, Sendable {
    let id: ReadingSearchLocation
    let title: String
    let week: String
    let date: Date
    let prefix: String
    let match: String
    let suffix: String
}

private struct ReadingSearchDocument: Sendable {
    struct Paragraph: Sendable {
        let location: ReadingSearchLocation
        let text: String
    }

    let title: String
    let week: String
    let date: Date
    let scope: ReadingSearchScope
    let paragraphs: [Paragraph]

    init(read: ReadData_v2, scope: ReadingSearchScope) {
        title = read.section_name
        week = read.section_number
        date = read.started_day
        self.scope = scope

        var seen = Set<String>()
        let sections = (["綱要"] + read.day_messages.map(\.day)).filter { seen.insert($0).inserted }
        paragraphs = sections.flatMap { section in
            read.readingParagraphs(in: section).map { paragraph in
                Paragraph(location: ReadingSearchLocation(documentID: read.id, section: section,
                                                          paragraphID: paragraph.id), text: paragraph.text)
            }
        }
    }
}

private enum ReadingSearchMatcher {
    static func normalized(_ text: String) -> String {
        text.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
            .filter { !$0.isWhitespace }
    }

    static func search(_ query: String, scope: ReadingSearchScope,
                       documents: [ReadingSearchDocument]) -> [ReadingSearchResult] {
        guard !query.isEmpty else { return [] }
        var results: [ReadingSearchResult] = []
        for document in documents where scope == .all || document.scope == scope {
            for paragraph in document.paragraphs {
                guard !Task.isCancelled else { return [] }
                let searchable = normalized(paragraph.text) as NSString
                guard searchable.range(of: query, options: .literal).location != NSNotFound else { continue }
                let ranges = originalRanges(in: paragraph.text, searchable: searchable, query: query)
                guard let first = ranges.first else { continue }
                let snippet = excerpt(in: paragraph.text, range: first)
                var location = paragraph.location
                location.matches = ranges.map {
                    .init(range: NSRange($0, in: paragraph.text), originalText: String(paragraph.text[$0]))
                }
                results.append(ReadingSearchResult(id: location, title: document.title,
                                                   week: document.week, date: document.date,
                                                   prefix: snippet.prefix, match: snippet.match, suffix: snippet.suffix))
            }
        }
        return results
    }

    private static func originalRanges(in text: String, searchable: NSString, query: String) -> [Range<String.Index>] {
        // Each folded UTF-16 unit points back to its original character, even when folding expands it.
        var originalCharacters: [Range<String.Index>] = []
        originalCharacters.reserveCapacity(searchable.length)
        for index in text.indices {
            let next = text.index(after: index)
            let units = normalized(String(text[index..<next])).utf16.count
            originalCharacters.append(contentsOf: repeatElement(index..<next, count: units))
        }

        var matches: [Range<String.Index>] = []
        var start = 0
        while start < searchable.length {
            let remaining = NSRange(location: start, length: searchable.length - start)
            let match = searchable.range(of: query, options: .literal, range: remaining)
            guard match.location != NSNotFound, NSMaxRange(match) <= originalCharacters.count else { break }

            let range = originalCharacters[match.location].lowerBound..<originalCharacters[NSMaxRange(match) - 1].upperBound
            if matches.last != range { matches.append(range) }
            // Advancing by one unit preserves overlapping occurrences.
            start = match.location + 1
        }
        return matches
    }

    private static func excerpt(in text: String, range: Range<String.Index>) -> (prefix: String, match: String, suffix: String) {
        let start = text.index(range.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
        func singleLine(_ text: Substring) -> String {
            text.split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        return ((start == text.startIndex ? "" : "…") + singleLine(text[start..<range.lowerBound]),
                singleLine(text[range]),
                singleLine(text[range.upperBound..<end]) + (end == text.endIndex ? "" : "…"))
    }
}

struct ReadingSearchButton: View {
    let action: () -> Void
    private let tint = ColorData().themeColor

    var body: some View {
        Button(action: action) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(SearchButtonStyle(tint: tint))
        .accessibilityLabel("搜尋晨興聖言")
    }

    private struct SearchButtonStyle: ButtonStyle {
        let tint: Color

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 12)
            return configuration.label
                .foregroundStyle(.primary)
                .background {
                    shape.fill(tint.opacity(configuration.isPressed ? 0.28 : 0.12))
                        .padding(3)
                }
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(configuration.isPressed ? 0.42 : 0.24))
                        .padding(3)
                }
                .contentShape(Rectangle())
        }
    }
}

private enum ReadingSearchHistory {
    static let limit = 20

    static func add(_ text: String, to history: [String]) -> [String] {
        let entry = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = ReadingSearchMatcher.normalized(entry)
        guard !query.isEmpty else { return history }
        let remaining = history.filter { ReadingSearchMatcher.normalized($0) != query }
        return Array(([entry] + remaining).prefix(limit))
    }
}

struct ReadingSearchView: View {
    let reads: [ReadData_v2]
    @Environment(\.dismiss) private var dismiss
    @AppStorage("readingSearchHistory") private var historyData = Data()
    @State private var path: [ReadingSearchLocation] = []
    @State private var showsClearHistory = false
    @State private var text = ""
    @State private var scope: ReadingSearchScope
    @State private var documents: [ReadingSearchDocument] = []
    @State private var documentKeys: [DocumentKey] = []
    @State private var completedRequest: Request?
    @State private var results: [ReadingSearchResult] = []
    @State private var visibleResult: ReadingSearchLocation?

    init(reads: [ReadData_v2], initialScope: ReadingSearchScope = .all) {
        self.reads = reads
        _scope = State(initialValue: initialScope)
    }

    private struct DocumentKey: Equatable {
        let id: String
        let createdAt: Date
        let scope: ReadingSearchScope
    }

    private struct Request: Equatable {
        let query: String
        let scope: ReadingSearchScope
        let documents: [DocumentKey]
    }

    private var history: [String] {
        (try? JSONDecoder().decode([String].self, from: historyData)) ?? []
    }

    var body: some View {
        let now = Date.now
        let sources = searchableReads(at: now)
        let request = Request(query: ReadingSearchMatcher.normalized(text), scope: scope,
                              documents: sources.map { DocumentKey(id: $0.read.id, createdAt: $0.read.created_day, scope: $0.scope) })
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Picker("搜尋範圍", selection: $scope) {
                    ForEach(ReadingSearchScope.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding()

                if request.query.isEmpty, !history.isEmpty {
                    historyList
                } else if sources.isEmpty {
                    if scope == .past {
                        searchCoverageEmptyState(dates: [])
                    } else {
                        ContentUnavailableView("沒有可搜尋的內容", systemImage: "book.closed",
                                               description: Text("晨興聖言載入後，就能在這裡搜尋。"))
                    }
                } else if request.query.isEmpty {
                    ContentUnavailableView("搜尋關鍵字或句子", systemImage: "magnifyingglass",
                                           description: Text("可搜尋已載入的當週與已過晨興聖言。"))
                } else if completedRequest != request {
                    Spacer()
                    ProgressView("搜尋中")
                    Spacer()
                } else if results.isEmpty {
                    if scope == .current {
                        ContentUnavailableView.search(text: text)
                    } else {
                        let dates = documents.filter {
                            (scope == .all || $0.scope == .past) && !$0.paragraphs.isEmpty
                        }.map(\.date)
                        searchCoverageEmptyState(dates: dates)
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(results) { result in
                                NavigationLink(value: result.id) {
                                    HStack(spacing: 12) {
                                        resultRow(result)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .accessibilityHidden(true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(result.id)

                                Divider()
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal)
                    }
                    .scrollPosition(id: $visibleResult, anchor: .top)
                }
            }
            .navigationTitle("搜尋晨興聖言")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "關鍵字或句子")
            .onSubmit(of: .search) { recordSearch() }
            .onChange(of: path) { previous, current in
                if current.count > previous.count { recordSearch() }
            }
            .alert("清除所有搜尋紀錄？", isPresented: $showsClearHistory) {
                Button("取消", role: .cancel) {}
                Button("清除紀錄", role: .destructive) { historyData = Data() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("關閉搜尋")
                    .accessibilityIdentifier("readingSearch.close")
                }
            }
            .navigationDestination(for: ReadingSearchLocation.self) { location in
                ReadingSearchReader(reads: reads, locations: results.map(\.id), initial: location)
            }
            .task(id: request) {
                guard !request.query.isEmpty, completedRequest != request else { return }
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    if documentKeys != request.documents {
                        documents = sources.map { ReadingSearchDocument(read: $0.read, scope: $0.scope) }
                        documentKeys = request.documents
                    }
                    let snapshot = documents
                    let worker = Task.detached(priority: .userInitiated) {
                        ReadingSearchMatcher.search(request.query, scope: request.scope, documents: snapshot)
                    }
                    let matches = await withTaskCancellationHandler {
                        await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    try Task.checkCancellation()
                    visibleResult = nil
                    results = matches
                    completedRequest = request
                } catch {
                    // A new query or a dismissed screen cancels the search.
                }
            }
        }
    }

    private func searchCoverageEmptyState(dates: [Date]) -> some View {
        if let oldest = dates.min(), let newest = dates.max() {
            let start = Self.searchDateFormatter.string(from: oldest)
            let end = Self.searchDateFormatter.string(from: newest)
            let range = start == end ? start : "\(start) ～ \(end)"
            return ContentUnavailableView("找不到符合的內容", systemImage: "magnifyingglass",
                                          description: Text("已載入的晨興週次起始日期：\(range)"))
        }
        let title = scope == .past ? "尚未載入已過晨興" : "尚未載入晨興聖言"
        return ContentUnavailableView(title, systemImage: "book.closed",
                                      description: Text("晨興聖言載入後，就能在這裡搜尋。"))
    }

    private var historyList: some View {
        List {
            Section {
                ForEach(history, id: \.self) { query in
                    Button {
                        scope = .all
                        text = query
                        recordSearch()
                    } label: {
                        Label(query, systemImage: "clock")
                            .foregroundStyle(.primary)
                    }
                    .swipeActions {
                        Button("刪除", systemImage: "trash", role: .destructive) {
                            saveHistory(history.filter { $0 != query })
                        }
                    }
                }
            } header: {
                HStack {
                    Text("近期搜尋")
                    Spacer()
                    Button("清除全部") { showsClearHistory = true }
                        .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
    }

    private func recordSearch() {
        let updated = ReadingSearchHistory.add(text, to: history)
        if updated != history { saveHistory(updated) }
    }

    private func saveHistory(_ entries: [String]) {
        if let data = try? JSONEncoder().encode(entries) { historyData = data }
    }

    private func searchableReads(at now: Date) -> [(read: ReadData_v2, scope: ReadingSearchScope)] {
        let current = ReadingWeek.displayedReads(from: reads, at: now)
        var seen = Set(current.map(\.id))
        let archived = ReadingWeek.archivedReads(from: reads, at: now).filter {
            ($0.section_number.contains("第") || $0.section_number.contains("週"))
                && !$0.section_number.contains(" ") && seen.insert($0.id).inserted
        }
        return current.sorted { $0.created_day > $1.created_day }.map { ($0, .current) }
            + archived.sorted { $0.started_day > $1.started_day }.map { ($0, .past) }
    }

    private static let searchDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Taipei") ?? .gmt
        formatter.dateFormat = "yyyy/MM/dd"
        return formatter
    }()

    private func resultRow(_ result: ReadingSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(result.title)
                .font(.headline)
            Text("\(result.week) · \(result.id.section) · \(Self.searchDateFormatter.string(from: result.date))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            let excerpt = Text(result.prefix) + Text(result.match).bold() + Text(result.suffix)
            excerpt
                .font(.subheadline)
                .lineLimit(3)
        }
        .padding(.vertical, 4)
    }
}
