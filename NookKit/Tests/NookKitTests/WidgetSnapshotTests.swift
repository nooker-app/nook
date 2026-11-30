import Foundation
import Testing
@testable import NookKit

@Suite("Widget snapshot and reader links")
struct WidgetSnapshotTests {
    @Test("Reader links round-trip hostile URL characters without revealing paths")
    func links() throws {
        let library = NookReaderLink.token("/Users/test/iCloud/내 라이브러리")
        let article = "https://example.org/feed#한글?x=1&library=wrong/fragment"
        let url = NookReaderLink.url(libraryID: library, articleID: article, recommendation: true)
        let destination = try #require(NookReaderLink.destination(from: url))
        #expect(destination.libraryID == library)
        #expect(destination.articleToken == NookReaderLink.token(article))
        #expect(destination.recommendation)
        #expect(!url.absoluteString.contains("Users"))
        #expect(!url.absoluteString.contains("example.org"))
        #expect(NookReaderLink.destination(from: URL(string: url.absoluteString + "&library=" + library)!) == nil)
        #expect(NookReaderLink.destination(from: URL(string: "https://reader/" + destination.articleToken + "?library=" + library)!) == nil)
        #expect(NookReaderLink.destination(from: URL(string: "nook://reader/../../vault?library=" + library)!) == nil)
        #expect(NookReaderLink.destination(from: URL(string: "nook://source?smart=unread")!) == nil)
    }

    @Test("Snapshots stay bounded and preserve independent collection ordering")
    func collections() {
        let rows = (0..<20).map {
            NookWidgetStory(id: String($0), title: String(repeating: "가", count: 800),
                source: "feed", publishedAt: Date(timeIntervalSince1970: Double($0)), isUnread: true)
        }
        let snapshot = NookWidgetSnapshot(unreadCount: 20, latest: rows,
            recommended: Array(rows.reversed()), recent: [rows[8], rows[4]])
        #expect(snapshot.latest.count == 6)
        #expect(snapshot.recommended.count == 6)
        #expect(snapshot.stories(for: .recent).map(\.id) == ["8", "4"])
        #expect(snapshot.stories(for: .recommended).first?.id == "19")
        #expect(snapshot.latest.first?.title.count == 500)
    }

    @Test("Atomic snapshots skip unchanged data, clear old libraries and reject incompatible data")
    func persistence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("ReadingSnapshot.json")
        let first = NookWidgetSnapshot(libraryID: "one", unreadCount: 12)
        #expect(try NookWidgetStorage.write(first, to: url))
        var later = first
        later.generatedAt = .now.addingTimeInterval(60)
        #expect(try !NookWidgetStorage.write(later, to: url))
        #expect(NookWidgetStorage.read(from: url) == first)
        #expect(try NookWidgetStorage.write(NookWidgetSnapshot(), to: url))
        #expect(NookWidgetStorage.read(from: url)?.libraryID == nil)
        var newer = first
        newer.version = 99
        try JSONEncoder().encode(newer).write(to: url)
        #expect(NookWidgetStorage.read(from: url) == nil)
        try Data(repeating: 0, count: 256_001).write(to: url)
        #expect(NookWidgetStorage.read(from: url) == nil)
    }

    @Test("Language-only changes publish without changing stories or their reader links")
    func languageChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("ReadingSnapshot.json")
        let story = NookWidgetStory(id: "article", title: "원문 제목", source: "피드",
            publishedAt: Date(timeIntervalSince1970: 123), isUnread: true)
        let original = NookWidgetSnapshot(libraryID: "library", languageIdentifier: "ko",
            systemLanguages: ["ko-KR"], systemLocaleIdentifier: "ko_KR", unreadCount: 1,
            latest: [story], recommended: [story], recent: [story])
        #expect(try NookWidgetStorage.write(original, to: url))
        var updated = original
        for language: String? in ["en", "ko", nil] {
            updated.languageIdentifier = language
            #expect(try NookWidgetStorage.write(updated, to: url))
            #expect(try !NookWidgetStorage.write(updated, to: url))
            let saved = try #require(NookWidgetStorage.read(from: url))
            #expect(saved.languageIdentifier == language)
            #expect(saved.libraryID == original.libraryID)
            #expect(saved.unreadCount == original.unreadCount)
            #expect(saved.systemLanguages == ["ko-KR"])
            #expect(saved.systemLocaleIdentifier == "ko_KR")
            for collection in NookWidgetCollection.allCases {
                #expect(saved.stories(for: collection) == [story])
            }
        }
        // An OS preference change must refresh a System Default widget even
        // when the app preference remains nil and every story is unchanged.
        updated.systemLanguages = ["en-GB"]
        updated.systemLocaleIdentifier = "en_GB"
        #expect(try NookWidgetStorage.write(updated, to: url))
        #expect(NookWidgetStorage.read(from: url) == updated)
    }

    @Test("Existing snapshots without a language remain readable")
    func legacyLanguage() throws {
        let original = NookWidgetSnapshot(libraryID: "legacy", unreadCount: 42)
        var document = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        document.removeValue(forKey: "languageIdentifier")
        let decoded = try JSONDecoder().decode(NookWidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: document))
        #expect(decoded == original)
        #expect(decoded.languageIdentifier == nil)
        #expect(decoded.systemLanguages == nil)
        #expect(decoded.systemLocaleIdentifier == nil)
        #expect(decoded.localization.locale == .autoupdatingCurrent)
    }

    @Test("One widget process resolves each entry's language independently of cached bundle preferences")
    func localization() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.nook.test.widget-language",
            "CFBundleDevelopmentRegion": "en", "CFBundleLocalizations": ["en", "ko"]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: root.appendingPathComponent("Info.plist"))
        for (language, title) in [("en", "Latest stories"), ("ko", "최신 글")] {
            let folder = root.appendingPathComponent(language + ".lproj")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["Latest stories": title], format: .xml, options: 0)
                .write(to: folder.appendingPathComponent("Localizable.strings"))
        }
        let bundle = try #require(Bundle(url: root))
        // Prime Foundation's process-language lookup before switching entry locales.
        _ = bundle.localizedString(forKey: "Latest stories", value: nil, table: nil)
        for (language, expected) in [("ko", "최신 글"), ("en", "Latest stories"), ("ko", "최신 글"), ("ja", "Latest stories")] {
            let localization = NookWidgetLocalization(languageIdentifier: language)
            #expect(localization.string("Latest stories", bundle: bundle) == expected)
            #expect(localization.string("Missing key", bundle: bundle) == "Missing key")
            #expect(localization.locale.identifier == language)
        }
        // Exercise both directions independently of this test process's launch
        // language. Preserve the system's language priority and regional format.
        for (languages, locale, expected) in [
            (["ko-KR"], "ko_KR", "최신 글"),
            (["en-GB"], "en_GB", "Latest stories"),
            (["de-DE", "ko-KR"], "de_DE", "최신 글")
        ] {
            var snapshot = NookWidgetSnapshot(languageIdentifier: "en",
                systemLanguages: languages, systemLocaleIdentifier: locale)
            #expect(snapshot.localization.string("Latest stories", bundle: bundle) == "Latest stories")
            #expect(snapshot.localization.locale.identifier == "en")
            snapshot.languageIdentifier = nil
            #expect(snapshot.localization.string("Latest stories", bundle: bundle) == expected)
            #expect(snapshot.localization.locale.identifier == locale)
        }
    }
}
