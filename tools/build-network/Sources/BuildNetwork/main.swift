import Foundation
import ReachCore

// `--index <file>` adds the index to a network file that was built before
// there was one, without building the whole city again. The rest of this
// program turns OpenStreetMap into the file; this turns a file into a
// file, and is here so the two cannot drift apart.
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--index" {
    let target = URL(fileURLWithPath: CommandLine.arguments[2])
    let original = try Data(contentsOf: target)
    guard original.count > 5, original[4] == 1 else {
        print("already indexed, or not a network file")
        exit(original.count > 5 && original[4] == 2 ? 0 : 1)
    }
    var counted = try StreetNetwork(data: original)
    counted.buildIndexIfNeeded()
    var out = original
    out[4] = 2
    while out.count % 4 != 0 { out.append(0) }
    out.append(counted.indexBytes())
    let reread = try StreetNetwork(data: out)
    var wrong = 0
    for edge in stride(from: 0, to: counted.edges.count, by: 331) {
        let e = Int32(edge)
        if counted.servants(of: e) != reread.servants(of: e) { wrong += 1 }
        if counted.blocksAlong(e) != reread.blocksAlong(e) { wrong += 1 }
    }
    for node in stride(from: 0, to: counted.nodes.count, by: 331) {
        if counted.outgoing(Int32(node)) != reread.outgoing(Int32(node)) { wrong += 1 }
    }
    guard wrong == 0 else {
        print("WRONG: the written index differs from the counted one in \(wrong) places")
        exit(1)
    }
    try out.write(to: target, options: .atomic)
    print("indexed: \(original.count / 1024) KiB -> \(out.count / 1024) KiB, "
          + "\((out.count - original.count) / 1024) KiB of index, and it matches")
    exit(0)
}


// Builds Reach/Resources/Network.bin — the walkable network the app bundles.
//
//   curl -L -o NewYork.osm.gz \
//     'https://download.bbbike.org/osm/bbbike/NewYork/NewYork.osm.gz'
//   python3 tools/build-network/extract.py NewYork.osm.gz
//   swift run -c release BuildNetwork ways.jsonl nodes.txt \
//     ../../Reach/Resources/Network.bin
//
// Map data (c) OpenStreetMap contributors, ODbL 1.0. See
// docs/licenses/OpenStreetMap-ODbL.txt and tools/build-network/README.md.
//
// Runs on a Mac. The phone downloads nothing — a lookup over the network
// would be a request that says where somebody is asking about.

let arguments = CommandLine.arguments
guard arguments.count >= 4 else {
    FileHandle.standardError.write(Data("usage: BuildNetwork ways.jsonl nodes.txt out.bin\n".utf8))
    exit(2)
}
let waysPath = arguments[1], nodesPath = arguments[2]
let output = URL(fileURLWithPath: arguments[3])

func say(_ text: String) {
    print(text)
    fflush(stdout)
}

// MARK: The nodes

// MARK: The city

say("reading the city's boundaries")
let geographyPath = URL(fileURLWithPath: arguments[3])
    .deletingLastPathComponent().appendingPathComponent("Geography.bin")
let mask = CityMask(geography: try Geography(data: Data(contentsOf: geographyPath)))

say("reading nodes")
var nodes: [Int64: Point] = [:]
var outside = 0
nodes.reserveCapacity(2_500_000)
do {
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: nodesPath))
    defer { try? handle.close() }
    var leftover = [UInt8]()
    while let chunk = try handle.read(upToCount: 1 << 22), !chunk.isEmpty {
        var bytes = leftover + chunk
        var start = 0
        for index in 0..<bytes.count where bytes[index] == 0x0A {
            parseNode(bytes[start..<index])
            start = index + 1
        }
        leftover = Array(bytes[start...])
        bytes = []
    }
    if !leftover.isEmpty { parseNode(leftover[0...]) }
}

func parseNode(_ slice: ArraySlice<UInt8>) {
    var fields = [Int64](); fields.reserveCapacity(3)
    var value: Int64 = 0, negative = false, has = false
    for byte in slice {
        if byte == 0x20 {
            if has { fields.append(negative ? -value : value) }
            value = 0; negative = false; has = false
        } else if byte == 0x2D {
            negative = true
        } else if byte >= 0x30, byte <= 0x39 {
            value = value &* 10 &+ Int64(byte - 0x30); has = true
        }
    }
    if has { fields.append(negative ? -value : value) }
    guard fields.count == 3 else { return }
    let point = Point(latitude: Int32(truncatingIfNeeded: fields[1]),
                      longitude: Int32(truncatingIfNeeded: fields[2]))
    // New Jersey, Westchester and Nassau are in the extract's box and are
    // not the city. Dropped here, before anything is built from them.
    guard mask.contains(point) else { outside += 1; return }
    nodes[fields[0]] = point
}
say("  \(nodes.count) nodes in the city and its margin, \(outside) outside it")

// MARK: The ways

