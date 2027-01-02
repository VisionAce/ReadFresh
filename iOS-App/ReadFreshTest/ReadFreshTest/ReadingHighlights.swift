import SwiftData
import SwiftUI

struct ReadingParagraph: Identifiable {
    struct ID: Hashable, Sendable {
        let page: String
        let pageIndex: Int
        let paragraphIndex: Int
    }

    let id: ID
    let text: String
}

@Model
final class ReadingHighlight {
    var backupID: UUID?
    var modifiedAt: Date?
    var messageID: String
    var documentID: String
    var section: String
    var page: String
    var pageIndex: Int
    var paragraphIndex: Int
    var paragraphText: String
    var excerpt: String
    var location: Int
    var length: Int
    var colorValue: String?

    init(messageID: String, documentID: String, section: String, paragraph: ReadingParagraph, range: NSRange, excerpt: String, colorValue: String? = nil) {
        backupID = UUID()
        modifiedAt = .now
        self.messageID = messageID
        self.documentID = documentID
        self.section = section
        page = paragraph.id.page
        pageIndex = paragraph.id.pageIndex
        paragraphIndex = paragraph.id.paragraphIndex
        paragraphText = paragraph.text
        self.excerpt = excerpt
        self.colorValue = colorValue
        location = range.location
        length = range.length
    }

    func resolve(in paragraphs: [ReadingParagraph], documentID: String) -> (paragraphID: ReadingParagraph.ID, range: NSRange)? {
        guard !excerpt.isEmpty else { return nil }
        let originalID = ReadingParagraph.ID(page: page, pageIndex: pageIndex, paragraphIndex: paragraphIndex)
        if let original = paragraphs.first(where: { $0.id == originalID }),
           original.text == paragraphText,
           self.documentID == documentID || paragraphs.filter({ $0.text == paragraphText }).count == 1 {
            let text = original.text as NSString
            if location >= 0, length > 0, location <= text.length, length <= text.length - location {
                let range = NSRange(location: location, length: length)
                if text.substring(with: range) == excerpt {
                    return (originalID, range)
                }
            }
        }

        // A moved or edited paragraph is only safe to mark when the excerpt is unique.
        var match: (ReadingParagraph.ID, NSRange)?
        for paragraph in paragraphs {
            let text = paragraph.text as NSString
            let range = text.range(of: excerpt, options: .literal)
            guard range.location != NSNotFound else { continue }
            guard match == nil else { return nil }

            let next = range.location + 1
            let remaining = NSRange(location: next, length: text.length - next)
            guard text.range(of: excerpt, options: .literal, range: remaining).location == NSNotFound else {
                return nil
            }
            match = (paragraph.id, range)
        }
        return match
    }
}

struct ReadingParagraphs: View {
    let paragraphs: [ReadingParagraph]
    let documentID: String
    let fontSize: Double
    let lineSpacing: Double
    let fixesVerticalSize: Bool
    let onAddNote: (String) -> Void
    var searchMatches: [ReadingParagraph.ID: [ReadingSearchLocation.Match]] = [:]
    var searchHit: ReadingSearchHit?
    var highlights: [ReadingHighlight] = []
    var defaultHighlightColor: ReadingAnnotationColor?
    var onHighlight: ((ReadingParagraph, [NSRange], [ReadingHighlight], SelectableText.HighlightAction) -> Void)? = nil

    private struct Mark {
        let paragraphID: ReadingParagraph.ID
        let range: NSRange
        let highlight: ReadingHighlight
    }

    var body: some View {
        let marks = Dictionary(grouping: highlights.compactMap { highlight -> Mark? in
            guard let anchor = highlight.resolve(in: paragraphs, documentID: documentID) else { return nil }
            return Mark(paragraphID: anchor.paragraphID, range: anchor.range, highlight: highlight)
        }, by: \.paragraphID)
        VStack(alignment: .leading) {
            ForEach(paragraphs) { paragraph in
                let paragraphMarks = marks[paragraph.id, default: []]
                SelectableText(text: paragraph.text, fontSize: fontSize, lineSpacing: lineSpacing,
                               onAddNote: onAddNote, highlightMarks: paragraphMarks.map {
                    .init(range: $0.range, colorValue: $0.highlight.colorValue)
                }, searchMatches: searchMatches[paragraph.id] ?? [],
                               searchHit: searchHit?.paragraphID == paragraph.id ? searchHit : nil,
                               defaultHighlightColor: defaultHighlightColor,
                               onHighlight: onHighlight.map { handle in
                    { ranges, action in
                        let overlapping = paragraphMarks.filter { mark in
                            ranges.contains { NSIntersectionRange($0, mark.range).length > 0 }
                        }
                        handle(paragraph, ranges, overlapping.map(\.highlight), action)
                    }
                })
                .fixedSize(horizontal: false, vertical: fixesVerticalSize)

            }
        }
    }
}

