import Foundation

struct ReaderResources {
    let example: URL
    let template: String
    let sanitizer: String
    let mobile: String
    let bridge: String
    let touch: String
    let mermaid: URL

    init(bundle: Bundle = .main) throws {
        func resource(_ name: String, _ ext: String, folder: String? = nil) throws -> URL {
            guard let url = bundle.url(forResource: name, withExtension: ext, subdirectory: folder) else {
                throw ReaderError.resources
            }
            return url
        }
        example = try resource("example", "html", folder: "Reader")
        template = try String(contentsOf: example, encoding: .utf8)
        sanitizer = try String(contentsOf: resource("reader-sanitize", "js"), encoding: .utf8)
        mobile = try String(contentsOf: resource("reader-mobile", "js"), encoding: .utf8)
        bridge = try String(contentsOf: resource("reader-bridge", "js"), encoding: .utf8)
        touch = try String(contentsOf: resource("reader-touch", "css"), encoding: .utf8)
        mermaid = try resource("mermaid.min", "js", folder: "Reader/runtime/vendor/mermaid")
    }

    func html(_ page: ReaderPage, mobile: Bool) throws -> String {
        let source = mobile ? "mermaid.js" : "data:application/javascript;base64," + (try Data(contentsOf: mermaid)).base64EncodedString()
        return try page.render(template: template, sanitizer: sanitizer, mermaidSource: source,
                               mobileScript: mobile ? self.mobile : nil, touchCSS: mobile ? touch : nil)
    }
}
