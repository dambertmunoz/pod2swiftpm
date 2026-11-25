import SwiftUI

@available(macOS 10.15, *)
public struct AuroraBanner: View {
    public init() {}

    public var body: some View {
        VStack {
            Text("AuroraKit \(AuroraBase.version)")
            Text(AuroraCore.greeting())
        }
    }
}