struct HighlightedReadingParagraphs: View {
    let identity: ReadingMessageIdentity
    let section: String
    let content: ReadingParagraphs
    @Environment(\.modelContext) private var context
    @Query private var highlights: [ReadingHighlight]
    @State private var showsSaveError = false
    @State private var selection: Selection?
    @AppStorage(ReadingAnnotationColor.highlightDefaultKey)
    private var defaultColor = ReadingAnnotationColor.highlightDefaultValue

    private struct Selection: Identifiable {
        let id = UUID()
        let paragraph: ReadingParagraph
        let ranges: [NSRange]
        let overlapping: Set<PersistentIdentifier>
        let initialColor: String?
    }

    init(identity: ReadingMessageIdentity, section: String, content: ReadingParagraphs) {
        self.identity = identity
        self.section = section
        self.content = content
        let messageIDs = identity.messageIDs
        _highlights = Query(filter: #Predicate<ReadingHighlight> {
            messageIDs.contains($0.messageID) && $0.section == section
        })
    }

    var body: some View {
        var markedContent = content
        let preferredColor = ReadingAnnotationColor.effectiveHighlightValue(defaultColor)
        markedContent.highlights = highlights
        markedContent.defaultHighlightColor = ReadingAnnotationColor(preferredColor)
        markedContent.onHighlight = { paragraph, ranges, overlapping, action in
            let colors = Set(overlapping.map {
                ReadingAnnotationColor.effectiveHighlightValue($0.colorValue)
            })
            let initialColor = overlapping.isEmpty ? preferredColor
                : colors.count == 1 ? colors.first : nil
            let target = Selection(paragraph: paragraph, ranges: ranges,
                                   overlapping: Set(overlapping.map(\.persistentModelID)), initialColor: initialColor)
            if action == .applyDefaultColor && overlapping.isEmpty {
                changeHighlight(target, colorValue: preferredColor)
            } else {
                selection = target
            }
        }
        return markedContent
            .sheet(item: $selection) { selected in
                ReadingHighlightColorSheet(initialColor: selected.initialColor, canRemove: !selected.overlapping.isEmpty) {
                    changeHighlight(selected, colorValue: $0, setsDefault: $1)
                }
            }
            .alert("無法儲存重點標記", isPresented: $showsSaveError) {
                Button("好", role: .cancel) {}
            }
    }

    private func changeHighlight(_ selection: Selection, colorValue: String?, setsDefault: Bool = false) {
        let paragraph = selection.paragraph
        let overlapping = highlights.filter { selection.overlapping.contains($0.persistentModelID) }
        let modifiedAt = Date.now

        if let colorValue {
            if selection.overlapping.isEmpty {
                for range in selection.ranges {
                    guard let selectedText = Range(range, in: paragraph.text) else { continue }
                    let excerpt = String(paragraph.text[selectedText])
                    guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    context.insert(ReadingHighlight(messageID: identity.messageID, documentID: identity.documentID,
                                                    section: section, paragraph: paragraph, range: range,
                                                    excerpt: excerpt, colorValue: colorValue))
                }
            } else {
                for highlight in overlapping where highlight.colorValue != colorValue {
                    highlight.colorValue = colorValue
                    highlight.modifiedAt = modifiedAt
                }
            }
        } else {
            for highlight in overlapping {
                if let id = highlight.backupID {
                    context.insert(ReadingAnnotationDeletion(key: .highlight(id), modifiedAt: modifiedAt))
                }
                context.delete(highlight)
            }
        }

        do {
            try ReadingAnnotationStore.save(context)
            if setsDefault, let colorValue { defaultColor = colorValue }
        } catch {
            context.rollback()
            showsSaveError = true
        }
    }
}

private struct ReadingHighlightColorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var colorValue: String?
    @State private var setsDefault = false
    let canRemove: Bool
    let onApply: (String?, Bool) -> Void

    init(initialColor: String?, canRemove: Bool, onApply: @escaping (String?, Bool) -> Void) {
        _colorValue = State(initialValue: initialColor)
        self.canRemove = canRemove
        self.onApply = onApply
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ReadingAnnotationPalette(selection: $colorValue)
                    Toggle("設為新標記的預設色", isOn: $setsDefault)
                        .disabled(colorValue == nil)
                }
                if canRemove {
                    Button("移除標記", role: .destructive) { apply(nil) }
                }
            }
            .navigationTitle("畫重點")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("套用") {
                        if let colorValue { apply(colorValue) }
                    }
                    .disabled(colorValue == nil)
                }
            }
        }
    }

    private func apply(_ value: String?) {
        dismiss()
        onApply(value, setsDefault)
    }
}

