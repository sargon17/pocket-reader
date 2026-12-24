import ReaderCore

extension Reader {
    /// The silence the voice keeps before each heading, by level: a chapter title 0.8 s, a section 0.5 s, below that 0.35 s.
    var headingPauses: [Int: Double] {
        var out: [Int: Double] = [:]
        for block in structure?.blocks ?? [] where block.kind == .heading { out[block.at] = [0.8, 0.5, 0.35][min(max(block.level, 1), 3) - 1] }
        return out
    }
}
