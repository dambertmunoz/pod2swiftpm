import SwiftUI
import AuroraKit

@main
struct AppBApp: App {
    var body: some Scene {
        WindowGroup {
            VStack {
                Text("App B")
                Text(AuroraCore.greeting())
            }
        }
    }
}