struct ReadingHighlightManagement: View {
    @Environment(\.modelContext) private var context
    @AppStorage(UserDefaultsDataKeys.fontSize) private var fontSize: Double = 18
    @AppStorage(UserDefaultsDataKeys.lineSpacingSize) private var lineSpacing: Double = 8
    @Query private var highlights: [ReadingHighlight]
    @State private var colorValue: String? = ReadingAnnotationColor.highlightDefaultValue
    @State private var confirmation: Replacement?
    @State private var targetsChanged = false
    @State private var showsReadError = false
    @State private var showsError = false
    @State private var updatedCount: Int?

    private struct Replacement: Identifiable {
        var id = UUID()
        let color: ReadingAnnotationColor
        let ids: Set<PersistentIdentifier>
        let totalCount: Int
    }

    var body: some View {
        Form {
            Section {
                ReadingAnnotationPalette(selection: $colorValue)
                Button("替換所有正文標記顏色") { prepareReplacement() }
                    .disabled(colorValue.map { matchingHighlights(in: highlights, colorValue: $0).isEmpty } ?? true)
            } header: {
                Text("新顏色")
            } footer: {
                Text("這項設定只會更新正文的重點標記。")
            }

            if let updatedCount {
                Label("已更新 \(updatedCount) 筆重點標記", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle("管理重點")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $confirmation) { initial in
            let replacement = confirmation ?? initial
            NavigationStack {
                Form {
                    Section {
                        LabeledContent("全部正文標記", value: "\(replacement.totalCount) 筆")
                        LabeledContent("將更改", value: "\(replacement.ids.count) 筆")
                        LabeledContent("已是所選顏色", value: "\(replacement.totalCount - replacement.ids.count) 筆")
                        LabeledContent("新顏色") {
                            HStack {
                                Circle()
                                    .fill(replacement.color.swatch)
                                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.35)) }
                                    .frame(width: 16, height: 16)
                                Text(replacement.color.title)
                                if replacement.color.value.hasPrefix("#") {
                                    Text(replacement.color.value)
                                        .monospaced()
                                }
                            }
                        }
                    } footer: {
                        Text("套用後會覆蓋這些標記的顏色。已開啟 iCloud 同步時，變更也會同步到其他裝置。")
                    }
                    Section("正文預覽") {
                        preview(color: replacement.color)
                    }
                    if targetsChanged {
                        Text("標記已更新，請確認最新的受影響筆數。")
                            .foregroundStyle(.secondary)
                    }
                    Button("確認替換", role: .destructive) { apply(replacement) }
                        .disabled(replacement.ids.isEmpty)
                }
                .navigationTitle("確認替換重點顏色")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { confirmation = nil }
                    }
                }
                .alert("無法替換重點顏色", isPresented: $showsError) {
                    Button("好", role: .cancel) {}
                }
            }
            .presentationDetents([.large])
        }
        .alert("無法讀取重點標記", isPresented: $showsReadError) {
            Button("好", role: .cancel) {}
        }
    }

    private func matchingHighlights(in highlights: [ReadingHighlight], colorValue: String) -> [ReadingHighlight] {
        highlights.filter { ReadingAnnotationColor.effectiveHighlightValue($0.colorValue) != colorValue }
    }

    private func preview(color: ReadingAnnotationColor) -> some View {
        let text = "閱讀時，可以把想再次默想的句子畫上重點，方便日後回顧。"
        let range = (text as NSString).range(of: "想再次默想的句子")
        return SelectableText(text: text, fontSize: fontSize, lineSpacing: lineSpacing, isSelectable: false,
                              highlightMarks: [.init(range: range, colorValue: color.value)])
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
    }

    private func replacementSnapshot(for color: ReadingAnnotationColor) throws -> (Replacement, [ReadingHighlight]) {
        let highlights = try context.fetch(FetchDescriptor<ReadingHighlight>())
        let targets = matchingHighlights(in: highlights, colorValue: color.value)
        return (Replacement(color: color, ids: Set(targets.map(\.persistentModelID)), totalCount: highlights.count), targets)
    }

    private func prepareReplacement() {
        guard let color = ReadingAnnotationColor(colorValue) else { return }
        do {
            let (snapshot, _) = try replacementSnapshot(for: color)
            confirmation = snapshot
            targetsChanged = false
        } catch {
            showsReadError = true
        }
    }

    private func apply(_ replacement: Replacement) {
        do {
            let (snapshot, targets) = try replacementSnapshot(for: replacement.color)
            guard snapshot.ids == replacement.ids, snapshot.totalCount == replacement.totalCount else {
                var revised = snapshot
                revised.id = replacement.id
                confirmation = revised
                targetsChanged = true
                return
            }
            guard !targets.isEmpty else { return }

            let modifiedAt = Date.now
            for highlight in targets {
                highlight.colorValue = replacement.color.value
                highlight.modifiedAt = modifiedAt
            }
            try ReadingAnnotationStore.save(context)
            updatedCount = targets.count
            confirmation = nil
        } catch {
            context.rollback()
            showsError = true
        }
    }
}
