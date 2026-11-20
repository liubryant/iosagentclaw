import Foundation

/// UI-only localization. Conversation text, prompts and wire-format markers stay unchanged.
enum L10n {
    private static let placeholderPattern = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)
    static func text(_ value: Message, bundle: Bundle = .main) -> String {
        let translated = bundle.localizedString(forKey: value.key, value: value.key, table: "Localizable")
        guard !value.arguments.isEmpty else { return translated }
        let result = NSMutableString(string: translated)
        for match in placeholderPattern.matches(in: translated, range: NSRange(translated.startIndex..., in: translated)).reversed() {
            let indexString = (translated as NSString).substring(with: match.range(at: 1))
            if let index = Int(indexString), value.arguments.indices.contains(index) {
                result.replaceCharacters(in: match.range, with: value.arguments[index])
            }
        }
        return result as String
    }

    struct Message: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
        let key: String
        let arguments: [String]

        init(stringLiteral value: String) { key = value; arguments = [] }
        init(stringInterpolation: StringInterpolation) {
            key = stringInterpolation.key
            arguments = stringInterpolation.arguments
        }

        struct StringInterpolation: StringInterpolationProtocol {
            var key = ""
            var arguments: [String] = []
            init(literalCapacity: Int, interpolationCount: Int) {
                key.reserveCapacity(literalCapacity)
                arguments.reserveCapacity(interpolationCount)
            }
            mutating func appendLiteral(_ literal: String) { key += literal }
            mutating func appendInterpolation<T>(_ value: T) {
                key += "{\(arguments.count)}"
                arguments.append(String(describing: value))
            }
        }
    }
}
