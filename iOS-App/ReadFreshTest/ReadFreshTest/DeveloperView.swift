//
//  DeveloperView.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2024/1/4.
//

#if DEBUG
import SwiftUI
import SwiftData

struct DeveloperView: View {
    @Environment(\.modelContext) var modelContext
    @AppStorage(UserDefaultsDataKeys.localVersion) private var localVersion = 0
    @State private var showdata = false
    @State private var isResetConfirmationPresented = false
    let reads: [ReadData_v2]
    
    var body: some View {
        Form {
            Section {
                Text("local版本：\(localVersion)")
                Text("模型資料數\(reads.count)")
            }
            
            Section {
                Button("刪除模型與重置版本", role: .destructive) {
                    isResetConfirmationPresented = true
                }
                
                Button("Read") {
                    showdata.toggle()
                }
                if showdata {
                    if reads.isEmpty {
                        Text("No Data")
                    } else {
                        let nowDate = Date.now
                        
                        Text("\(reads[0].section_name)\n")
                        Text("\(reads[0].outline[0].context[7])\n")
                        Text("\(reads[0].day_messages[0].data[0].context[0])")
                        Text("現在時間： \(nowDate.formatted(date: .complete, time: .complete))")
                    }
                    
                }
            }
        }
        .navigationTitle("開發工具")
        .confirmationDialog(
            "要清除本機閱讀資料並重置版本嗎？",
            isPresented: $isResetConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("清除並重置", role: .destructive) {
                do {
                    try modelContext.delete(model: ReadData_v2.self)
                    localVersion = 0
                } catch {
                    print("Failed to delete Read data: \(error)")
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}
#endif
