import Foundation

/// Everywhere you have been, as the map draws it.
///
/// Three kinds of thing, and the numbers are all three: stretches of street
/// and path that were walked, blocks closed by walking most of the way round
/// them, and open ground away from every path. Nothing here is recorded — it
/// is all worked out from the fixes, which are never touched, so it can be
/// thrown away and built again whenever the rules or the network change.
public struct ExploredNetwork: Sendable {
    /// How much of a block's edge has to be walked before the whole block
    /// fills in. Round the four sides of a city block and you have it.
    public static let blockThreshold = 0.90
    /// And the largest block that fills. Ten acres: a city block is one or
    /// two, and Prospect Park is five hundred, so walking the path round the
    /// park opens the path and not the park. Bigger places fill in path by
    /// path, which is what walking them is actually like.
    public static let largestFilledBlock = 10 * 4046.86

    public struct Stretch: Sendable {
        /// Covered intervals along the edge, merged, in metres from its start.
        public var intervals: [Interval] = []
        public var length: Double = 0

        public var coveredLength: Double { intervals.reduce(0) { $0 + ($1.to - $1.from) } }
        public var fraction: Double { length > 0 ? min(1, coveredLength / length) : 0 }
    }

    public struct Interval: Sendable, Equatable {
        public var from: Double
        public var to: Double
    }

    /// Per edge, what of it has been walked.
    public private(set) var stretches: [Int32: Stretch] = [:]
    /// Blocks filled in, by index into the network's blocks.
    public private(set) var filledBlocks: Set<Int32> = []
    /// Open ground, as recorded, with the radius to open around it.
    public private(set) var openGround: [[GeoCoordinate]] = []
    /// When each edge was first walked, so "what the last walk added" can be
    /// answered without keeping the walks themselves.
    public private(set) var firstWalked: [Int32: Double] = [:]

    private let network: StreetNetwork

    public init(network: StreetNetwork) {
        self.network = network
    }

    // MARK: Building

    public mutating func add(_ legs: [MapMatcher.Leg]) {
        for leg in legs { add(leg) }
    }

    public mutating func add(_ leg: MapMatcher.Leg) {
        for run in leg.runs {
            let edge = network.edges[Int(run.edge)]
            var stretch = stretches[run.edge] ?? Stretch(intervals: [], length: edge.length)
            stretch.length = edge.length
            stretch.intervals = Self.merge(stretch.intervals + [Interval(from: max(0, run.from),
                                                                         to: min(edge.length, run.to))])
            stretches[run.edge] = stretch
            if firstWalked[run.edge] == nil { firstWalked[run.edge] = leg.started }
        }
        openGround.append(contentsOf: leg.openGround)
        closeBlocks(touchedBy: leg.runs.map(\.edge))
    }

    /// Merges overlapping intervals, so walking a street twice is one stretch.
    static func merge(_ intervals: [Interval]) -> [Interval] {
        guard intervals.count > 1 else { return intervals }
        let sorted = intervals.sorted { $0.from < $1.from }
        var result = [sorted[0]]
        for interval in sorted.dropFirst() {
            // A stride of slack, so two walks down the same street that stop a
            // few centimetres apart are not two stretches.
            if interval.from <= result[result.count - 1].to + 1 {
                result[result.count - 1].to = max(result[result.count - 1].to, interval.to)
            } else {
                result.append(interval)
            }
        }
        return result
    }

    // MARK: Blocks

    /// How much of a block's edge has been walked.
    ///
    /// A block is bounded by stretches of street, and a stretch counts as
    /// walked if the roadway or either of its sidewalks was. That last part is
    /// the whole point: nobody on foot walks down the middle of the road, and
    /// if the two sidewalks counted separately then going round a block once
    /// would read as going round half of it.
    public func perimeterWalked(of block: Int32) -> Double {
        let boundary = network.boundary(of: Int(block))
        guard !boundary.isEmpty else { return 0 }
        var walked = 0.0
        var total = 0.0
        for edge in boundary {
            let length = network.edges[Int(edge)].length
            total += length
            walked += coveredLength(ofStreet: edge)
        }
        return total > 0 ? min(1, walked / total) : 0
    }

