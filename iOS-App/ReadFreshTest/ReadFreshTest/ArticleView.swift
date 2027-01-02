//
//  ArticleView.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2024/1/9.
//

import SwiftUI
import SwiftData

struct ArticleView: View {
    var size: CGSize
    var safeArea: EdgeInsets
    let read : ReadData_v2
    @Environment(\.modelContext) private var modelContext
    /// View Properties
    @State private var offsetY: CGFloat = 0
    @State private var dayPicker: String
    let searchHit: ReadingSearchHit?
    let searchMatches: [ReadingSearchPassage: [ReadingParagraph.ID: [ReadingSearchLocation.Match]]]
    @State private var notesScope: ReadingNoteScope?
    @AppStorage(UserDefaultsDataKeys.fontSize) private var fontSize: Double = 18.0
    @AppStorage(UserDefaultsDataKeys.toggleDarkMode) private var toggleDarkMode = false
    
    @State private var colorData = ColorData()
    
    init(size: CGSize, safeArea: EdgeInsets, read: ReadData_v2, searchHit: ReadingSearchHit? = nil,
         searchMatches: [ReadingSearchPassage: [ReadingParagraph.ID: [ReadingSearchLocation.Match]]] = [:]) {
        self.size = size
        self.safeArea = safeArea
        self.read = read
        self.searchHit = searchHit
        self.searchMatches = searchMatches
        _dayPicker = State(initialValue: searchHit?.section ?? "綱要")
    }

    var days: [String] {
        var res = ["綱要"]
        for title in read.day_messages {
            res.append(title.day)
        }
        return res
    }

    private var headerHeight: CGFloat {
        max(140, size.height * 0.3) + safeArea.top
    }

    private var collapsedHeaderHeight: CGFloat {
        55 + safeArea.top
    }
    
    var body: some View {
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        HeaderView()
                            .padding(.bottom)
                            .zIndex(1000)

                        let passage = ReadingSearchPassage(documentID: read.id, section: dayPicker)
                        DayMessageView(read: read, dayPicker: dayPicker,
                                       searchMatches: searchMatches[passage] ?? [:],
                                       searchHit: searchHit?.section == dayPicker ? searchHit : nil) { excerpt in
                            openNotes(excerpt: excerpt)
                        }
                            .frame(maxWidth: 600, alignment: .leading)
                            .padding(.horizontal)
                            .frame(maxWidth: .infinity)
                        ForEach(0..<8, id: \.self) { _ in
                            Spacer()
                        }
                    }
                    .id(ViewIDKeys.scrollviewID)
                    .background {
                        ScrollDetector { offset in
                            DispatchQueue.main.async {
                                offsetY = -offset
                            }
                        } onDraggingEnd: { offset, velocity in
                            let targetEnd = offset + (velocity * 45)
                            if targetEnd < (headerHeight - collapsedHeaderHeight - 10) && targetEnd > 0 {
                                withAnimation(.interactiveSpring(response: 0.55, dampingFraction: 0.65, blendDuration: 0.65)) {
                                    scrollProxy.scrollTo(ViewIDKeys.scrollviewID, anchor: .top)
                                }
                            }
                        }
                    }
                    .onChange(of: dayPicker) {
                        guard searchHit?.section != dayPicker else { return }
                        withAnimation {
                            scrollProxy.scrollTo(ViewIDKeys.scrollviewID, anchor: .top)
                            DispatchQueue.main.async {
                                offsetY = 0
                            }
                        }
                    }
                }
                .onChange(of: searchHit) {
                    if let searchHit { dayPicker = searchHit.section }
                }
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        withAnimation {
                            scrollProxy.scrollTo(ViewIDKeys.scrollviewID, anchor: .top)
                            DispatchQueue.main.async {
                                offsetY = 0
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .symbolRenderingMode(.palette)
                            .font(.largeTitle)
                            .padding()
                            .foregroundStyle(Color.white.gradient, colorData.themeColor.gradient)
                    }
                    .accessibilityLabel("回到頂端")
                    .padding(.trailing, 5)
                    .padding(.bottom, searchHit == nil ? 50 : 0)
                }
            }
        .font(.system(size: fontSize))
        .sheet(item: $notesScope) { scope in
            ReadingNotesSheet(scope: scope)
        }
    }

    private func openNotes(excerpt: String) {
        let identity = read.readingIdentity(in: modelContext)
        notesScope = ReadingNoteScope(messageID: identity.messageID, origin: .init(read: read), section: dayPicker,
                                      legacyMessageIDs: identity.legacyMessageIDs, excerpt: excerpt)
    }
    
    /// Header View
    @ViewBuilder
    func HeaderView() -> some View {
        /// Converting Offset into Progress
        /// Limiting it to 0 - 1
        let progress = min(1, max(0, -offsetY / (headerHeight - collapsedHeaderHeight)))
        GeometryReader { _ in
            ZStack {
                UnevenRoundedRectangle(cornerRadii: .init(
                    topLeading: 10,
                    topTrailing: 10
                ))
//                .fill(toggleDarkMode ? Color.black.gradient : colorData.themeColor.gradient)
                .fill(toggleDarkMode ? Color.black.gradient : Color.white.gradient)
                
                VStack(spacing: 10) {
                    
                    TitleIView(read: read)
                        .padding([.horizontal, .top])
                    
                    Picker("Day", selection: $dayPicker) {
                        ForEach(days, id: \.self) {
                            Text($0)
                        }
                    }
                    .pickerStyle(.palette)
                        .font(.title2)
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                        /// Scaling Text Little Bit
                        .scaleEffect(1 - (progress * 0.05))
                        /// Moving Text Little Bit
                        /// 3 -> 10 (Spacing) ; 0.3 (Image Scaling)
                        .offset(y: -3 * progress)
                }
                .padding(.top, safeArea.top)
                .padding(.bottom, 10)
            }
            /// Resizing Header
            .frame(height: max(collapsedHeaderHeight, headerHeight + offsetY), alignment: .bottom)
            /// Sticking to the Top
            .offset(y: -offsetY)

        }
        .frame(height: headerHeight)
        
    }
    
}
