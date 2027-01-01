import BookLibrary
import Foundation
import SpokenEngine
import Testing
@testable import OwnAudioBooks

/// O1: every file plays from the phone when it is there — the listener's download, then the
/// listening cache, then the stream — per file, so a partly downloaded book uses what it has.
@MainActor
@Suite("Part locator")
struct PartLocatorTests {
    private let book = "S|book"
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/phone/\(name)") }
    private func stream(_ id: String, hls: Bool = false) -> PlayPlan.Part {
        PlayPlan.Part(fileId: id, url: URL(string: "https://server.example/\(id)")!, startMs: 0, durationMs: 1000, contentType: "audio/mp4", isHLS: hls)
    }

    private func locator(downloaded: Set<String>, cached: Set<String>) -> PartLocator {
        let downloadedURLs = Dictionary(uniqueKeysWithValues: downloaded.map { ($0, url("download-\($0)")) })
        let cachedURLs = Dictionary(uniqueKeysWithValues: cached.map { ($0, url("cache-\($0)")) })
        return PartLocator(downloaded: { _, id in downloadedURLs[id] }, cached: { _, id in cachedURLs[id] })
    }

    @Test("the download wins over the listening cache, which wins over the stream")
    func order() async {
        let locator = locator(downloaded: ["a"], cached: ["a", "b"])
        #expect(await locator.locate(compositeId: book, fileId: "a") == .downloaded(url("download-a")))
        #expect(await locator.locate(compositeId: book, fileId: "b") == .cached(url("cache-b")))
        #expect(await locator.locate(compositeId: book, fileId: "c") == .stream)
    }

    @Test("a partly downloaded book plays its downloaded files from the phone and streams the rest")
    func partlyDownloaded() async {
        let locator = locator(downloaded: ["f2"], cached: ["f3"])
        let parts = await locator.parts(compositeId: book, files: [], streams: [stream("f1"), stream("f2"), stream("f3")])
        #expect(parts.map(\.id) == ["f1", "f2", "f3"])
        #expect(parts[0].url.absoluteString == "https://server.example/f1")
        #expect(parts[1].url == url("download-f2"))
        #expect(parts[2].url == url("cache-f3"))
    }

    @Test("an HLS transcode is never swapped for a file on the phone")
    func hlsStays() async {
        let parts = await locator(downloaded: ["all"], cached: []).parts(compositeId: book, files: [], streams: [stream("all", hls: true)])
        #expect(parts[0].isHLS && !parts[0].url.isFileURL)
    }

    @Test("original files stream through the look-ahead window; a saver stream or HLS does not")
    func windowedParts() async {
        let locator = locator(downloaded: [], cached: [])
        let original = await locator.parts(compositeId: book, files: [], streams: [stream("f1"), stream("hls", hls: true)], original: true)
        #expect(original[0].streamsByRange && original[0].contentType == "audio/mp4")
        #expect(!original[1].streamsByRange, "HLS is made as it plays")
        let saver = await locator.parts(compositeId: book, files: [], streams: [stream("f1")], original: false)
        #expect(!saver[0].streamsByRange, "a transcode doesn't answer Range")
    }

    @Test("the window is 10 minutes unless chosen otherwise, and the choice is kept")
    func lookAheadSetting() throws {
        let defaults = try #require(UserDefaults(suiteName: "lookahead-\(UUID().uuidString)"))
        #expect(PlaybackSettings(defaults: defaults).lookAheadMinutes == 10)
        PlaybackSettings(defaults: defaults).lookAheadMinutes = 15
        #expect(PlaybackSettings(defaults: defaults).lookAheadMinutes == 15)
        #expect(PlaybackSettings.lookAheadChoices == [5, 10, 15] && PlaybackSettings.constrainedLookAheadMinutes == 5)
        let model = AppModel.shared
        let before = model.settings.lookAheadMinutes
        defer { model.settings.lookAheadMinutes = before; model.applyPlaybackSettings() }
        model.settings.lookAheadMinutes = 5
        model.applyPlaybackSettings()
        #expect(model.streamWindow.lookAheadSecs == 300)
        #expect(model.engine.window === model.streamWindow)
    }

