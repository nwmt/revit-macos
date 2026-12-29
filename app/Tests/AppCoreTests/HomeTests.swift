// The home screen's model: a row per Revit, one list of recent files, what needs attention, restore points of Revits gone.
import Foundation
import Testing
@testable import AppCore

private func row(_ name: String, _ year: String, _ extra: String = "") -> String {
    #"{"name":"\#(name)","year":"\#(year)","revit":true,"running":false,"addins":[]\#(extra)}"#
}

private func file(_ name: String, _ folder: String = "", path: String? = "/f") -> RecentFile {
    RecentFile(name: name, kind: "rvt", where: folder, path: path)
}

private func home(_ bottles: [String], watched: WatchedRun? = nil, failure: Failure? = nil, starting: Set<String> = [],
                  recent: [String: [RecentFile]] = [:], trackpad: TrackpadLine = .off, left: Int = 0, points: String = "") throws -> HomeContent {
    HomeContent.make(status: try windowStatus(bottles.joined(separator: ","), points: points), watched: watched, failure: failure,
                     starting: starting, recent: recent, trackpad: trackpad, programsLeft: left)
}

@Test func homePutsTheNewestRevitFirst() throws {
    #expect(try home([row("rvt2020-a", "2020"), row("rvt2027-b", "2027")]).rows.map(\.year) == [2027, 2020])
}

@Test func homeNamesTheBottleOnlyWhenAYearIsThereTwice() throws {
    let c = try home([row("rvt2020-a", "2020"), row("rvt2027-a", "2027"), row("rvt2027-b", "2027")])
    #expect(c.rows.map(\.showsBottle) == [true, true, false])
    #expect(c.rows.map(\.bottle) == ["rvt2027-a", "rvt2027-b", "rvt2020-a"])
}

@Test func homeSaysWhatEachRevitIsDoing() throws {
    let set = run(.set(year: 2027, bottle: "rvt2027-a", settings: ["retina=off"]),
                  events: [.start(runID: "a", command: "set", year: 2027, bottle: "rvt2027-a", pid: 1)])
    let one = [row("rvt2027-a", "2027")]
    #expect(try home(one).rows[0].state == .ready)
    #expect(try home(one, starting: ["rvt2027-a"]).rows[0].state == .starting)
    #expect(try home(one, watched: set).rows[0].state == .working)
    #expect(try home([row("rvt2027-a", "2027", #","ready":false"#)]).rows[0].state == .unfinished)
    #expect(try home([row("rvt2027-a", "2027", #","ready":false"#)], watched: set).rows[0].state == .working)
    let running = #"{"name":"rvt2027-a","year":"2027","revit":true,"running":true,"revit_pids":[7],"addins":[]}"#
    #expect(try home([running], starting: ["rvt2027-a"]).rows[0].state == .running([7]))
}

