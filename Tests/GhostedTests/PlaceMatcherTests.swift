import Foundation
import Testing
@testable import GhostedCore

@Suite("PlaceMatcher")
struct PlaceMatcherTests {
    @Test("Case and accents don't matter")
    func folding() {
        #expect(PlaceMatcher.score(query: "CAFE", candidate: "Café de Flore") != nil)
        #expect(PlaceMatcher.score(query: "zurich", candidate: "Zürich HB") != nil)
    }

    @Test("Common typos still match", arguments: [
        ("starbuks", "Starbucks"),
        ("strabucks", "Starbucks"),
        ("mcdonlads", "McDonald's"),
        ("golden gat bridge", "Golden Gate Bridge"),
        ("libary", "Public Library"),
    ])
    func typos(query: String, name: String) {
        #expect(PlaceMatcher.score(query: query, candidate: name) != nil)
    }

    @Test("Unrelated names and short noise don't match")
    func rejects() {
        #expect(PlaceMatcher.score(query: "starbucks", candidate: "Home Depot") == nil)
        #expect(PlaceMatcher.score(query: "xq", candidate: "Work") == nil)
        #expect(PlaceMatcher.score(query: "", candidate: "Work") == nil)
    }

    @Test("Exact beats prefix beats typo")
    func ordering() {
        let ranked = PlaceMatcher.rank(query: "home", candidates: ["Homeland Market", "Hime", "Home"])
        #expect(ranked.map(\.index) == [2, 0, 1])
    }

    @Test("Every typed word must match")
    func allWords() {
        #expect(PlaceMatcher.score(query: "gym work", candidate: "Work") == nil)
        #expect(PlaceMatcher.score(query: "park central", candidate: "Central Park") != nil)
    }

    @Test("Edit distance counts a swap as one edit")
    func swaps() {
        #expect(PlaceMatcher.editDistance(Array("ab"), Array("ba")) == 1)
        #expect(PlaceMatcher.editDistance(Array("kitten"), Array("sitting")) == 3)
    }
}
