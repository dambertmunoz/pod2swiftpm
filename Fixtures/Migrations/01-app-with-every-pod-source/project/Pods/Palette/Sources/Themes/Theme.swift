import Foundation

public enum Theme {
    public static let accent = PaletteColor(hex: "#3366FF")

    /// The bundled theme list; CocoaPods copied it next to the app, SwiftPM into Bundle.module.
    public static func bundledThemes() -> Data? {
        Bundle.module.url(forResource: "themes", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
    }
}
