/// What a conversion may take. A drawing that does not fit is `DwgError.tooLarge`.
public struct DwgLimits: Sendable {
    /// Of the DXF text.
    public var maxOutputBytes = 200_000_000
    /// Of all sections of the file together.
    public var maxDecompressedBytes = 64_000_000
    /// Of one section, decompressed.
    public var maxSectionBytes = 64_000_000
    /// Of one mesh. One with more refuses the whole drawing.
    public var maxMeshFaces = 1_000_000
    /// Of one mesh. One with more refuses the whole drawing.
    public var maxMeshFaceIndices = 4_000_000
    /// On the heap: the drawing and all work on it, without the DXF text. The process takes up to about half as
    /// much again, and the text. What abandoned conversions hold is taken off it, see
    /// `DwgConverter.abandonedBytes`.
    public var maxMemoryBytes = 500_000_000
    /// From the start of the conversion, without the wait for others. There is always a limit: zero and less
    /// count as 1.
    public var maxMilliseconds = 10_000

    /// For the bridge, where 0 means no limit.
    var bridgeMilliseconds: UInt32 { UInt32(clamping: max(1, maxMilliseconds)) }

    /// The same as `preview`.
    public init() {}

    /// For a preview process under 1 GB, by measurement: 470 MB for a drawing that takes all it can at once: the
    /// memory up to the clean stop at 80 % of `maxMemoryBytes`, the text, and the budget of the DXF reader. 570 MB
    /// for one made to take much, 619 MB once for a mesh of 900,000 triangles. If nothing that is freed were
    /// used again, it would be about 1190 MB by calculation: 10 for the process, 1.55 times `maxMemoryBytes`, the
    /// text, and 200 for the DXF reader.
    public static let preview = DwgLimits()

    /// For a thumbnail process under 400 MB, by measurement: 324 MB for a drawing that nearly takes
    /// all three, and 335 MB after several files in one process. By the same calculation about 500 MB.
    public static let thumbnail: DwgLimits = {
        var limits = DwgLimits()
        limits.maxOutputBytes = 56_000_000
        limits.maxDecompressedBytes = 28_000_000
        limits.maxSectionBytes = 28_000_000
        limits.maxMemoryBytes = 215_000_000
        limits.maxMilliseconds = 5_000
        return limits
    }()
}
