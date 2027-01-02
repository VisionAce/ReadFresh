//
//  SettingView.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2023/12/25.
//

import SwiftUI

struct SettingView: View {
    @Environment(ReadingCloudSync.self) private var readingCloudSync
    @AppStorage(UserDefaultsDataKeys.fontSize) private var fontSize: Double = 18.0
    @AppStorage(UserDefaultsDataKeys.lineSpacingSize) private var lineSpacingSize: Double = 8.0
    
    @AppStorage(ReadingAnnotationColor.highlightDefaultKey)
    private var highlightDefault = ReadingAnnotationColor.highlightDefaultValue

    @State private var color: Color = Color.brown
    @State private var colorData = ColorData()
    
    let reads: [ReadData_v2]
    var body: some View {
        NavigationStack {
            
            Form {
                #if DEBUG
                Section {
                    NavigationLink {
                        DeveloperView(reads: reads)
                    } label: {
                        Label("開發工具", systemImage: "wrench.and.screwdriver")
                    }
                }
                #endif

                Section("顏色") {
                    ColorPicker("選擇您要的主題顏色", selection: $color)
                        .padding(.horizontal)
                        .onChange(of: color) {
                            colorData.saveColor(color: color)
                            color = colorData.loadColor()
                        }
                }
                
                Section {
                    ReadingAnnotationPalette(selection: Binding(
                        get: { ReadingAnnotationColor.effectiveHighlightValue(highlightDefault) },
                        set: { if let value = $0 { highlightDefault = value } }
                    ))
                } header: {
                    Text("預設重點顏色")
                } footer: {
                    Text("在正文點「畫重點」時，新標記會使用這個顏色。")
                }

                Section("關於") {
                    NavigationLink("關於＆聯絡方式", destination: AboutView())
                        .padding(.horizontal)
                }

                Section {
                    Toggle("使用 iCloud 自動備份與同步", isOn: Binding(
                        get: { readingCloudSync.isEnabled },
                        set: { readingCloudSync.setEnabled($0) }
                    ))
                    if readingCloudSync.isEnabled {
                        LabeledContent("同步狀態", value: readingCloudSync.status)
                        if let details = readingCloudSync.failureDetails {
                            Text(details)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        if let lastSync = readingCloudSync.lastSync {
                            LabeledContent("上次同步", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                        }
                        Button("立即同步") {
                            readingCloudSync.requestSync(allowBackgroundCompletion: true)
                        }
                    }
                    NavigationLink("備份與還原") {
                        ReadingBackupView(reads: reads)
                    }
                } header: {
                    Text("筆記資料")
                } footer: {
                    Text("換機或重裝後，請用原本的 Apple 帳號開啟同步，以取回先前已同步的筆記、摘錄與畫重點。若備份是存在 iCloud Drive 的 JSON 檔，請到「備份與還原」選取檔案。")
                }
                
                Section("文本設定") {
                    HStack {
                        Image(systemName: "character.bubble.fill.zh")
                            .foregroundStyle(colorData.themeColor)
                        Text("字級 \(fontSize, specifier: "%.0f")")
                        Slider(value: $fontSize,
                               in: 18...50,
                               step: 1)
                    }
                    .padding(.horizontal)
                    
                    HStack {
                        Image(systemName: "line.horizontal.star.fill.line.horizontal")
                            .foregroundStyle(colorData.themeColor)
                        Text("行距 \(lineSpacingSize, specifier: "%.0f")")
                        Slider(value: $lineSpacingSize,
                               in: 8...20,
                               step: 1)
                    }
                    .padding(.horizontal)
                }
                
                
                
                Section("顯示") {
                    SelectableText(
                        text: """
                        哥林多前書 10:23-24 RCUV
                        
                        「凡事都可行」，但不都有益處。「凡事都可行」，但不都造就人。 無論甚麼人，不要求自己的益處，而要求別人的益處。
                        """,
                        fontSize: fontSize,
                        lineSpacing: lineSpacingSize,
                        isSelectable: false
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal)
                    .containerShape(Rectangle())
                }

            }
            .navigationTitle("設定")
            .onAppear {
                color = colorData.loadColor()
            }
        }
        
    }
}


//#Preview {
//    SettingView()
//}