say("reading ways")
struct RawWay: Decodable {
    let i: Int64
    let n: [Int64]
    let t: [String: String]
}

nonisolated(unsafe) var ways: [Way] = []
ways.reserveCapacity(400_000)
var dropped = 0
do {
    let text = try String(contentsOf: URL(fileURLWithPath: waysPath), encoding: .utf8)
    let decoder = JSONDecoder()
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
        guard let raw = try? decoder.decode(RawWay.self, from: Data(line.utf8)) else { continue }
        guard let kind = WayKind.of(raw.t) else { dropped += 1; continue }
        // At least two of its nodes have to be inside the city's box, or the
        // way is somebody else's street that the extract's box clipped in.
        var inside = 0
        for node in raw.n where nodes[node] != nil {
            inside += 1
            if inside >= 2 { break }
        }
        guard inside >= 2 else { dropped += 1; continue }
        ways.append(Way(id: raw.i, nodes: raw.n, kind: kind, name: raw.t["name"],
                        isBridge: raw.t["bridge"] != nil && raw.t["bridge"] != "no",
                        isArea: raw.t["area"] == "yes"))
    }
}
say("  \(ways.count) walkable ways, \(dropped) outside the city or not walkable")

// MARK: The graph

say("building the graph")
let raw = Graph.build(ways: ways, nodes: nodes)
nodes.removeAll(keepingCapacity: false)
ways.removeAll(keepingCapacity: false)
say("  \(raw.coordinates.count) junctions, \(raw.edges.count) edges before joining chains")
let graph = Merge.chains(in: raw)
let totalKilometres = graph.edges.reduce(0) { $0 + $1.length } / 1000
say("  \(graph.coordinates.count) junctions, \(graph.edges.count) edges, \(Int(totalKilometres)) km of walkable ways")
var byKind: [WayKind: (count: Int, metres: Double)] = [:]
for edge in graph.edges {
    byKind[edge.kind, default: (0, 0)].count += 1
    byKind[edge.kind, default: (0, 0)].metres += edge.length
}
for kind in WayKind.allCases {
    guard let tally = byKind[kind] else { continue }
    say(String(format: "    %-12@ %7d edges %8.0f km", String(describing: kind) as NSString,
               tally.count, tally.metres / 1000))
}

// MARK: Sidewalks to streets

say("linking sidewalks to their streets")
let parent = Parentage.assign(graph: graph)
let orphans = graph.edges.indices.filter {
    (graph.edges[$0].kind == .sidewalk || graph.edges[$0].kind == .crossing) && parent[$0].parent < 0
}.count
let sidewalks = graph.edges.filter { $0.kind == .sidewalk || $0.kind == .crossing }.count
say("  \(sidewalks - orphans) of \(sidewalks) sidewalks and crossings found their street")

// MARK: Blocks

say("finding blocks")
let blocks = BlockFinder.find(in: graph)
let acre = 4046.86
let fillable = blocks.filter { $0.area <= 10 * acre }
say("  \(blocks.count) blocks, \(fillable.count) of them 10 acres or less")
if !blocks.isEmpty {
    let areas = blocks.map(\.area).sorted()
    say(String(format: "  smallest %.2f acres, middling %.2f, largest %.2f",
               areas[0] / acre, areas[areas.count / 2] / acre, areas[areas.count - 1] / acre))
}

// MARK: Out

let size = try NetworkFile.write(graph: graph, parent: parent, blocks: blocks, to: output)
say("wrote \(size / 1024) KiB to \(output.lastPathComponent)")

// MARK: Index
//
// The app must not work this out. It is counting over a million edges,
// which is seconds of launch, and the answer is twenty-six megabytes that
// then sit in memory for the session — on a phone that is only awake to
// write down a fix. Worked out once here and written into the file, it
// becomes part of the mapping: paged in where a walk looks and dropped
// again by the system whenever it needs the room.
say("indexing")
var built = try StreetNetwork(data: Data(contentsOf: output))
built.buildIndexIfNeeded()
let index = built.indexBytes()
var withIndex = try Data(contentsOf: output)
withIndex[4] = 2
while withIndex.count % 4 != 0 { withIndex.append(0) }
withIndex.append(index)
try withIndex.write(to: output, options: .atomic)
say("  index \(index.count / 1024) KiB; file now \(withIndex.count / 1024) KiB")

// And it must say the same things as the one that counted.
let reread = try StreetNetwork(data: withIndex)
var mismatch = 0
for edge in stride(from: 0, to: built.edges.count, by: 997) {
    let e = Int32(edge)
    if built.servants(of: e) != reread.servants(of: e) { mismatch += 1 }
    if built.blocksAlong(e) != reread.blocksAlong(e) { mismatch += 1 }
}
for node in stride(from: 0, to: built.nodes.count, by: 997) {
    if built.outgoing(Int32(node)) != reread.outgoing(Int32(node)) { mismatch += 1 }
}
say(mismatch == 0 ? "  the written index matches the counted one"
                  : "  WRONG: \(mismatch) differences")
