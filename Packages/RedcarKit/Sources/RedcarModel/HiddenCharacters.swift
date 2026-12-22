extension String {
    /// Whether some of it can't be seen, or changes the order in which the rest is shown.
    public var hasHiddenCharacters: Bool { contains(where: \.hidesSomething) }

    /// With a visible code such as ⟨U+202E⟩ for each of those, for text someone decides on.
    public var showingHiddenCharacters: String {
        guard hasHiddenCharacters else { return self }
        return reduce(into: "") { shown, character in
            guard character.hidesSomething else { return shown.append(character) }
            for scalar in character.unicodeScalars {
                if scalar.isHidden { shown += "⟨U+\(scalar.hexCode)⟩" } else { shown.unicodeScalars.append(scalar) }
            }
        }
    }
}

private extension Character {
    var hidesSomething: Bool {
        // An ordinary line end on Windows, and one character to Swift.
        guard self != "\r\n", let first = unicodeScalars.first else { return false }
        // Many emoji are joined or chosen by characters that are invisible by themselves.
        let isEmoji = !first.isASCII && first.properties.isEmoji
        return unicodeScalars.contains { $0.isHidden && !(isEmoji && ($0 == "\u{200D}" || $0 == "\u{FE0F}")) }
    }
}

private extension Unicode.Scalar {
    var isHidden: Bool {
        if self == "\n" || self == "\t" { return false }
        return switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: properties.isDefaultIgnorableCodePoint
        }
    }

    var hexCode: String {
        let code = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - code.count)) + code
    }
}
