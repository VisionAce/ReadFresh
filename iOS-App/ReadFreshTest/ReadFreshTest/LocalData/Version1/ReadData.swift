//
//  ReadData.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2023/12/7.
//

import Foundation
import SwiftData

@Model
class ReadData_v2: Identifiable {
    @Attribute(.unique)var id: String
    var noteMessageID: String?
    var readingWeek: String?
    var created_day: Date

    var day_messages = [DayMessage]()
    var ended_day: Date

    var outline = [ContextString]()
    var section_name: String
    var section_number: String
    var started_day: Date
    var training_name: String
    var training_topic: String
    var training_year: String
    var type: String
    
    init(id: String, created_day: Date, ended_day: Date, section_name: String, section_number: String, started_day: Date, training_name: String, training_topic: String, training_year: String, type: String) {
        self.id = id
        self.created_day = created_day
        self.ended_day = ended_day
        self.section_name = section_name
        self.section_number = section_number
        self.started_day = started_day
        self.training_name = training_name
        self.training_topic = training_topic
        self.training_year = training_year
        self.type = type
    }
}

extension ReadData_v2 {
    var legacyNoteMessageID: String? {
        let fields = [training_year, training_name, section_number]
        guard fields.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        // Match the publisher's message-v1 format, including UTF-8 lengths.
        let parts = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return "message-v1:\(Int(started_day.timeIntervalSince1970)):\(parts)"
    }
}

struct ReadingMessageIdentity {
    let documentID: String
    let messageID: String
    let legacyMessageIDs: [String]

    var messageIDs: [String] { legacyMessageIDs + [messageID] }
}

extension ReadData_v2 {
    func readingIdentity(in modelContext: ModelContext) -> ReadingMessageIdentity {
        let start = self.started_day
        let explicitID = self.noteMessageID
        let descriptor = FetchDescriptor<ReadData_v2>(predicate: #Predicate {
            $0.started_day == start || (explicitID != nil && $0.noteMessageID == explicitID)
        })
        let candidates = (try? modelContext.fetch(descriptor)) ?? [self]
        return readingIdentity(among: candidates)
    }

    func readingIdentity(among candidates: [ReadData_v2]) -> ReadingMessageIdentity {
        let explicitID = self.noteMessageID
        let legacyID = self.legacyNoteMessageID
        let related = candidates.filter {
            (explicitID != nil && $0.noteMessageID == explicitID)
                || (legacyID != nil && $0.legacyNoteMessageID == legacyID)
        }
        let explicitIDs = Set(related.compactMap(\.noteMessageID))
        let messageID = explicitID ?? (explicitIDs.count == 1 ? explicitIDs.first : nil) ?? legacyID ?? self.id
        var aliases = Set(related.filter {
            $0.noteMessageID == messageID || ($0.noteMessageID == nil && explicitIDs.count <= 1)
        }.map(\.id))
        aliases.insert(self.id)
        if explicitIDs.count <= 1, let legacyID {
            aliases.insert(legacyID)
        }
        aliases.remove(messageID)
        return ReadingMessageIdentity(documentID: id, messageID: messageID, legacyMessageIDs: Array(aliases))
    }
}
