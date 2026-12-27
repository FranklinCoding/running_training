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
    /// How big a gap in a street's coverage counts as no gap at all. See
    /// `merge(_:slack:)`.
    public static let cornerSlack = 10.0

    /// A hole in the middle of a street that was walked on both sides of
    /// it is a hole in the matching, not a piece of pavement somebody
    /// stepped over. Anything shorter than this is closed.
    ///
    /// Eighteen metres, about a bus length. Longer than that and it could
    /// be something real — turning off and coming back — so it is left as
    /// two pieces, which is the truth.
    public static let holeInAStreet = 18.0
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
    /// When each block filled in, so "what this walk added" can say so.
    private var blockFilled: [Int32: Double] = [:]
    /// Open ground, as recorded, with the radius to open around it.
    public private(set) var openGround: [[GeoCoordinate]] = []
    /// When each of those was walked, in step with `openGround`, so the
    /// soft areas are dated like everything else and the day a walk
    /// happened is the day its ground opened.
    private var openGroundWhen: [Double] = []
    /// Routes the matcher offered but was not sure of. Drawn as soft areas
    /// and counted as area, never as streets walked.
    public private(set) var unsure: [[GeoCoordinate]] = []
    /// The same doubtful walking, kept as intervals along the streets it
    /// might have been on, so that going round a block still counts as
    /// going round a block. Nothing is drawn or counted from this.
    private var doubted: [Int32: Stretch] = [:]
    private var unsureWhen: [Double] = []
    /// When each edge was first walked, so "what the last walk added" can be
    /// answered without keeping the walks themselves.
    public private(set) var firstWalked: [Int32: Double] = [:]

    let network: StreetNetwork

    public init(network: StreetNetwork) {
        self.network = network
    }

    // MARK: Building

    public mutating func add(_ legs: [MapMatcher.Leg]) {
        for leg in legs { add(leg) }
    }

    public mutating func add(_ leg: MapMatcher.Leg) {
        // Judged stretch by stretch, not leg by leg. A walk down Sixth
        // Avenue that strayed onto Seventh for one block is eleven
        // confident stretches and one doubtful one, and saying "the leg
        // is 92% sure" throws away exactly the thing worth knowing. Each
        // stretch the matcher could not clearly tell from its neighbours
        // goes down as a soft area over the route it guessed: it closes
        // no blocks, adds no mileage, and lights no street.
        var sure: [MapMatcher.Run] = []
        var guesses: [MapMatcher.Run] = []
        for run in leg.runs {
            if run.confidence >= Self.sureEnough { sure.append(run) } else { guesses.append(run) }
        }

        // Kept in walking order so a doubtful stretch that crosses several
        // edges is drawn as one haze rather than a string of beads.
        var shape: [GeoCoordinate] = []
        for run in guesses {
            let points = network.points(of: run.edge)
            let piece = Self.slice(points, from: min(run.from, run.to),
                                   to: max(run.from, run.to))
            guard piece.count >= 2 else { continue }
            if let last = shape.last, Geo.distance(last, piece[0]) > Self.unsureWidth {
                if shape.count >= 2 { unsure.append(shape); unsureWhen.append(leg.started) }
                shape = []
            }
            shape.append(contentsOf: piece)
        }
        if shape.count >= 2 { unsure.append(shape); unsureWhen.append(leg.started) }

        for run in guesses {
            let edge = network.edges[Int(run.edge)]
            var stretch = doubted[run.edge] ?? Stretch(intervals: [], length: edge.length)
            stretch.length = edge.length
            let from = min(max(0, run.from), edge.length)
            let to = min(max(0, run.to), edge.length)
            stretch.intervals = Self.merge(stretch.intervals
                + [Interval(from: min(from, to), to: max(from, to))])
            doubted[run.edge] = stretch
        }

        for run in sure {
            let edge = network.edges[Int(run.edge)]
            var stretch = stretches[run.edge] ?? Stretch(intervals: [], length: edge.length)
            stretch.length = edge.length
            // Both ends clamped onto the edge, then put back in order.
            // A run can reach a little past the end of its edge — the walk
            // carries on and the projection goes with it — and clamping
            // only one end of that turns the interval inside out, which
            // reads as a negative length and a stretch that is less than
            // nothing walked.
            let from = min(max(0, run.from), edge.length)
            let to = min(max(0, run.to), edge.length)
            stretch.intervals = Self.merge(stretch.intervals
                + [Interval(from: min(from, to), to: max(from, to))])
            stretches[run.edge] = stretch
            if firstWalked[run.edge] == nil { firstWalked[run.edge] = leg.started }
        }
        openGround.append(contentsOf: leg.openGround)
        openGroundWhen.append(contentsOf:
            Array(repeating: leg.started, count: leg.openGround.count))
        closeBlocks(touchedBy: leg.runs.map(\.edge), closedAt: leg.ended)
    }

    /// Merges overlapping intervals, so walking a street twice is one stretch.
    ///
    /// `slack` closes gaps shorter than itself. You cannot be at both ends of
    /// a block without having been in the middle of it, so a few metres
    /// missing between two stretches is a seam in the recording rather than
    /// ground that was not walked. Ten metres is the figure used for a
    /// street's own coverage: it is about the width of the crossing at each
    /// corner, which is where the seams actually are — a sidewalk stops being
    /// a sidewalk a few metres before the junction, and somebody who walks
    /// one side of a block on Tuesday and the next on Wednesday leaves one of
    /// those gaps at every corner.
    static func merge(_ intervals: [Interval], slack: Double = 1) -> [Interval] {
        guard intervals.count > 1 else { return intervals }
        let sorted = intervals.sorted { $0.from < $1.from }
        var result = [sorted[0]]
        for interval in sorted.dropFirst() {
            if interval.from <= result[result.count - 1].to + slack {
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
    /// How much of a block's edge has been walked.
    ///
    /// This counts stretches the matcher was unsure of as well as the ones
    /// it lit. Whether somebody went round a block and which of two
    /// parallel streets each side was are different questions: a walk can
    /// settle the first while leaving the second open, and when it does,
    /// the block should still fill. Needing nine tenths of the way round
    /// is what keeps that honest — walking one street alongside a block
    /// never comes near it.
    public func perimeterWalked(of block: Int32) -> Double {
        let boundary = network.boundary(of: Int(block))
        guard !boundary.isEmpty else { return 0 }
        var walked = 0.0
        var total = 0.0
        var both = stretches
        for (edge, doubtful) in doubted {
            if var already = both[edge] {
                already.intervals = Self.merge(already.intervals + doubtful.intervals)
                both[edge] = already
            } else {
                both[edge] = doubtful
            }
        }
        for edge in boundary {
            let street = network.edges[Int(edge)]
            total += street.length
            walked += intervalsOnStreet(edge, in: both)
                .reduce(0) { $0 + max(0, min(street.length, $1.to) - max(0, $1.from)) }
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
        return intervalsOnStreet(edge)
            .reduce(0) { $0 + max(0, min(street.length, $1.to) - max(0, $1.from)) }
    }

    /// Where a street has been walked, as intervals along the street
    /// itself, with its sidewalks and crossings folded in.
    ///
    /// This is the one place that decides what has been walked, and both
    /// the picture and the figures come from it. They used to be worked out
    /// separately: the map opened an eighteen metre band down each sidewalk,
    /// which is centred on the sidewalk and so eats half a building on one
    /// side while leaving the middle of the road fogged, and the mileage
    /// added the street and both its sidewalks up as three streets.
    public func intervalsOnStreet(_ edge: Int32) -> [Interval] {
        intervalsOnStreet(edge, in: stretches)
    }

    func intervalsOnStreet(_ edge: Int32, in stretches: [Int32: Stretch]) -> [Interval] {
        let street = network.edges[Int(edge)]
        var intervals = stretches[edge]?.intervals ?? []
        for servant in network.servants(of: edge) {
            guard let covered = stretches[servant], covered.length > 0 else { continue }
            let e = network.edges[Int(servant)]
            // Signed, so a sidewalk mapped the other way round from its
            // street still lands on the half of it that was walked.
            let span = (e.parentTo - e.parentFrom) * street.length
            guard abs(span) > 0.5 else { continue }
            let start = e.parentFrom * street.length
            for interval in covered.intervals {
                let from = start + interval.from / covered.length * span
                let to = start + interval.to / covered.length * span
                intervals.append(Interval(from: min(from, to), to: max(from, to)))
            }
        }
        return Self.merge(intervals, slack: Self.holeInAStreet)
            .map { Interval(from: max(0, $0.from), to: min(street.length, $0.to)) }
            .filter { $0.to > $0.from }
    }

    /// Everything walked, gathered onto the streets and paths it belongs
    /// to: one entry per edge that is drawn, and nothing counted twice.
    public func walkedStretches() -> [(edge: Int32, intervals: [Interval])] {
        // Which streets have anything on them, their own or a servant's.
        var streets = Set<Int32>()
        var loose: [Int32: [Interval]] = [:]
        for (edge, stretch) in stretches {
            let e = network.edges[Int(edge)]
            if e.parent >= 0, e.parent != edge, Int(e.parent) < network.edges.count {
                streets.insert(e.parent)
            } else {
                streets.insert(edge)
                loose[edge] = stretch.intervals
            }
        }
        var result: [(edge: Int32, intervals: [Interval])] = []
        result.reserveCapacity(streets.count)
        for edge in streets {
            // A street with servants gets the folded-in version; a path or
            // a flight of steps, which serves nobody, keeps its own.
            let folded = network.servants(of: edge).isEmpty && loose[edge] != nil
                ? Self.merge(loose[edge] ?? [], slack: 1)
                : intervalsOnStreet(edge)
            if !folded.isEmpty { result.append((edge, folded)) }
        }
        return result
    }

    private mutating func closeBlocks(touchedBy edges: [Int32], closedAt: Double = 0) {
        var candidates = Set<Int32>()
        for edge in edges {
            let stretch = network.edges[Int(edge)].parent
            let key = stretch >= 0 ? stretch : edge
            for block in network.blocksAlong(key) { candidates.insert(block) }
        }
        for block in candidates where !filledBlocks.contains(block) {
            guard network.blocks[Int(block)].area <= Self.largestFilledBlock else { continue }
            if perimeterWalked(of: block) >= Self.blockThreshold {
                filledBlocks.insert(block)
                blockFilled[block] = closedAt
            }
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
        /// Where the walk probably went, when the matcher is not sure
        /// enough to name a street. Drawn soft and wide.
        case unsure(points: [GeoCoordinate], width: Double)
    }

    /// Open ground opens wider than a path, because that is what being on a
    /// lawn is like: you are not on a line, you are in a place.
    public static let openGroundWidth = 26.0
    /// How far a fix can land from a street somebody was walking and
    /// still be that street rather than the ground beside it.
    public static let besideTheStreet = 16.0

    /// Below this, the matcher is guessing.
    ///
    /// Confidence is the share of a leg's fixes that found a street at all.
    /// In Midtown, where the buildings throw the signal about and two
    /// avenues are forty metres apart, a leg can come back with a route
    /// that is plausible, continuous and on the wrong street. Lighting that
    /// up as brightly as a walk round a Brooklyn block says the map knows
    /// something it does not.
    public static let sureEnough = 0.72

    /// What an unsure stretch opens instead: a soft area around where the
    /// walk probably went, wider than the street and with no crisp edge,
    /// which reads as "somewhere about here" rather than "this street".
    /// When more walking settles it, the stretch is matched again and
    /// comes up properly.
    public static let unsureWidth = 34.0

    /// How much ground has been opened, in square metres.
    ///
    /// Measured by laying the openings onto a five-metre grid and counting
    /// the squares, because that is the only way to get a number that
    /// matches the picture. Streets cross, a sidewalk's corridor overlaps
    /// its street's, a filled block overlaps the streets around it — add
    /// their areas up and you get a number half as big again as anything on
    /// screen. Counting squares counts each piece of ground once, which is
    /// what somebody reading the figure thinks it means.
    ///
    /// Five metres because a street corridor is eighteen: fine enough that
    /// the quantising is a percent or two, coarse enough that a year of
    /// walking is a million squares rather than twenty-five million.
    public static let countingGrid = 5.0

    /// How far has been walked on the network, in metres: every stretch of
    /// every street and path, counted once however many times it was walked.
    /// Worked out the same way the map is drawn, so the two cannot
    /// disagree: a street and its sidewalks are one street, not three.
    public var metresWalked: Double {
        walkedStretches().reduce(0) { total, walked in
            total + walked.intervals.reduce(0) { $0 + ($1.to - $1.from) }
        }
    }

    /// Open ground, minus the bits that are already inside a street that
    /// was walked.
    ///
    /// A few stray fixes beside a road the walk was on come back as open
    /// ground, and a soft blob twenty-six metres across hung off the side
    /// of an avenue is a bump: the street is already open there, so the
    /// blob adds nothing but a lump in the edge. Down Flatbush Avenue
    /// there were a dozen of them.
    ///
    /// Ground that is genuinely off the network — a lawn, a beach, the
    /// middle of a plaza — is nowhere near a walked street and is kept.
    func groundWorthShowing() -> [[GeoCoordinate]] {
        let walked = Set(walkedStretches().map(\.edge))
        return openGround.filter { $0.count >= 2 && isWorthShowing($0, walked: walked) }
    }

    /// True when a soft blob covers ground a walked street has not already
    /// opened. A blob that is half in and half out is still somewhere new;
    /// one that sits almost entirely along a street already walked is the
    /// bump beside Flatbush Avenue, and is left off.
    func isWorthShowing(_ ground: [GeoCoordinate],
                        walked: Set<Int32>? = nil) -> Bool {
        let streets = walked ?? Set(walkedStretches().map(\.edge))
        var outside = 0
        for point in ground where !isInsideAWalkedStreet(point, walked: streets) {
            outside += 1
        }
        return Double(outside) >= Double(ground.count) * 0.35
    }

    private func isInsideAWalkedStreet(_ point: GeoCoordinate, walked: Set<Int32>) -> Bool {
        for edge in network.edges(near: point, radius: 30 + Self.besideTheStreet) {
            guard walked.contains(edge) else { continue }
            let (distance, along) = network.closest(on: edge, to: point)
            let width = network.edges[Int(edge)].kind.openedWidth
            // Wider than the street the map opens, on purpose. A fix that
            // lands fifteen metres into the verge beside an avenue
            // somebody was walking down is the phone being wrong about
            // where they were, not a walk across the verge — and drawn as
            // open ground it becomes a bump on the side of the street.
            // Actually leaving the pavement takes you further than this.
            guard distance <= width / 2 + Self.besideTheStreet else { continue }
            // And on a part of it that was actually walked, not merely on
            // a street that was walked at the other end.
            if let stretch = stretches[edge]?.intervals ?? stretchOnParent(edge) {
                for interval in stretch where along >= interval.from - Self.cornerSlack
                    && along <= interval.to + Self.cornerSlack {
                    return true
                }
            }
        }
        return false
    }

    private func stretchOnParent(_ edge: Int32) -> [Interval]? {
        let parent = network.edges[Int(edge)].parent
        guard parent >= 0, parent != edge else { return nil }
        return stretches[parent]?.intervals
    }

    /// How many blocks have been filled in.
    public var blocksFilled: Int { filledBlocks.count }

    /// The ground the map shows as open, as cells, with the day each was
    /// first opened.
    ///
    /// The same squares the area figure is counted on, so the percentages
    /// and the square mileage can never disagree: one is the other, shared
    /// out between the places the squares fall in.
    public func openedCells() -> [MapProgress.OpenedSquare] {
        var first: [Int64: Double] = [:]
        for (opening, when) in openingsWithDates() {
            var squares = Set<Int64>()
            switch opening {
            case .corridor(let points, let width), .ground(let points, let width),
                 .unsure(let points, let width):
                Self.stamp(corridor: points, width: width, into: &squares)
            case .block(let ring):
                Self.stamp(ring: ring, into: &squares)
            }
            for square in squares {
                if let already = first[square] { first[square] = min(already, when) }
                else { first[square] = when }
            }
        }
        // Anything whose day was never recorded takes the earliest day
        // there is, rather than becoming a walk in 1970 that drags the
        // "since" line and the first-walk date back with it.
        let earliest = first.values.filter { $0 > 0 }.min() ?? 0
        for (square, when) in first where when <= 0 { first[square] = earliest }
        var result: [MapProgress.OpenedSquare] = []
        result.reserveCapacity(first.count)
        for (square, when) in first {
            guard let cell = H3.cell(at: Self.place(of: square)) else { continue }
            result.append(MapProgress.OpenedSquare(cell: cell,
                                                   firstOpened: Date(timeIntervalSince1970: when)))
        }
        return result
    }

    /// Every opening with the day its ground was first walked, so "what
    /// this walk added" is a real answer rather than a guess.
    private func openingsWithDates() -> [(Opening, Double)] {
        var result: [(Opening, Double)] = []
        for (edge, intervals) in walkedStretches() {
            let kind = network.edges[Int(edge)].kind
            let points = network.points(of: edge)
            let when = firstWalked[edge] ?? 0
            for interval in intervals {
                let piece = Self.slice(points, from: interval.from, to: interval.to)
                guard piece.count >= 2 else { continue }
                result.append((.corridor(points: piece, width: kind.openedWidth), when))
            }
        }
        for block in filledBlocks {
            let ring = network.ring(of: Int(block))
            if ring.count >= 3 { result.append((.block(ring: ring), blockFilled[block] ?? 0)) }
        }
        let walkedEdges = Set(walkedStretches().map(\.edge))
        for (index, ground) in openGround.enumerated() where ground.count >= 2 {
            guard isWorthShowing(ground, walked: walkedEdges) else { continue }
            let when = index < openGroundWhen.count ? openGroundWhen[index] : 0
            result.append((.ground(points: ground, width: Self.openGroundWidth), when))
        }
        for (index, guess) in unsure.enumerated() where guess.count >= 2 {
            // Doubt about which of two streets somebody was on is worth
            // drawing. Doubt that sits on top of a street they definitely
            // walked is not: it is the same walking twice, and it shows
            // as a bump on the side of a street that is already lit.
            guard isWorthShowing(guess, walked: walkedEdges) else { continue }
            let when = index < unsureWhen.count ? unsureWhen[index] : 0
            result.append((.unsure(points: guess, width: Self.unsureWidth), when))
        }
        return result
    }

    public var squareMetres: Double {
        var squares = Set<Int64>()
        for opening in openings() {
            switch opening {
            case .corridor(let points, let width), .ground(let points, let width),
                 .unsure(let points, let width):
                // An unsure area is still ground you were on, so it counts.
                // What it is not is a named street, so it adds no mileage.
                Self.stamp(corridor: points, width: width, into: &squares)
            case .block(let ring):
                Self.stamp(ring: ring, into: &squares)
            }
        }
        return Double(squares.count) * Self.countingGrid * Self.countingGrid
    }

    /// Marks the squares a corridor covers.
    static func stamp(corridor points: [GeoCoordinate], width: Double, into squares: inout Set<Int64>) {
        guard points.count >= 2 else { return }
        let half = width / 2
        let step = countingGrid / 2
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            let metres = StreetNetwork.metres(a, b)
            let along = max(1, Int(metres / step))
            for s in 0...along {
                let centre = Geo.interpolate(a, b, fraction: Double(s) / Double(along))
                // The corridor is a band, so each point along it stamps a
                // disc of its own half-width.
                let across = max(1, Int(half / step))
                for x in -across...across {
                    for y in -across...across {
                        let dx = Double(x) * step, dy = Double(y) * step
                        guard (dx * dx + dy * dy).squareRoot() <= half else { continue }
                        squares.insert(key(latitude: centre.latitude + dy / StreetNetwork.metresPerDegree,
                                           longitude: centre.longitude
                                               + dx / (StreetNetwork.metresPerDegree * StreetNetwork.longitudeScale)))
                    }
                }
            }
        }
    }

    /// Marks the squares inside a ring, by scanline.
    static func stamp(ring: [GeoCoordinate], into squares: inout Set<Int64>) {
        guard ring.count >= 3 else { return }
        var south = ring[0].latitude, north = ring[0].latitude
        var west = ring[0].longitude, east = ring[0].longitude
        for point in ring {
            south = min(south, point.latitude); north = max(north, point.latitude)
            west = min(west, point.longitude); east = max(east, point.longitude)
        }
        let latitudeStep = countingGrid / StreetNetwork.metresPerDegree
        let longitudeStep = countingGrid / (StreetNetwork.metresPerDegree * StreetNetwork.longitudeScale)
        var latitude = south
        while latitude <= north {
            var crossings: [Double] = []
            for index in ring.indices {
                let a = ring[index], b = ring[(index + 1) % ring.count]
                guard (a.latitude > latitude) != (b.latitude > latitude) else { continue }
                let t = (latitude - a.latitude) / (b.latitude - a.latitude)
                crossings.append(a.longitude + (b.longitude - a.longitude) * t)
            }
            crossings.sort()
            var pair = 0
            while pair + 1 < crossings.count {
                var longitude = crossings[pair]
                while longitude <= crossings[pair + 1] {
                    squares.insert(key(latitude: latitude, longitude: longitude))
                    longitude += longitudeStep
                }
                pair += 2
            }
            latitude += latitudeStep
        }
        _ = (west, east)
    }

    /// A square's number on the counting grid.
    ///
    /// The two halves are packed rather than mixed, so the number can be
    /// turned back into a place. The percentages need that: every square
    /// the map opens has to find the neighbourhood it is in, and it can
    /// only do that if it still knows where it is.
    static func key(latitude: Double, longitude: Double) -> Int64 {
        let y = Int64((latitude * StreetNetwork.metresPerDegree / countingGrid).rounded(.down))
        let x = Int64((longitude * StreetNetwork.metresPerDegree
                       * StreetNetwork.longitudeScale / countingGrid).rounded(.down))
        return (x &<< 32) | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y)))
    }

    /// The middle of the square a number stands for.
    static func place(of key: Int64) -> GeoCoordinate {
        let x = key >> 32
        let y = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: key)))
        let latitude = (Double(y) + 0.5) * countingGrid / StreetNetwork.metresPerDegree
        let longitude = (Double(x) + 0.5) * countingGrid
            / (StreetNetwork.metresPerDegree * StreetNetwork.longitudeScale)
        return GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    /// Everything the map opens, which is everything the numbers count.
    public func openings() -> [Opening] {
        var result: [Opening] = []
        result.reserveCapacity(stretches.count + filledBlocks.count + openGround.count)
        for (edge, intervals) in walkedStretches() {
            let kind = network.edges[Int(edge)].kind
            let points = network.points(of: edge)
            for interval in intervals {
                let piece = Self.slice(points, from: interval.from, to: interval.to)
                guard piece.count >= 2 else { continue }
                result.append(.corridor(points: piece, width: kind.openedWidth))
            }
        }
        for block in filledBlocks {
            let ring = network.ring(of: Int(block))
            if ring.count >= 3 { result.append(.block(ring: ring)) }
        }
        for ground in groundWorthShowing() {
            result.append(.ground(points: ground, width: Self.openGroundWidth))
        }
        let walkedEdges = Set(walkedStretches().map(\.edge))
        for guess in unsure where guess.count >= 2 {
            guard isWorthShowing(guess, walked: walkedEdges) else { continue }
            result.append(.unsure(points: guess, width: Self.unsureWidth))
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

extension ExploredNetwork {
    /// Puts back what was saved. Only for a cache being reloaded: everything
    /// here can also be worked out again from the recorded fixes, and is
    /// whenever the rules or the street map change.
    /// Everything about where you have been that cannot be worked out
    /// again from the network alone.
    ///
    /// Each list is parallel to the one it belongs with — `groundWhen` to
    /// `ground`, `unsureWhen` to `unsure`, `blockFilled` to `blocks` — and
    /// `restore` keeps them in step even when it has to drop something,
    /// because a shape that loses its day becomes a walk in 1970 and drags
    /// the first-walk date back with it.
    public struct Keepsake: Codable, Sendable, Equatable {
        public var edges: [Int32] = []
        public var intervals: [[Double]] = []
        public var firstWalked: [Double] = []
        public var blocks: [Int32] = []
        public var blockFilled: [Double] = []
        public var ground: [[Double]] = []
        public var groundWhen: [Double] = []
        public var unsure: [[Double]] = []
        public var unsureWhen: [Double] = []

        public init() {}
    }

    /// Everything worth keeping, ready to write down.
    public var keepsake: Keepsake {
        var kept = Keepsake()
        for (edge, stretch) in stretches {
            kept.edges.append(edge)
            kept.intervals.append(stretch.intervals.flatMap { [$0.from, $0.to] })
            kept.firstWalked.append(firstWalked[edge] ?? 0)
        }
        for block in filledBlocks {
            kept.blocks.append(block)
            kept.blockFilled.append(blockFilled[block] ?? 0)
        }
        kept.ground = openGround.map { Self.flatten($0) }
        kept.groundWhen = openGroundWhen
        kept.unsure = unsure.map { Self.flatten($0) }
        kept.unsureWhen = unsureWhen
        return kept
    }

    public mutating func restore(_ kept: Keepsake) {
        for (position, edge) in kept.edges.enumerated() {
            guard Int(edge) < network.edges.count, position < kept.intervals.count else { continue }
            let flat = kept.intervals[position]
            var stretch = Stretch(intervals: [], length: network.edges[Int(edge)].length)
            var index = 0
            while index + 1 < flat.count {
                stretch.intervals.append(Interval(from: flat[index], to: flat[index + 1]))
                index += 2
            }
            guard !stretch.intervals.isEmpty else { continue }
            stretches[edge] = stretch
            if position < kept.firstWalked.count {
                self.firstWalked[edge] = kept.firstWalked[position]
            }
        }
        filledBlocks = []
        for (position, block) in kept.blocks.enumerated() where Int(block) < network.blocks.count {
            filledBlocks.insert(block)
            if position < kept.blockFilled.count { blockFilled[block] = kept.blockFilled[position] }
        }
        (openGround, openGroundWhen) = Self.shapes(kept.ground, when: kept.groundWhen)
        (unsure, unsureWhen) = Self.shapes(kept.unsure, when: kept.unsureWhen)
    }

    static func flatten(_ points: [GeoCoordinate]) -> [Double] {
        points.flatMap { [$0.latitude, $0.longitude] }
    }

    /// Rebuilds shapes and their days together, so dropping a shape that
    /// is too short to draw drops its day with it and the rest stay paired
    /// with the right ones.
    static func shapes(_ flat: [[Double]],
                       when: [Double]) -> ([[GeoCoordinate]], [Double]) {
        var points: [[GeoCoordinate]] = []
        var days: [Double] = []
        for (position, one) in flat.enumerated() {
            let shape = stride(from: 0, to: one.count - 1, by: 2).map {
                GeoCoordinate(latitude: one[$0], longitude: one[$0 + 1])
            }
            guard shape.count >= 2 else { continue }
            points.append(shape)
            days.append(position < when.count ? when[position] : 0)
        }
        return (points, days)
    }

    /// The network this was counted against, for callers that need it.
    public var streets: StreetNetwork { network }
}
