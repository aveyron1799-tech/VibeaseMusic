import Testing
@testable import SamplerCore

@Test func camelotPositions() {
    #expect(MusicalKey(tonic: 0, isMinor: false).camelot == "8B")
    #expect(MusicalKey(tonic: 9, isMinor: true).camelot == "8A")
    #expect(MusicalKey(tonic: 7, isMinor: false).camelot == "9B")
}
