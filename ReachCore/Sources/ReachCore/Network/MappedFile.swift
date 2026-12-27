import Foundation

/// A file held open and mapped, rather than read into memory.
///
/// The street map is forty-odd megabytes of tables that a walk touches a
/// few hundred bytes of. Read into Swift arrays it was eighty-six megabytes
/// of memory, all of it dirty, all of it built at launch whether anybody
/// looked at Queens that day or not, and none of it something the system
/// could take back when it needed room — so an app woken in the background
/// to write down one fix was an app holding the whole city, and the first
/// one iOS closed.
///
/// Mapped, the file is the memory. A page is read when something reads it,
/// which for a walk means the few streets around the walk, and the system
/// may drop any page it likes at any time because it can always get it
/// again from the file. That is "only what is on screen" at the finest
/// grain anybody can offer, and it needs no tiles, no load order and no
/// decision about what counts as nearby — the walk decides by walking.
public final class MappedFile: @unchecked Sendable {
    public let base: UnsafeRawPointer
    public let count: Int

    public init?(url: URL) {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_size > 0 else { return nil }
        let length = Int(info.st_size)
        guard let raw = mmap(nil, length, PROT_READ, MAP_PRIVATE, descriptor, 0),
              raw != MAP_FAILED else { return nil }
        // Read mostly in long runs when catching up on old walks, and in
        // small scattered pieces while out on one. The kernel's default
        // guess suits the second, which is the one that happens on a phone.
        base = UnsafeRawPointer(raw)
        count = length
        owned = false
    }

    /// For tests and tools, which have the bytes already.
    public init(copying data: Data) {
        let length = data.count
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(length, 1), alignment: 8)
        data.withUnsafeBytes { source in
            if let from = source.baseAddress { raw.copyMemory(from: from, byteCount: length) }
        }
        count = length
        base = UnsafeRawPointer(raw)
        owned = true
    }

    private let owned: Bool

    deinit {
        if owned {
            UnsafeMutableRawPointer(mutating: base).deallocate()
        } else {
            munmap(UnsafeMutableRawPointer(mutating: base), count)
        }
    }

    /// One value read from an offset that may not be aligned for it. The
    /// records in this file are packed, so most are not.
    @inline(__always)
    public func value<T>(_ type: T.Type, at offset: Int) -> T {
        base.loadUnaligned(fromByteOffset: offset, as: T.self)
    }
}

/// A fixed-size table in a mapped file, read a record at a time.
///
/// A `RandomAccessCollection`, so everything that used an array of these
/// still reads the same way; the difference is that no array exists.
public struct MappedTable<Element>: RandomAccessCollection {
    public let startIndex = 0
    public let endIndex: Int
    private let file: MappedFile
    private let offset: Int
    private let stride: Int
    private let decode: @Sendable (MappedFile, Int) -> Element

    init(file: MappedFile, offset: Int, count: Int, stride: Int,
         decode: @escaping @Sendable (MappedFile, Int) -> Element) {
        self.file = file
        self.offset = offset
        self.endIndex = count
        self.stride = stride
        self.decode = decode
    }

    public subscript(position: Int) -> Element {
        decode(file, offset + position * stride)
    }

    public func index(after i: Int) -> Int { i + 1 }
    public func index(before i: Int) -> Int { i - 1 }
}

extension MappedTable: @unchecked Sendable {}

extension MappedTable {
    /// A table with nothing in it, for a network that has not been read.
    static func empty(_ decode: @escaping @Sendable (MappedFile, Int) -> Element) -> MappedTable {
        MappedTable(file: MappedFile(copying: Data()), offset: 0, count: 0, stride: 1,
                    decode: decode)
    }
}

/// A run of 32-bit numbers in a mapped file.
///
/// The street map's index is eight of these and twenty-six megabytes. Held
/// as Swift arrays they were worked out at every launch and stayed for the
/// session; here they are part of the file, and a page arrives when a
/// lookup lands on it.
public struct MappedInt32s: @unchecked Sendable {
    private let file: MappedFile
    private let offset: Int
    public let count: Int

    init(file: MappedFile, offset: Int, count: Int) {
        self.file = file
        self.offset = offset
        self.count = count
    }

    @inline(__always)
    public subscript(position: Int) -> Int32 {
        file.value(Int32.self, at: offset + position * 4)
    }

    /// The values from one index to another, as values: these are short —
    /// the edges at a junction, the blocks along a street.
    public func slice(_ range: Range<Int>) -> [Int32] {
        guard range.lowerBound >= 0, range.upperBound <= count,
              range.lowerBound <= range.upperBound else { return [] }
        var result = [Int32]()
        result.reserveCapacity(range.count)
        for i in range { result.append(self[i]) }
        return result
    }
}
