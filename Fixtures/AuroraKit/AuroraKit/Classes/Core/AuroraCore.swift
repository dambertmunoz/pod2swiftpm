import Foundation


enum AuroraResources {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        return Bundle.module
        #else
        return Bundle.main
        #endif
    }
}

public enum AuroraCore {
    /// Reads the text resource shipped with the Core subspec.
    public static func greeting() -> String {
        let b = AuroraResources.bundle
        let url = b.url(forResource: "greeting", withExtension: "txt", subdirectory: "AuroraKit/Assets")
            ?? b.url(forResource: "greeting", withExtension: "txt")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "resource missing"
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
