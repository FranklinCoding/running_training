import Foundation

/// How much of each place there is to open, in square metres.
///
/// The map opens streets, paths and the blocks they go round, so a
/// percentage has to be a share of the same thing. Not a share of the
/// land: nobody walks every square metre of Prospect Park, and a number
/// that cannot reach 100% is a number that means nothing at the top end.
/// This is what the map would show as open if you walked every street,
/// path, plaza and stair in the place, and every block they go round.
///
/// Worked out when the map data is built, from the street map and the
/// city's own boundaries, and bundled. Two and a half kilobytes.
public struct OpenableGround: Sendable {
    private let byCode: [String: Double]

    public init(data: Data) throws {
        var reader = Reader(data: data)
        guard try reader.bytes(4) == Array("RCHO".utf8), try reader.u32() == 1 else {
            throw Failure.notTheRightFile
        }
        var byCode: [String: Double] = [:]
        let count = Int(try reader.u32())
        byCode.reserveCapacity(count)
        for _ in 0..<count {
            let length = Int(try reader.u8())
            let code = String(decoding: try reader.bytes(length), as: UTF8.self)
            byCode[code] = Double(try reader.u32())
        }
        self.byCode = byCode
    }

    public init(_ byCode: [String: Double]) { self.byCode = byCode }

    public enum Failure: Error { case notTheRightFile, truncated }

    /// Square metres that could be opened in a place, or nil where there
    /// is nothing to open — a stretch of water, an airport.
    public func squareMetres(of code: String) -> Double? {
        guard let value = byCode[code], value > 0 else { return nil }
        return value
    }

    /// The same, added up over several places: a borough from its
    /// neighbourhoods, the city from its boroughs.
    public func squareMetres(of codes: [String]) -> Double {
        codes.reduce(0) { $0 + (byCode[$1] ?? 0) }
    }

    public var all: [String: Double] { byCode }

    struct Reader {
        let data: Data
        var offset = 0
        mutating func bytes(_ count: Int) throws -> [UInt8] {
            guard offset + count <= data.count else { throw Failure.truncated }
            defer { offset += count }
            return Array(data[(data.startIndex + offset)..<(data.startIndex + offset + count)])
        }
        mutating func u8() throws -> UInt8 { try bytes(1)[0] }
        mutating func u32() throws -> UInt32 {
            let b = try bytes(4)
            return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
        }
    }
}
