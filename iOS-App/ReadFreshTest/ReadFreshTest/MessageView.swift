//
//  MessageView.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2023/12/8.
//

import SwiftUI

enum ReadingWeek {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei") ?? .gmt
        return calendar
    }()
    private static let weekFormat = Date.ISO8601FormatStyle(timeZone: calendar.timeZone)
        .year().month().day().dateSeparator(.dash)

    private static func assignedWeek(for read: ReadData_v2) -> Date? {
        guard let value = read.readingWeek,
              let monday = try? weekFormat.parse(value),
              weekFormat.format(monday) == value,
              calendar.component(.weekday, from: monday) == 2 else { return nil }
        return monday
    }

    static func referenceDate(at now: Date) -> Date? {
        // Advancing four hours makes the Taipei reading week roll over Sunday at 20:00.
        let shiftedDate = now.addingTimeInterval(4 * 60 * 60)
        guard let week = calendar.dateInterval(of: .weekOfYear, for: shiftedDate) else { return nil }
        // Monday noon is within both Taipei- and UTC-midnight weekly records.
        return calendar.date(byAdding: .hour, value: 12, to: week.start)
    }

    static func archivedReads(from reads: [ReadData_v2], at now: Date) -> [ReadData_v2] {
        guard let reference = referenceDate(at: now) else { return [] }
        let currentWeek = calendar.startOfDay(for: reference)
        return reads.filter { read in
            if let assigned = assignedWeek(for: read) { return assigned < currentWeek }
            return read.ended_day <= reference
        }
    }

    static func displayedReads(from reads: [ReadData_v2], at now: Date) -> [ReadData_v2] {
        guard let reference = referenceDate(at: now) else { return [] }
        let currentWeek = calendar.startOfDay(for: reference)

        let current = reads.filter { read in
            guard (read.section_number.contains("第") || read.section_number.contains("週")),
                  !read.section_number.contains(" ") else { return false }
            if let assigned = assignedWeek(for: read) { return assigned == currentWeek }
            return read.started_day <= reference && reference < read.ended_day
        }

        var latest: [ReadData_v2] = []
        for read in current {
            if let index = latest.firstIndex(where: {
                $0.section_number == read.section_number && $0.training_topic == read.training_topic
            }) {
                if read.created_day > latest[index].created_day {
                    latest[index] = read
                }
            } else {
                latest.append(read)
            }
        }
        return latest
    }
}

struct MessageView: View {
    let reads: [ReadData_v2]
    @State private var weekPickerIndex = 0
    @State private var showsSearch = false

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { timeline in
                let currentReads = ReadingWeek.displayedReads(from: reads, at: timeline.date)
                let index = currentReads.indices.contains(weekPickerIndex) ? weekPickerIndex : 0
                VStack {
                    HStack(spacing: 4) {
                        if currentReads.isEmpty {
                            Spacer()
                        } else if currentReads.count == 1 {
                            Text(currentReads[index].section_number)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 31)
                                .background(ColorData().themeColor, in: Capsule())
                        } else if Set(currentReads.map(\.section_number)).count < currentReads.count {
                            weekPicker(currentReads, index: index, showsTopic: true)
                                .pickerStyle(.menu)
                                .frame(maxWidth: .infinity)
                        } else {
                            weekPicker(currentReads, index: index, showsTopic: false)
                                .pickerStyle(.palette)
                        }
                        ReadingSearchButton { showsSearch = true }
                    }
                    .padding(.horizontal)

                    if currentReads.isEmpty {
                        List {
                            ContentUnavailableView(
                                "沒有資料",
                                systemImage: "swiftdata",
                                description: Text("請開啟網路後重啟App，或等待資料更新，謝謝～\n\n下拉可刷新頁面")
                            )
                        }
                    } else {
                        GeometryReader { geometry in
                            ArticleView(size: geometry.size, safeArea: geometry.safeAreaInsets, read: currentReads[index])
                                .ignoresSafeArea(.all, edges: .top)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showsSearch) {
            ReadingSearchView(reads: reads, initialScope: .current)
        }
    }

    private func weekPicker(_ reads: [ReadData_v2], index: Int, showsTopic: Bool) -> some View {
        Picker("週次", selection: Binding(get: { index }, set: { weekPickerIndex = $0 })) {
            ForEach(reads.indices, id: \.self) { offset in
                let read = reads[offset]
                Text(showsTopic ? "\(read.section_number) · \(read.training_topic)" : read.section_number)
                    .tag(offset)
            }
        }
    }
}

#Preview {
    MessageView(reads: [])
}
