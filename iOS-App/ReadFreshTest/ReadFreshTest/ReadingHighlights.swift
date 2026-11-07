import SwiftData
import SwiftUI

struct ReadingParagraph: Identifiable {
    struct ID: Hashable {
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

    init(messageID: String, documentID: String, section: String, paragraph: ReadingParagraph, range: NSRange, excerpt: String) {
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
    var highlights: [ReadingHighlight] = []
    var onToggleHighlight: ((ReadingParagraph, [NSRange], [ReadingHighlight]) -> Void)? = nil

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
                               onAddNote: onAddNote, highlightRanges: paragraphMarks.map(\.range),
                               onToggleHighlight: onToggleHighlight.map { toggle in
                    { ranges in
                        let overlapping = paragraphMarks.filter { mark in
                            ranges.contains { NSIntersectionRange($0, mark.range).length > 0 }
                        }
                        toggle(paragraph, ranges, overlapping.map(\.highlight))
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
        markedContent.highlights = highlights
        markedContent.onToggleHighlight = toggle
        return markedContent.alert("無法儲存重點標記", isPresented: $showsSaveError) {
            Button("好", role: .cancel) {}
        }
    }

    private func toggle(_ paragraph: ReadingParagraph, _ ranges: [NSRange], _ overlapping: [ReadingHighlight]) {
        if overlapping.isEmpty {
            for range in ranges {
                guard let selection = Range(range, in: paragraph.text) else { continue }
                let excerpt = String(paragraph.text[selection])
                guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                context.insert(ReadingHighlight(messageID: identity.messageID, documentID: identity.documentID, section: section,
                                                paragraph: paragraph, range: range, excerpt: excerpt))
            }
        } else {
            for highlight in overlapping {
                if let id = highlight.backupID {
                    context.insert(ReadingAnnotationDeletion(key: .highlight(id), modifiedAt: .now))
                }
                context.delete(highlight)
            }
        }
        do {
            try ReadingAnnotationStore.save(context)
        } catch {
            context.rollback()
            showsSaveError = true
        }
    }
}
