import Foundation
import Testing
@testable import PlayerCore

// The search also finds people: same request, own row.

private func person(_ id: Int, _ name: String, known: String = #"[{"id":9,"media_type":"movie","title":"Dune"}]"#, photo: String = "null") -> String {
    #"{"id":\#(id),"media_type":"person","name":"\#(name)","known_for_department":"Acting","profile_path":\#(photo),"known_for":\#(known)}"#
}
private func answer(_ results: String...) -> RecordingHTTP { RecordingHTTP(#"{"results":[\#(results.joined(separator: ","))]}"#) }
private let film = #"{"id":1,"media_type":"movie","title":"Dune"}"#
private func hit(_ id: String) -> MetaPreview { MetaPreview(id: id, type: "movie", name: id) }

@Test func oneRequestAnswersTitlesAndPeople() async throws {
    let http = answer(film, person(2, "Zendaya", photo: #""/z.jpg""#))
    let r = try await TMDBClient(apiKey: "K", http: http).searchAll("ze")
    #expect(r.titles.map(\.id) == ["tmdb:1"])
    #expect(r.people.map(\.name) == ["Zendaya"] && r.people[0].id == 2)
    #expect(r.people[0].photo?.hasSuffix("/z.jpg") == true)
    #expect(http.urls.count == 1)
    #expect(!r.peopleFirst)
}

@Test func aPersonAsTheBestHitLeads() async throws {
    let r = try await TMDBClient(apiKey: "K", http: answer(person(2, "Zendaya"), film)).searchAll("zendaya")
    #expect(r.peopleFirst)
}

@Test func peopleWithoutTitlesAreLeftOut() async throws {
    // Namesakes nobody can open anything from; they do not lead either.
    let r = try await TMDBClient(apiKey: "K", http: answer(person(3, "Dune X", known: "[]"), film)).searchAll("dune")
    #expect(r.people.isEmpty && !r.peopleFirst)
}

@Test func aPersonAloneIsAHit() {
    var s = SearchState()
    let t = s.begin(text: "zendaya", context: "p")!
    s.finish(t, answer: SearchAnswer(titles: [], people: [CastMember(id: 2, name: "Zendaya", role: nil, photo: nil)], peopleFirst: true))
    #expect(s.phase == .shown && s.people.count == 1 && s.peopleFirst)
    s.clear()
    #expect(s.people.isEmpty && !s.peopleFirst)
}

@Test func aFailedSearchKeepsNoPeople() {
    var s = SearchState()
    let t = s.begin(text: "zendaya", context: "p")!
    s.finish(t, answer: SearchAnswer(titles: [hit("a")], people: [CastMember(id: 2, name: "Zendaya", role: nil, photo: nil)], peopleFirst: true))
    let u = s.begin(text: "zendaya x", context: "p")!
    s.finish(u, answer: nil)
    #expect(s.phase == .failed && s.people.isEmpty && s.items.isEmpty)
}
