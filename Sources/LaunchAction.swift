import Foundation

enum LaunchAction: String, CaseIterable {
    case scan, mirror, files, main
    var url: URL { URL(string: "linkdesk://" + rawValue)! }
    init?(url: URL) {
        guard url.scheme?.lowercased() == "linkdesk", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/", let host = url.host,
              let action = Self(rawValue: host) else { return nil }
        self = action
    }
    static func selfTest() {
        for action in allCases { precondition(Self(url: action.url) == action) }
        for value in ["https://scan", "linkdesk://delete", "linkdesk://scan/other", "linkdesk://scan?command=other", "linkdesk://user@scan", "linkdesk://scan:80"] {
            precondition(Self(url: URL(string: value)!) == nil)
        }
        print("PASS: widget links route only scan / mirror / files / main; unsupported URL components rejected")
    }
}