    /// How much of a stretch of street has been walked, in metres, counting
    /// its sidewalks as the street.
    ///
    /// Each sidewalk's own covered intervals are put back onto the street at
    /// the place the sidewalk runs, then the whole lot is merged. Both
    /// sidewalks of one block therefore cover the same stretch of street
    /// rather than two — which is right, because they are one block of one
    /// street, and walking both sides of it is not walking it twice.
    public func coveredLength(ofStreet edge: Int32) -> Double {
        let street = network.edges[Int(edge)]
        var intervals = stretches[edge]?.intervals ?? []
        for servant in network.servants[edge] ?? [] {
            guard let covered = stretches[servant], covered.length > 0 else { continue }
            let e = network.edges[Int(servant)]
            let span = (e.parentTo - e.parentFrom) * street.length
            guard span > 0.5 else { continue }
            for interval in covered.intervals {
                let from = e.parentFrom * street.length + interval.from / covered.length * span
                let to = e.parentFrom * street.length + interval.to / covered.length * span
                intervals.append(Interval(from: min(from, to), to: max(from, to)))
            }
        }
        return Self.merge(intervals).reduce(0) { $0 + min(street.length, $1.to) - max(0, $1.from) }
    }

    private mutating func closeBlocks(touchedBy edges: [Int32]) {
        var candidates = Set<Int32>()
        for edge in edges {
            let stretch = network.edges[Int(edge)].parent
            let key = stretch >= 0 ? stretch : edge
            for block in network.blocksAlong[key] ?? [] { candidates.insert(block) }
        }
        for block in candidates where !filledBlocks.contains(block) {
            guard network.blocks[Int(block)].area <= Self.largestFilledBlock else { continue }
            if perimeterWalked(of: block) >= Self.blockThreshold { filledBlocks.insert(block) }
        }
    }

    // MARK: What is drawn, and therefore counted

    /// One piece of the shape the map opens up.
    public enum Opening: Sendable {
        /// A stretch of street or path, with the width to open around it.
        case corridor(points: [GeoCoordinate], width: Double)
        /// A block, filled.
        case block(ring: [GeoCoordinate])
        /// Open ground, as walked, with the radius to open around it.
        case ground(points: [GeoCoordinate], width: Double)
    }

    /// Open ground opens wider than a path, because that is what being on a
    /// lawn is like: you are not on a line, you are in a place.
    public static let openGroundWidth = 26.0

    /// Everything the map opens, which is everything the numbers count.
    public func openings() -> [Opening] {
        var result: [Opening] = []
        result.reserveCapacity(stretches.count + filledBlocks.count + openGround.count)
        for (edge, stretch) in stretches {
            let kind = network.edges[Int(edge)].kind
            let points = network.points(of: edge)
            for interval in stretch.intervals {
                let piece = Self.slice(points, from: interval.from, to: interval.to)
                guard piece.count >= 2 else { continue }
                result.append(.corridor(points: piece, width: kind.openedWidth))
            }
        }
        for block in filledBlocks {
            let ring = network.ring(of: Int(block))
            if ring.count >= 3 { result.append(.block(ring: ring)) }
        }
        for ground in openGround where ground.count >= 2 {
            result.append(.ground(points: ground, width: Self.openGroundWidth))
        }
        return result
    }

    /// The piece of a polyline between two distances along it.
    static func slice(_ points: [GeoCoordinate], from: Double, to: Double) -> [GeoCoordinate] {
        guard points.count >= 2, to > from else { return [] }
        var result: [GeoCoordinate] = []
        var travelled = 0.0
        for step in 1..<points.count {
            let a = points[step - 1], b = points[step]
            let segment = StreetNetwork.metres(a, b)
            let segmentEnd = travelled + segment
            if segmentEnd >= from, travelled <= to, segment > 0 {
                let startFraction = max(0, (from - travelled) / segment)
                let endFraction = min(1, (to - travelled) / segment)
                if endFraction > startFraction {
                    let start = Geo.interpolate(a, b, fraction: startFraction)
                    if result.isEmpty || StreetNetwork.metres(result[result.count - 1], start) > 0.2 {
                        result.append(start)
                    }
                    result.append(Geo.interpolate(a, b, fraction: endFraction))
                }
            }
            travelled = segmentEnd
            if travelled > to { break }
        }
        return result
    }
}
