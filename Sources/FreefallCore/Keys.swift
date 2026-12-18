import Foundation

/// Named keys the model may send, mapped to macOS virtual key codes.
public enum Keys {
    public enum Modifier { case command, control, option, shift }

    public static func modifier(_ k: String) -> Modifier? {
        switch k.uppercased() {
        case "CMD", "COMMAND", "META", "SUPER", "WIN": return .command
        case "CTRL", "CONTROL": return .control
        case "ALT", "OPTION", "OPT": return .option
        case "SHIFT": return .shift
        default: return nil
        }
    }

    public static func code(_ k: String) -> UInt16? {
        named[k.uppercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: k == " " ? " " : "")]
    }

    private static let named: [String: UInt16] = [
        "ENTER": 36, "RETURN": 36, "TAB": 48, "SPACE": 49, " ": 49, "BACKSPACE": 51, "DELETE": 117, "DEL": 117,
        "ESC": 53, "ESCAPE": 53, "LEFT": 123, "ARROWLEFT": 123, "RIGHT": 124, "ARROWRIGHT": 124,
        "DOWN": 125, "ARROWDOWN": 125, "UP": 126, "ARROWUP": 126, "HOME": 115, "END": 119,
        "PAGEUP": 116, "PAGEDOWN": 121, "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97,
        "F7": 98, "F8": 100, "F9": 101, "F10": 109, "F11": 103, "F12": 111,
    ]
}
