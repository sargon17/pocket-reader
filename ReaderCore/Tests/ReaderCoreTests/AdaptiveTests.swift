import Testing
@testable import ReaderCore

@Test func unavailableSpeechKeepsPauseTiming() {
    let words = Words.tokens("The train leaves.")
    let pauses = [Span(0, 0.3)]
    let estimates = WordTimes.starts(words, duration: 2, pauses: pauses)
    for marks: [Adaptive.Mark] in [[], [.init(text: "other", time: 1)], [.init(text: "train", time: .nan)]] {
        #expect(Adaptive.starts(words: words, duration: 2, pauses: pauses, heard: marks) == estimates)
    }
}

@Test func nearbyPauseAnchorsFirstWord() {
    let starts = Adaptive.starts(words: Words.tokens("Hello"), duration: 1, pauses: [Span(0, 0.3)],
                                 heard: [.init(text: "hello!", time: 0.18)])
    #expect(starts == [0.3])
}

@Test func numberAndAcronymLimitEstimateInfluence() {
    let starts = Adaptive.starts(words: Words.tokens("Pay $49.95 by ACH"), duration: 4, pauses: [],
                                 heard: [.init(text: "49.95", time: 1.5), .init(text: "ACH", time: 3)])
    #expect(starts.count == 4)
    #expect(abs(starts[1] - 1.58) < 0.031)
    #expect(abs(starts[3] - 3.08) < 0.031)
    #expect(starts[1] < starts[2] && starts[2] < starts[3])
}

@Test func repeatedWordsAndSkippedTextStayOrdered() {
    let starts = Adaptive.starts(words: Words.tokens("Very very quiet here"), duration: 3, pauses: [],
                                 heard: [.init(text: "very", time: 0.1), .init(text: "very", time: 0.6),
                                         .init(text: "uh", time: 1), .init(text: "here", time: 2.2)])
    #expect(starts.count == 4)
    #expect(zip(starts, starts.dropFirst()).allSatisfy { $0 < $1 })
    #expect(abs(starts[3] - 2.28) < 0.076)
}
