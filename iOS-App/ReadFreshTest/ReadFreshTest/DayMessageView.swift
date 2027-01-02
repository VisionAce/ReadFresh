//
//  dayMessageView.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2023/12/27.
//

import SwiftUI
import SwiftData

struct DayMessageView: View {
    let read: ReadData_v2
    let dayPicker: String
    let searchMatches: [ReadingParagraph.ID: [ReadingSearchLocation.Match]]
    let searchHit: ReadingSearchHit?
    let onAddNote: (String) -> Void
    @Environment(\.modelContext) private var modelContext
    @State private var readingIdentity: ReadingMessageIdentity?
    @AppStorage(UserDefaultsDataKeys.fontSize) private var fontSize: Double = 18.0
    @AppStorage(UserDefaultsDataKeys.lineSpacingSize) private var lineSpacingSize: Double = 8.0
    
    @GestureState private var magnifyBy = 1.0
    @State private var lastGestureState = 0.0
    private let colorData = ColorData()

    var magnification: some Gesture {
        MagnifyGesture()
            .updating($magnifyBy) { value, gestureState, transaction in
                
                gestureState = value.magnification
                //print("\(gestureState)")
            }
            .onChanged { value in
                fontSize += min(0.5,max(-0.5,(value.magnification - lastGestureState))) * 10
                //print("Size: \(value.magnification - lastGestureState)")
                fontSize = min(50,max(18,fontSize))
                //print("fontSize: \(fontSize)")
                lastGestureState = value.magnification
                //print("lastGestureState: \(lastGestureState)")
            }
    }
    
    init(read: ReadData_v2, dayPicker: String,
         searchMatches: [ReadingParagraph.ID: [ReadingSearchLocation.Match]] = [:],
         searchHit: ReadingSearchHit? = nil, onAddNote: @escaping (String) -> Void) {
        self.read = read
        self.dayPicker = dayPicker
        self.searchMatches = searchMatches
        self.searchHit = searchHit
        self.onAddNote = onAddNote
        //This changes the "thumb" that selects between items
        UISegmentedControl.appearance().selectedSegmentTintColor = colorData.uiColor
        
        //This changes the color for the whole "bar" background
        UISegmentedControl.appearance().backgroundColor = .lightText
        
        
        //This will change the font size
        UISegmentedControl.appearance().setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 17) ], for: .highlighted)
        UISegmentedControl.appearance().setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 15) ], for: .normal)
        
        //these lines change the text color for various states
        UISegmentedControl.appearance().setTitleTextAttributes([.foregroundColor : UIColor.cyan], for: .highlighted)
        UISegmentedControl.appearance().setTitleTextAttributes([.foregroundColor : UIColor.white], for: .selected)
    }
    
    var body: some View {
        let content = ReadingParagraphs(paragraphs: read.readingParagraphs(in: dayPicker), documentID: read.id, fontSize: fontSize, lineSpacing: lineSpacingSize,
                                        fixesVerticalSize: dayPicker != "綱要", onAddNote: onAddNote, searchMatches: searchMatches, searchHit: searchHit)
        Group {
            if let readingIdentity, readingIdentity.documentID == read.id,
               case .success(let container) = ReadingAnnotationStore.container {
                HighlightedReadingParagraphs(identity: readingIdentity, section: dayPicker, content: content)
                    .modelContainer(container)
            } else {
                content
            }
        }
        .task(id: read.id) {
            readingIdentity = read.readingIdentity(in: modelContext)
        }
        .lineSpacing(lineSpacingSize)
        .font(.system(size: fontSize))
        .contentShape(Rectangle())
        .gesture(magnification)
    }
}

extension ReadData_v2 {
    func readingParagraphs(in dayPicker: String) -> [ReadingParagraph] {
        let isOutline = dayPicker == "綱要"
        let pages = isOutline ? outline : day_messages.filter { $0.day == dayPicker }.flatMap(\.data)
        return pages.enumerated().flatMap { pageIndex, page -> [ReadingParagraph] in
            let firstIndex = page.context.firstIndex { $0.contains(isOutline ? "詩歌：" : "晨興餧養") }
            guard let start = firstIndex ?? (isOutline ? 0 : nil) else { return [] }
            return (start..<page.context.count).map { index in
                ReadingParagraph(id: .init(page: page.page, pageIndex: pageIndex, paragraphIndex: index),
                                 text: "\(page.context[index])\n")
            }
        }
    }
}
