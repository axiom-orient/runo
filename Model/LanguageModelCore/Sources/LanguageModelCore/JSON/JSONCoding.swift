import Foundation

public extension JSONEncoder {
    static func runo(sortedKeys: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        if sortedKeys {
            encoder.outputFormatting = [.sortedKeys]
        }
        return encoder
    }
}

public extension JSONDecoder {
    static func runo() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
