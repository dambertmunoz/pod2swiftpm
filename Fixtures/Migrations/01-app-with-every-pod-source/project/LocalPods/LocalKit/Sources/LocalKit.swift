import Courier
import Glide
import Palette

public enum LocalKit {
    public static func headline(_ text: String) -> String {
        let message = CRRMessage(text: text)
        return "\(message.text) \(PaletteColor(hex: "#000000").hex) \(Glide.ease(0.5)) v\(CRRMessage.version())"
    }
}