@Test func homeWarnsOnlyAboutARevitThatIsNotKnownToWork() throws {
    func caveat(_ status: String) throws -> String? {
        try home([row("rvt2027-a", "2027", #","support":{"status":"\#(status)","tested":"","gaps":""}"#)]).rows[0].caveat
    }
    #expect(try caveat("works") == nil); #expect(try caveat("mostly") == "Mostly works"); #expect(try caveat("untested") == "Not tested")
}

@Test func homeMixesTheRecentFilesOfAllRevitsTheRunningOneFirst() throws {
    let running = #"{"name":"rvt2020-a","year":"2020","revit":true,"running":true,"revit_pids":[7],"addins":[]}"#
    let c = try home([running, row("rvt2027-b", "2027")],
                     recent: ["rvt2020-a": [file("a1"), file("a2"), file("a3")], "rvt2027-b": [file("b1")], "gone": [file("x")]])
    #expect(c.files.map(\.file.name) == ["a1", "b1", "a2", "a3"]); #expect(c.files.map(\.year) == [2020, 2027, 2020, 2020])
    #expect(Set(c.files.map(\.id)).count == 4)
}

@Test func homeNamesTheBottleOfAFileOnlyWhenItsYearIsThereTwice() throws {
    let c = try home([row("rvt2020-a", "2020"), row("rvt2027-a", "2027"), row("rvt2027-b", "2027")],
                     recent: ["rvt2020-a": [file("a")], "rvt2027-b": [file("b")]])
    #expect(c.files.map(\.bottle) == ["rvt2027-b", "rvt2020-a"]); #expect(c.files.map(\.showsBottle) == [true, false])
}

@Test func homeSearchLooksInNameFolderAndYear() throws {
    let c = try home([row("rvt2020-a", "2020"), row("rvt2027-b", "2027")],
                     recent: ["rvt2020-a": [file("House.rvt", "Projects › Lake")], "rvt2027-b": [file("Tower.rvt", "Work")]])
    #expect(c.files(matching: "  ").count == 2)
    #expect(c.files(matching: "house").map(\.file.name) == ["House.rvt"]); #expect(c.files(matching: "lake").map(\.file.name) == ["House.rvt"])
    #expect(c.files(matching: "2027 tow").map(\.file.name) == ["Tower.rvt"]); #expect(c.files(matching: "2020 tow").isEmpty)
}

@Test func homeShowsTheTaskWithItsPercent() throws {
    let w = run(install, events: [startInstall, .action(id: "revit", state: "running", exit: nil),
                                  .progress(step: "download", done: 5_368_709_120, total: 10_737_418_240)])
    let c = try home([], watched: w)
    #expect(c.notices == [.task(title: "Installing Revit 2025 — Downloading 50%", percent: 50)])
}

@Test func homeShowsNoticesTheMostUrgentFirst() throws {
    let w = run(install, phase: .ended, events: [startInstall])
    let c = try home([row("rvt2027-a", "2027")], watched: w, failure: .partial(steps: [], logDir: "", downloadFailed: false), trackpad: .lost, left: 2)
    #expect(c.notices == [.failed(title: "Revit 2025: install finished with problems — details"), .trackpad("Trackpad: permission lost"), .programsLeft(2)])
}

@Test func homeSaysWhatThisMacLacksOnlyWhenARevitNeedsIt() throws {
    func status(_ bottles: String) throws -> EngineStatus {
        try EngineStatus.decode(Data(#"{"crossover":{"found":false,"path":"","version":"","supported":false},"rosetta":false,"busy":{"busy":false,"command":"","run_id":"","pid":"","pid_start":"","pgid":"","ctx":""},"bottles":[\#(bottles)]}"#.utf8))
    }
    func notices(_ bottles: String) throws -> [HomeNotice] {
        HomeContent.make(status: try status(bottles), watched: nil, failure: nil, starting: [], recent: [:], trackpad: .off, programsLeft: 0).notices
    }
    #expect(try notices(row("rvt2027-a", "2027")) == [.noCrossOver, .noRosetta]); #expect(try notices("").isEmpty)
    let rows = HomeContent.rows(status: try status(row("rvt2027-a", "2027")), watched: nil, starting: [])
    #expect(rows.map(\.state) == [.blocked])
}

@Test func homeKeepsRestorePointsOfRevitsThatAreGone() throws {
    let c = try home([bottle2027], points: point2027 + "," + pointGone)
    #expect(c.orphans == [OrphanPoints(bottle: "rvt2024-a", year: 2024, points: [RestorePoint(bottle: "rvt2024-a", year: "2024", id: "20261001-100000", time: "2026-10-01T10:00:00Z", bytes: 9)])])
}

@Test func homeBeforeTheFirstAnswerIsNotEmptyButLoading() throws {
    let c = HomeContent.make(status: nil, watched: nil, failure: nil, starting: [], recent: [:], trackpad: .off, programsLeft: 0)
    #expect(!c.loaded); #expect(try home([]).loaded)
}

@Test func aFileOnItsWayIsNamedWhenNoRowShowsIt() throws {
    let c = try home([row("rvt2027-a", "2027")], recent: ["rvt2027-a": [file("House.rvt", path: "/p/House.rvt")]])
    let house = URL(fileURLWithPath: "/p/House.rvt"), other = URL(fileURLWithPath: "/p/Other.rvt")
    #expect(c.openingName(house, among: c.files) == nil); #expect(c.openingName(other, among: c.files) == "Other.rvt")
    #expect(c.openingName(house, among: []) == "House.rvt"); #expect(c.openingName(nil, among: c.files) == nil)
}
