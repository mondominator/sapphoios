#if DEBUG
import UIKit

/// Debug builds only: `-wrapFixture full|small|long` signs in to a fake
/// in-process server, loads a fixture Wrap and opens the story, so the cards
/// can be checked without a server that has the endpoint.
///
/// - full: every card, the mockup's numbers.
/// - small: 3 books, no genre, no finished books, one missing cover.
/// - long: very long titles and names.
enum WrapFixture {
    static let argument = "wrapFixture"
    static let host = "sappho.wrapfixture"

    static var variant: String? {
        UserDefaults.standard.string(forKey: argument)
    }

    static var isActive: Bool { variant != nil }

    @MainActor
    static func apply(authRepository: AuthRepository) {
        guard let variant, let wrap = wrap(for: variant) else { return }
        URLProtocol.registerClass(WrapFixtureServer.self)
        authRepository.useInMemorySession(serverURL: URL(string: "http://\(host)")!, token: "wrap-fixture")
        WrapViewModel.shared.wrap = wrap
        WrapViewModel.shared.isStoryPresented = !ProcessInfo.processInfo.arguments.contains("-wrapFixtureClosed")
    }

    static func wrap(for variant: String) -> Wrap? {
        let json: String
        switch variant {
        case "small":
            json = """
            {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"eligible":true,
             "since":"2026-10-02","totalSeconds":20000,"booksFinished":0,"booksStarted":3,"longestFinished":null,
             "topBooks":[{"id":21,"title":"Project Hail Mary","author":"Andy Weir","seconds":9000},
                         {"id":99,"title":"A Book Without a Cover","author":null,"seconds":6000},
                         {"id":23,"title":"Piranesi","author":"Susanna Clarke","seconds":5000}],
             "topAuthor":{"name":"Andy Weir","seconds":9000,"bookCount":1},"topGenre":null,
             "listenerType":"early_bird","peakHour":6,"biggestDay":{"date":"2026-11-14","seconds":5400},
             "longestStreakDays":1}
            """
        case "long":
            json = """
            {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":false},"eligible":true,
             "since":"2026-01-01","totalSeconds":4000000,"booksFinished":142,"booksStarted":38,
             "longestFinished":{"id":31,"title":"The Wheel of Time, Book Fourteen: A Memory of Light (Unabridged Special Anniversary Edition)","author":"Robert Jordan and Brandon Sanderson","durationSeconds":148000},
             "topBooks":[{"id":31,"title":"The Wheel of Time, Book Fourteen: A Memory of Light (Unabridged Special Anniversary Edition)","author":"Robert Jordan and Brandon Sanderson","seconds":148000},
                         {"id":32,"title":"Jonathan Strange and Mr Norrell: A Novel in Three Volumes","author":"Susanna Clarke","seconds":120000},
                         {"id":33,"title":"The Hitchhiker's Guide to the Galaxy: The Complete Radio Series and More","author":"Douglas Adams, Dirk Maggs and a Very Large Cast","seconds":90000},
                         {"id":34,"title":"Short","author":"A","seconds":80000},
                         {"id":35,"title":"Gödel, Escher, Bach: An Eternal Golden Braid","author":"Douglas R. Hofstadter","seconds":70000}],
             "topAuthor":{"name":"Robert Jordan and Brandon Sanderson, with a Foreword by Someone Else","seconds":900000,"bookCount":14},
             "topGenre":{"name":"Science Fiction & Fantasy / Epic & High Fantasy","seconds":2000000},
             "listenerType":"daytime","peakHour":13,"biggestDay":{"date":"2026-07-04","seconds":43200},
             "longestStreakDays":187}
            """
        default:
            json = """
            {"year":2026,"window":{"opens":"2026-12-01","closes":"2027-01-07","open":true},"eligible":true,
             "since":"2026-03-20","totalSeconds":1123200,"booksFinished":27,"booksStarted":9,
             "longestFinished":{"id":12,"title":"The Way of Kings","author":"Brandon Sanderson","durationSeconds":162000},
             "topBooks":[{"id":3,"title":"Project Hail Mary","author":"Andy Weir","seconds":75600},
                         {"id":12,"title":"The Way of Kings","author":"Brandon Sanderson","seconds":64800},
                         {"id":5,"title":"Piranesi","author":"Susanna Clarke","seconds":36000},
                         {"id":6,"title":"Babel","author":"R. F. Kuang","seconds":32400},
                         {"id":7,"title":"Circe","author":"Madeline Miller","seconds":28800}],
             "topAuthor":{"name":"Brandon Sanderson","seconds":208800,"bookCount":6},
             "topGenre":{"name":"Fantasy","seconds":400000},
             "listenerType":"night_owl","peakHour":22,"biggestDay":{"date":"2026-08-09","seconds":25200},
             "longestStreakDays":23}
            """
        }
        return try? JSONDecoder().decode(Wrap.self, from: Data(json.utf8))
    }
}

/// Serves generated covers for the fixture (id 99 has none); every other
/// request fails as if the server were down, never with a 401.
final class WrapFixtureServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == WrapFixture.host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              url.pathComponents.last == "cover",
              let id = Int(url.pathComponents.dropLast().last ?? ""), id != 99,
              let data = Self.cover(id: id) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static let colors: [UIColor] = [
        UIColor(red: 0.95, green: 0.75, blue: 0.20, alpha: 1), // bright yellow
        UIColor(red: 0.15, green: 0.45, blue: 0.75, alpha: 1),
        UIColor(red: 0.80, green: 0.25, blue: 0.20, alpha: 1),
        UIColor(red: 0.20, green: 0.60, blue: 0.40, alpha: 1),
        UIColor(red: 0.55, green: 0.35, blue: 0.70, alpha: 1),
    ]

    private static func cover(id: Int) -> Data? {
        let size = CGSize(width: 600, height: 600)
        let base = colors[id % colors.count]
        let image = UIGraphicsImageRenderer(size: size).image { context in
            base.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.withAlphaComponent(0.25).setFill()
            context.fill(CGRect(x: 0, y: 380, width: 600, height: 120))
            let text = "Book \(id)" as NSString
            text.draw(at: CGPoint(x: 40, y: 400), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 64),
                .foregroundColor: UIColor.white,
            ])
        }
        return image.pngData()
    }
}
#endif
