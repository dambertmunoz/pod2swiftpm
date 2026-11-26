import Foundation

public enum Fusion {
    /// Calls the Objective-C half of the module, re-exported by the split.
    public static func greeting() -> String { FUSBridge.greeting() }
}