    @Test("whole files are fetched only once the player has a reserve")
    func reserveBeforeCaching() {
        func ready(_ saved: Int64?, buffered: Int64 = 0, remaining: Int64 = 3_600_000, toGoOn: Bool = false) -> Bool {
            AppModel.hasReserve(savedAheadMs: saved, bufferedAheadMs: buffered, remainingMs: remaining, lookAheadMs: 600_000, toGoOn: toGoOn)
        }
        #expect(!ready(0) && !ready(299_000) && ready(300_000), "half the window")
        #expect(!ready(20_000, buffered: 180_000), "with a window, the window decides")
        #expect(!ready(nil, buffered: 59_000) && ready(nil, buffered: 60_000), "a stream without one")
        #expect(ready(90_000, remaining: 91_000), "saved to the end")
        #expect(ready(150_000, toGoOn: true) && !ready(149_000, toGoOn: true), "once begun, given up below a quarter")
    }

    @Test("the file playing is fetched first, then the next, each three times at most")
    func cachingOrder() {
        func part(_ id: String, local: Bool = false, hls: Bool = false) -> SpokenPart {
            SpokenPart(id: id, url: local ? url(id) : URL(string: "https://server.example/\(id)")!, durationMs: 1000, isHLS: hls)
        }
        func next(_ parts: [SpokenPart], at: Int64 = 0, tries: [String: Int] = [:]) -> String? {
            AppModel.partToCache(in: BookTimeline(parts: parts), at: at, tries: tries)?.id
        }
        #expect(next([part("a"), part("b"), part("c")]) == "a")
        #expect(next([part("a", local: true), part("b"), part("c")]) == "b")
        #expect(next([part("a", local: true), part("b", local: true), part("c")]) == nil, "only one file ahead")
        #expect(next([part("a", local: true), part("b", local: true), part("c")], at: 1500) == "c")
        #expect(next([part("a"), part("b")], tries: ["a": 3]) == "b")
        #expect(next([part("a", hls: true), .unresolved(id: "b", durationMs: 1000)]) == nil)
    }

    @Test("offline, a partly downloaded book has its files on the phone and the others unresolved")
    func offline() async {
        let parts = await locator(downloaded: ["f1"], cached: ["f3"]).parts(
            compositeId: book, files: [("f1", 1000), ("f2", 2000), ("f3", 3000)], streams: nil
        )
        #expect(parts[0].url == url("download-f1") && parts[2].url == url("cache-f3"))
        #expect(parts[1].isUnresolved && parts[1].durationMs == 2000)
    }

    @Test("no network makes the player wait; Offline Mode by choice is a message")
    func message() {
        #expect(PartNotOnPhone().errorDescription?.isEmpty == false)
        #expect(!SpokenEngine.isNetworkUnavailable(PartNotOnPhone()), "nothing to wait for in Offline Mode")
        #expect(SpokenEngine.isNetworkUnavailable(NoSignal()))
        #expect(SpokenEngine.isNetworkUnavailable(URLError(.notConnectedToInternet)))
        #expect(!SpokenEngine.isNetworkUnavailable(SourceError.notFound))
    }

    @Test("a download finishing mid-book reaches the book playing, and only that book")
    func downloadMidBook() async {
        let model = AppModel.shared
        let composite = BookID.make(serverId: UUID(), bookId: "mid-book")
        let spoken = SpokenBook(id: composite, title: "T", author: nil, parts: [
            SpokenPart(id: "f1", url: URL(string: "https://server.example/f1")!, durationMs: 1000, isHLS: true),
            SpokenPart(id: "f2", url: URL(string: "https://server.example/f2")!, durationMs: 1000, isHLS: true),
        ], chapters: [])
        model.engine.load(spoken, at: 0, autoplay: false)
        defer { model.engine.stop(reporting: false) }
        model.downloads.onFileReady?("another|book", "f2", url("other"))
        #expect(model.engine.book?.timeline.parts[1].url.isFileURL == false)
        model.downloads.onFileReady?(composite, "f2", url("download-f2"))
        #expect(model.engine.book?.timeline.parts[1].url == url("download-f2"))
    }
}
