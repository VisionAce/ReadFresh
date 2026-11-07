//
//  ReadFreshTestApp.swift
//  ReadFreshTest
//
//  Created by 褚宣德 on 2023/12/4.
//

import SwiftUI
import FirebaseCore
import FirebaseFirestore
import SwiftData
import UserNotifications
import FirebaseMessaging
import CloudKit

class AppDelegate: NSObject, UIApplicationDelegate {
    let gcmMessageIDKey = "gcm.message_id"

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        FirebaseApp.configure()

        Messaging.messaging().delegate = self

        if #available(iOS 10.0, *) {
          // For iOS 10 display notification (sent via APNS)
          UNUserNotificationCenter.current().delegate = self

          let authOptions: UNAuthorizationOptions = [.alert, .badge, .sound]
          UNUserNotificationCenter.current().requestAuthorization(
            options: authOptions,
            completionHandler: {_, _ in })
        } else {
          let settings: UIUserNotificationSettings =
          UIUserNotificationSettings(types: [.alert, .badge, .sound], categories: nil)
          application.registerUserNotificationSettings(settings)
        }

        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {

      if let messageID = userInfo[gcmMessageIDKey] {
        print("Message ID: \(messageID)")
      }

      print(userInfo)

      completionHandler(UIBackgroundFetchResult.newData)
    }
}


@main
struct ReadFreshTestApp: App {
    // register app delegate for Firebase setup
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var readingCloudSync = ReadingCloudSync()

    private static let readingStore = Result {
        let schema = Schema([ReadData_v2.self])
        let configuration = ModelConfiguration(schema: schema, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [configuration])
    }
    
    var body: some Scene {
        
        WindowGroup {
            Group {
                switch Self.readingStore {
                case .success(let container):
                    AppStoreVersionView()
                        .modelContainer(container)
                case .failure:
                    ContentUnavailableView("無法開啟閱讀資料", systemImage: "book.closed",
                                           description: Text("請重新開啟 App 再試一次。"))
                }
            }
                .environment(readingCloudSync)
                .task {
                    readingCloudSync.setForeground(scenePhase == .active)
                }
                .onChange(of: scenePhase) { _, phase in
                    readingCloudSync.setForeground(phase == .active)
                }
                .onReceive(NotificationCenter.default.publisher(for: ReadingAnnotationStore.didChange)) { _ in
                    readingCloudSync.requestSync(allowBackgroundCompletion: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                    readingCloudSync.accountChanged()
                }
        }
        
    }
}
