import SwiftUI
import UniformTypeIdentifiers
import UIKit
import PhotosUI
import PDFKit
import AVFoundation
import CoreText
import CoreFoundation
import ZIPFoundation
import SwiftSoup

// MARK: - Models and local persistence
struct Chapter: Codable, Identifiable {
    var id = UUID()
    var title: String
    var text: String
    var image: String? = nil
    var pdfPage: Int? = nil
    var remoteURL: String? = nil
    var remoteOrder: Int? = nil
}
struct Book: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var author = ""
    var format: String
    var original: String
    var cover: String? = nil
    var category = "未分类"
    var count = 1
    var position = 0
    var pageOffset = 0
    var reading: Double = 0
    var listening: Double = 0
    var bookmarks: [Int] = []
    var lastOpened = Date()
    var sourceKey: String? = nil
    var layout: BookLayout? = nil
}
struct ReadingDay: Codable, Identifiable {
    var id: String
    var reading: Double = 0
    var listening: Double = 0
}
struct ImportedFont: Codable, Identifiable {
    var id: String { name }
    var name: String
    var file: String
}
struct Preferences: Codable {
    var theme = "梦幻紫"
    var font = ""
    var size = 21.0
    var line = 9.0
    var letter = 0.0
    var paragraph = 12.0
    var margin = 24.0
    var indentation = true
    var smart = true
    var paging = "左右滑动"
    var background: String? = nil
    var opacity = 0.35
    var blur = 0.0
    var brightness = 0.0
    var textHex: String? = nil
    var accentHex: String? = nil
    var paperHex: String? = nil
    var voice = ""
    var rate = 0.47
    var pitch = 1.0
    var volume = 1.0
}
struct BookLayout: Codable, Hashable {
    var size: Double
    var line: Double
    var letter: Double
    var paragraph: Double
    var margin: Double
    var indentation: Bool
    var smart: Bool
    var paging: String
    var font: String?
    init(_ p: Preferences) {
        size = p.size; line = p.line; letter = p.letter; paragraph = p.paragraph
        margin = p.margin; indentation = p.indentation; smart = p.smart; paging = p.paging; font = p.font
    }
    func applying(to original: Preferences) -> Preferences {
        var p = original
        p.size = size; p.line = line; p.letter = letter; p.paragraph = paragraph
        p.margin = margin; p.indentation = indentation; p.smart = smart; p.paging = paging; p.font = font ?? original.font
        return p
    }
}
struct SavedTheme: Codable, Identifiable {
    var id = UUID()
    var name: String
    var preferences: Preferences
}
enum ReaderError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(s) = self { return s }; return nil }
}
func duration(_ seconds: Double) -> String {
    let m = Int(max(0, seconds) / 60)
    return m >= 60 ? "\(m / 60)小时\(m % 60)分" : m == 0 ? "\(Int(max(0, seconds)))秒" : "\(m)分钟"
}
func dayKey(_ date: Date = Date()) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date)
}
final class LibraryStore: ObservableObject {
    let root: URL
    @Published var books: [Book] = []
    @Published var days: [ReadingDay] = []
    @Published var prefs = Preferences()
    @Published var fonts: [ImportedFont] = []
    @Published var themes: [SavedTheme] = []
    @Published var error: String?
    private var lastTimeWrite = Date.distantPast
    init() {
        root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("NaifuLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        books = load("books.json", fallback: [])
        days = load("days.json", fallback: [])
        prefs = load("settings.json", fallback: Preferences())
        fonts = load("fonts.json", fallback: [])
        themes = load("themes.json", fallback: [])
        for font in fonts { CTFontManagerRegisterFontsForURL(root.appendingPathComponent(font.file) as CFURL, .process, nil) }
    }
    func load<T: Decodable>(_ name: String, fallback: T) -> T {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)), let obj = try? JSONDecoder().decode(T.self, from: data) else { return fallback }
        return obj
    }
    func write<T: Encodable>(_ value: T, _ name: String) throws {
        try JSONEncoder().encode(value).write(to: root.appendingPathComponent(name), options: .atomic)
    }
    func save() {
        do { try write(books, "books.json"); try write(days, "days.json"); try write(prefs, "settings.json"); try write(fonts, "fonts.json"); try write(themes, "themes.json") }
        catch { self.error = error.localizedDescription }
    }
    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func book(_ id: UUID) -> Book? { books.first { $0.id == id } }
    func chapters(_ book: Book) -> [Chapter] {
        guard let d = try? Data(contentsOf: folder(book.id).appendingPathComponent("chapters.json")), let c = try? JSONDecoder().decode([Chapter].self, from: d) else { return [] }
        return c
    }
    func update(_ id: UUID, _ body: (inout Book) -> Void) {
        if let i = books.firstIndex(where: { $0.id == id }) { body(&books[i]); save() }
    }
    func addTime(_ id: UUID, _ seconds: Double, listening: Bool) {
        guard seconds > 0, let i = books.firstIndex(where: {$0.id == id}) else { return }
        let key = dayKey()
        if !days.contains(where: {$0.id == key}) { days.append(ReadingDay(id: key)) }
        guard let d = days.firstIndex(where: {$0.id == key}) else { return }
        if listening { books[i].listening += seconds; days[d].listening += seconds }
        else { books[i].reading += seconds; days[d].reading += seconds }
        if Date().timeIntervalSince(lastTimeWrite)>=5{lastTimeWrite=Date();save()}
    }
    func image(_ file: String?) -> UIImage? {
        guard let file else { return nil }; return UIImage(contentsOfFile: root.appendingPathComponent(file).path)
    }
    func copyImage(_ data: Data) throws -> String {
        guard let image = UIImage(data: data), let jpg = image.jpegData(compressionQuality: 0.85) else { throw ReaderError.message("图片无法打开") }
        let name = "image-\(UUID().uuidString).jpg"
        try jpg.write(to: root.appendingPathComponent(name), options: .atomic); return name
    }
    func addFont(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let name = "font-\(UUID().uuidString).\(url.pathExtension.lowercased())"
        let dest = root.appendingPathComponent(name)
        try FileManager.default.copyItem(at: url, to: dest)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(dest as CFURL) as? [CTFontDescriptor], !descriptors.isEmpty else {
            try? FileManager.default.removeItem(at: dest); throw ReaderError.message("不是有效的字体文件")
        }
        CTFontManagerRegisterFontsForURL(dest as CFURL, .process, nil)
        for descriptor in descriptors {
            let font = CTFontCreateWithFontDescriptor(descriptor, 18, nil)
            let postscript = CTFontCopyPostScriptName(font) as String
            if !fonts.contains(where: {$0.name == postscript}) { fonts.append(ImportedFont(name: postscript, file: name)) }
        }
        save()
    }
    func remove(_ book: Book) {
        books.removeAll { $0.id == book.id }; save()
        try? FileManager.default.removeItem(at: folder(book.id))
    }
    static func stagePickedBook(_ url: URL) throws -> URL {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard BookParser.supported.contains(ext) else {
            throw ReaderError.message("不支持的文件格式：\(url.lastPathComponent)")
        }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("NaifuImports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let copy = staging.appendingPathComponent(url.lastPathComponent)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            do { try FileManager.default.copyItem(at: readableURL, to: copy) }
            catch { copyError = error }
        }
        if let error = coordinationError {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        if let error = copyError {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return copy
    }

    @discardableResult @MainActor func importBook(_ url: URL) async -> Book? {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        var book = Book(title: url.deletingPathExtension().lastPathComponent, format: url.pathExtension.lowercased(), original: "original." + url.pathExtension.lowercased())
        let dir = folder(book.id)
        do {
            guard BookParser.supported.contains(book.format) else { throw ReaderError.message("不支持的格式：\(book.format)") }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(book.original)
            let format = book.format
            try await Task.detached(priority: .userInitiated) {
                var coordinationError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                    do { try FileManager.default.copyItem(at: readable, to: dest) }
                    catch { copyError = error }
                }
                if let error = coordinationError { throw error }
                if let error = copyError { throw error }
            }.value
            let parsed = try await Task.detached(priority: .userInitiated) { try BookParser.parse(dest, format: format, into: dir) }.value
            guard !parsed.chapters.isEmpty else { throw ReaderError.message("没有可阅读的内容，可能是加密或损坏的文件。") }
            if !parsed.title.isEmpty { book.title = parsed.title }
            book.author = parsed.author
            book.count = parsed.chapters.count
            if let cover = parsed.cover { book.cover = try? copyImage(cover) }
            try JSONEncoder().encode(parsed.chapters).write(to: dir.appendingPathComponent("chapters.json"), options: .atomic)
            // Commit the shelf index before reporting success.
            let newBooks = [book] + books
            try write(newBooks, "books.json")
            books = newBooks
            return book
        } catch {
            try? FileManager.default.removeItem(at: dir)
            if let cover = book.cover { try? FileManager.default.removeItem(at: root.appendingPathComponent(cover)) }
            self.error = "\(url.lastPathComponent)：\(error.localizedDescription)"
            return nil
        }
    }
}

// MARK: - Format parsers (ZIPFoundation handles ZIP containers)
final class XMLNode {
    let name: String
    let attributes: [String: String]
    var children: [XMLNode] = []
    var parts: [String] = []
    init(_ name: String, _ attributes: [String:String] = [:]) { self.name = name.split(separator: ":").last.map(String.init) ?? name; self.attributes = attributes }
    var rawText: String { parts.joined() }
    var text: String { rawText.trimmingCharacters(in: .whitespacesAndNewlines) }
    func all(_ name: String) -> [XMLNode] { children.flatMap { ($0.name == name ? [$0] : []) + $0.all(name) } }
}
final class XMLTree: NSObject, XMLParserDelegate {
    let root = XMLNode("root")
    private var stack: [XMLNode] = []
    func parse(_ data: Data) throws -> XMLNode {
        let p = XMLParser(data: data); p.delegate = self; p.shouldResolveExternalEntities = false
        stack = [root]; guard p.parse() else { throw ReaderError.message("无法读取书籍 XML 结构") }; return root
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        let n = XMLNode(elementName, attributeDict); stack.last?.children.append(n); stack.append(n)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { for node in stack { node.parts.append(string) } }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { if let s = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: s) } }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { if stack.count > 1 { stack.removeLast() } }
}
struct ParsedBook {
    var title = ""
    var author = ""
    var chapters: [Chapter]
    var cover: Data? = nil
}
enum BookParser {
    static let supported = ["txt","epub","pdf","html","htm","docx","fb2","cbz"]
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF,0xFE]) || data.starts(with: [0xFE,0xFF]) { return String(data: data, encoding: .utf16) }
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String(data: data, encoding: String.Encoding(rawValue: gb))
    }
    static func replace(_ s: String, _ pattern: String, _ result: String) -> String {
        s.replacingOccurrences(of: pattern, with: result, options: [.regularExpression, .caseInsensitive])
    }
    static func plainHTML(_ html: String) -> String {
        var s = replace(html, "(?s)<(script|style|head|svg)[^>]*>.*?</\\1\\s*>", "")
        s = replace(s, "(?i)<br\\b[^>]*>|</(?:p|h[1-6]|div|li|section|blockquote|tr)\\s*>", "\n")
        s = replace(s, "<[^>]*>", "")
        for (key, value) in ["&nbsp;":" ", "&lt;":"<", "&gt;":">", "&quot;":"\"", "&apos;":"'", "&#39;":"'", "&amp;":"&"] { s = s.replacingOccurrences(of: key, with: value) }
        if let re = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
            let ns = s as NSString
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let n = ns.substring(with: m.range(at: 1))
                let v = n.hasPrefix("x") ? UInt32(n.dropFirst(), radix: 16) : UInt32(n)
                if let v, let scalar = UnicodeScalar(v), let range = Range(m.range, in: s) { s.replaceSubrange(range, with: String(scalar)) }
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func heading(_ html: String) -> String? {
        guard let r = html.range(of: "(?is)<h[1-3]\\b[^>]*>.*?</h[1-3]>", options: .regularExpression) else { return nil }
        let s = plainHTML(String(html[r])); return s.isEmpty ? nil : s
    }
    static func split(_ text: String, fallback: String = "正文") -> [Chapter] {
        let s = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let heading = #"^\s*(第[零一二三四五六七八九十百千万两0-9〇]+[章节回卷部篇集].{0,65}|序章|序言|楔子|引子|尾声|后记|番外.{0,40}|chapter\s+\d+.{0,65})\s*$"#
        var out: [Chapter] = [], title = fallback, lines: [String] = []
        func flush() {
            let body = lines.joined(separator: "\n")
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(Chapter(title: title, text: body)) }
            lines.removeAll(keepingCapacity: true)
        }
        for line in s.components(separatedBy: "\n") {
            if line.range(of: heading, options: [.regularExpression,.caseInsensitive]) != nil { flush(); title = line.trimmingCharacters(in: .whitespaces) }
            else { lines.append(line) }
        }
        flush(); return out
    }
    static func xml(_ data: Data) throws -> XMLNode { try XMLTree().parse(data) }
    static func zipData(_ archive: Archive, _ name: String, limit: Int = 30_000_000) throws -> Data {
        let trimmed = name.hasPrefix("/") ? String(name.dropFirst()) : name
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        let candidates = [name, trimmed, trimmed.removingPercentEncoding ?? trimmed, encoded]
        let entry = candidates.compactMap { archive[$0] }.first ?? archive.first {
            ($0.path.removingPercentEncoding ?? $0.path) == (trimmed.removingPercentEncoding ?? trimmed)
        }
        guard let e = entry, e.type == .file, UInt64(e.uncompressedSize) <= UInt64(limit) else {
            throw ReaderError.message("电子书内部文件缺失或过大：\(name)")
        }
        var data = Data()
        _ = try archive.extract(e) { chunk in
            guard data.count + chunk.count <= limit else { throw ReaderError.message("解压大小超过限制") }
            data.append(chunk)
        }
        return data
    }
    static func resolved(_ base: String, _ href: String) -> String {
        let h = String(href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        let decoded = h.removingPercentEncoding ?? h
        let prefix = (base as NSString).deletingLastPathComponent
        let path = prefix.isEmpty ? decoded : prefix + "/" + decoded
        return (path as NSString).standardizingPath
    }
    static func parse(_ url: URL, format: String, into dir: URL) throws -> ParsedBook {
        switch format {
        case "txt","html","htm","fb2":
            let fileSize = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            guard fileSize < 120_000_000 else { throw ReaderError.message("文本文件过大") }
            let d = try Data(contentsOf: url)
            if format == "fb2" {
                let tree = try xml(d)
                let title = tree.all("book-title").first?.text ?? ""
                let author = tree.all("author").first?.children.map(\.text).joined(separator: " ") ?? ""
                let bodies = tree.all("body")
                var chapters: [Chapter] = []
                for body in bodies {
                    for sec in body.all("section") {
                        let ps = sec.children.filter {$0.name == "p" || $0.name == "subtitle" || $0.name == "poem"}.map(\.text)
                        if !ps.isEmpty { chapters.append(Chapter(title: sec.children.first(where: {$0.name == "title"})?.text ?? "第\(chapters.count+1)节", text: ps.joined(separator:"\n\n"))) }
                    }
                    if chapters.isEmpty && !body.text.isEmpty { chapters = split(body.text) }
                }
                var cover: Data?
                if let img = tree.all("coverpage").first?.all("image").first,
                   let href = img.attributes["l:href"] ?? img.attributes["xlink:href"] ?? img.attributes["href"],
                   let bin = tree.all("binary").first(where: {$0.attributes["id"] == String(href.dropFirst())}) { cover = Data(base64Encoded: bin.text, options: .ignoreUnknownCharacters) }
                return ParsedBook(title: title, author: author, chapters: chapters, cover: cover)
            }
            guard let text = decode(d) else { throw ReaderError.message("无法识别文本编码") }
            return ParsedBook(chapters: split(format == "txt" ? text : plainHTML(text)))
        case "epub":
            let zip = try Archive(url: url, accessMode: .read)
            let container = try? xml(zipData(zip, "META-INF/container.xml"))
            let rootPath = container?.all("rootfile").first?.attributes["full-path"]
            let fallbackPath = zip.first { $0.type == .file && $0.path.lowercased().hasSuffix(".opf") }?.path
            guard let opf = rootPath ?? fallbackPath else { throw ReaderError.message("EPUB 缺少 OPF 目录文件，文件可能不完整。") }
            let package = try xml(zipData(zip, opf))
            let manifest = package.all("item")
            var byID: [String:XMLNode] = [:]
            for n in manifest { if let id = n.attributes["id"] { byID[id] = n } }
            // Resolve TOC labels from EPUB 2 NCX and EPUB 3 navigation.
            var labels: [String:String] = [:]
            for item in manifest {
                guard let href = item.attributes["href"] else { continue }
                let path = resolved(opf, href)
                if item.attributes["media-type"] == "application/x-dtbncx+xml", let data = try? zipData(zip,path), let ncx = try? xml(data) {
                    for point in ncx.all("navPoint") {
                        if let source = point.children.first(where: {$0.name == "content"})?.attributes["src"], let label = point.children.first(where: {$0.name == "navLabel"})?.text { labels[resolved(path,source)] = label }
                    }
                }
                if item.attributes["properties"]?.components(separatedBy: " ").contains("nav") == true, let data = try? zipData(zip,path), let nav = try? xml(data) {
                    for a in nav.all("a") { if let href = a.attributes["href"], !a.text.isEmpty { let key = resolved(path,href); if labels[key] == nil { labels[key] = a.text } } }
                }
            }
            var chapters: [Chapter] = []
            var bytes = 0
            let spineItems = package.all("itemref").compactMap { ref -> XMLNode? in
                guard let id = ref.attributes["idref"] else { return nil }
                return byID[id]
            }
            let readingItems = spineItems.isEmpty ? manifest.filter {
                let media = $0.attributes["media-type"] ?? ""
                return ["application/xhtml+xml", "text/html"].contains(media) && $0.attributes["properties"]?.contains("nav") != true
            } : spineItems
            for item in readingItems {
                guard let href = item.attributes["href"] else { continue }
                let path = resolved(opf,href)
                let data = try zipData(zip,path); bytes += data.count
                guard bytes < 120_000_000 else { throw ReaderError.message("电子书正文过大") }
                guard let html = decode(data) else { continue }
                let body = plainHTML(html)
                let title=labels[path] ?? heading(html) ?? "第\(chapters.count+1)章"
                if !body.isEmpty { chapters.append(Chapter(title:title,text:body)) }
                else if let doc=try? SwiftSoup.parse(html),let img=try? doc.select("img[src]").first(),let src=try? img.attr("src"),!src.isEmpty {
                    let imagePath=resolved(path,src)
                    if let imageData=try? zipData(zip,imagePath),UIImage(data:imageData) != nil {
                        let name="epub-image-\(chapters.count)."+(imagePath as NSString).pathExtension
                        try imageData.write(to:dir.appendingPathComponent(name),options:.atomic)
                        chapters.append(Chapter(title:title,text:"",image:name))
                    }
                }
            }
            let coverID = package.all("meta").first(where: {$0.attributes["name"] == "cover"})?.attributes["content"]
            let coverItem = manifest.first { $0.attributes["properties"]?.components(separatedBy: " ").contains("cover-image") == true || (coverID != nil && $0.attributes["id"] == coverID) }
            var cover: Data?
            if let href = coverItem?.attributes["href"] { cover = try? zipData(zip, resolved(opf,href)) }
            return ParsedBook(title: package.all("title").first?.text ?? "", author: package.all("creator").first?.text ?? "", chapters: chapters, cover: cover)
        case "docx":
            let zip = try Archive(url: url, accessMode: .read)
            let tree = try xml(zipData(zip,"word/document.xml"))
            var text: [String] = []
            for p in tree.all("p") {
                let line = p.all("t").map(\.rawText).joined()
                if !line.isEmpty { text.append(line) }
            }
            return ParsedBook(chapters: split(text.joined(separator:"\n")))
        case "cbz":
            let zip = try Archive(url: url, accessMode: .read)
            let files = zip.filter { $0.type == .file && ["jpg","jpeg","png","webp","gif"].contains(($0.path as NSString).pathExtension.lowercased()) && !$0.path.contains("__MACOSX") }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            var chapters: [Chapter] = []; var cover: Data?; var bytes = 0
            for (index,e) in files.enumerated() {
                let data = try zipData(zip,e.path); bytes += data.count
                guard bytes < 700_000_000 else { throw ReaderError.message("漫画解压后过大") }
                let name = "comic-\(index).\((e.path as NSString).pathExtension)"
                try data.write(to: dir.appendingPathComponent(name),options:.atomic)
                if index == 0 { cover = data }
                chapters.append(Chapter(title:"第\(index+1)页",text:"",image:name))
            }
            return ParsedBook(chapters:chapters,cover:cover)
        case "pdf":
            guard let doc = PDFDocument(url:url), !doc.isLocked, doc.pageCount > 0 else { throw ReaderError.message("PDF 无法打开或需要密码") }
            var titles: [Int:String] = [:]
            func collect(_ node: PDFOutline) {
                if let page = node.destination?.page, let label = node.label { let n = doc.index(for:page); if titles[n] == nil { titles[n] = label } }
                for i in 0..<node.numberOfChildren { if let c = node.child(at:i) { collect(c) } }
            }
            if let outline = doc.outlineRoot { collect(outline) }
            let chapters = (0..<doc.pageCount).map { index in Chapter(title: titles[index] ?? "第\(index+1)页",text:doc.page(at:index)?.string ?? "",pdfPage:index) }
            let cover = doc.page(at:0)?.thumbnail(of:CGSize(width:240,height:340),for:.cropBox).jpegData(compressionQuality:0.8)
            return ParsedBook(title:doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? "",author:doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? "",chapters:chapters,cover:cover)
        default: throw ReaderError.message("暂不支持 \(format.uppercased())。请转换成 EPUB 或 TXT；加密文件不支持。")
        }
    }
}

// MARK: - Style
extension Color {
    init(hex: UInt32) { self.init(red: Double((hex >> 16) & 255)/255, green: Double((hex >> 8) & 255)/255, blue: Double(hex & 255)/255) }
}
extension Preferences {
    var palette: (Color,Color,Color) {
        let preset = basePalette
        let accent=accentHex.flatMap{UInt32($0,radix:16)}.map{Color(hex:$0)} ?? preset.1
        let paper=paperHex.flatMap{UInt32($0,radix:16)}.map{Color(hex:$0)} ?? preset.0
        return (paper,accent,preset.2)
    }
    var basePalette: (Color,Color,Color) {
        switch theme {
        case "奶油粉": return (Color(hex:0xFFF0F0),Color(hex:0xA75A79),Color(hex:0x442D38))
        case "复古纸张": return (Color(hex:0xF3E6CA),Color(hex:0x977248),Color(hex:0x473624))
        case "护眼绿": return (Color(hex:0xE2EDE1),Color(hex:0x527C63),Color(hex:0x243E31))
        case "纯黑夜间": return (Color(hex:0x101016),Color(hex:0xB9A6FF),Color(hex:0xE6E0EE))
        default: return (Color(hex:0xF4EFFC),Color(hex:0x7957BA),Color(hex:0x38294F))
        }
    }
    var ink: Color {
        if let textHex, let v = UInt32(textHex.trimmingCharacters(in: CharacterSet(charactersIn:"#")),radix:16) { return Color(hex:v) }
        return palette.2
    }
    var uiFont: UIFont {
        UIFont(name: font,size:CGFloat(size)) ?? UIFont.systemFont(ofSize:CGFloat(size))
    }
}
struct GlassCard: ViewModifier {
    func body(content: Content) -> some View {
        content.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(.primary.opacity(0.055),lineWidth:1))
    }
}
struct ReaderGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius:26))
        } else {
            content.background(.regularMaterial,in:RoundedRectangle(cornerRadius:26))
        }
    }
}
extension View {
    func glassCard() -> some View { modifier(GlassCard()) }
    func readerGlass() -> some View { modifier(ReaderGlass()) }
}
struct Cover: View {
    @EnvironmentObject var store: LibraryStore
    let book: Book
    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius:12).fill(LinearGradient(colors:[store.prefs.palette.1, Color(hex:0xD6B9E6)],startPoint:.topLeading,endPoint:.bottomTrailing))
                if let image = store.image(book.cover) { Image(uiImage:image).resizable().scaledToFill().frame(width:geo.size.width,height:geo.size.height).clipped() }
                else {
                    VStack(alignment:.leading,spacing:10) {
                        Image(systemName:"book.closed.fill").font(.system(size:28,weight:.light))
                        Text(book.title).font(.system(size:17,weight:.semibold,design:.serif)).lineLimit(4)
                        Spacer()
                        Text(book.format.uppercased()).font(.caption2.monospaced())
                    }.foregroundStyle(.white).padding(13).frame(maxWidth:.infinity,alignment:.leading)
                }
            }.clipShape(RoundedRectangle(cornerRadius:12))
        }.aspectRatio(0.70,contentMode:.fit).shadow(color:.black.opacity(0.12),radius:9,y:5)
    }
}
struct Backdrop: View {
    @EnvironmentObject var store: LibraryStore
    var reading = false
    var body: some View {
        ZStack {
            if reading { store.prefs.palette.0 }
            else { Color(uiColor: .systemBackground) }
            if reading, let image = store.image(store.prefs.background) {
                GeometryReader { g in Image(uiImage:image).resizable().scaledToFill().frame(width:g.size.width,height:g.size.height).clipped().blur(radius:store.prefs.blur).brightness(store.prefs.brightness).opacity(store.prefs.opacity) }
            } else if !reading {
                RadialGradient(colors:[store.prefs.palette.1.opacity(0.12),.clear],center:.topTrailing,startRadius:0,endRadius:520)
            }
        }.ignoresSafeArea()
    }
}

// MARK: - Library and statistics
@main struct NaifuReaderApp: App {
    @StateObject private var store = LibraryStore()
    var body: some Scene {
        WindowGroup {
            HomeView().environmentObject(store).tint(store.prefs.palette.1)
                .preferredColorScheme(store.prefs.theme == "纯黑夜间" ? .dark : .light)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--naifu-smoke-test") {
                        await store.runImportSmokeTest()
                    }
                    #endif
                }
        }
    }
}

#if DEBUG
extension LibraryStore {
    @MainActor func runImportSmokeTest() async {
        let documents = root.deletingLastPathComponent()
        let file = documents.appendingPathComponent("NaifuImportSmoke.epub")
        let receipt = documents.appendingPathComponent("naifu-smoke-result.json")
        var result:[String:String] = [:]
        if let book = await importBook(file) {
            let content=chapters(book)
            if book.title=="奈芙导入测试" && content.count==2 &&
                content.first?.text.contains("第一章测试正文") == true {
                update(book.id){ $0.position=1; $0.layout=BookLayout(Preferences()) }
                let reopened=LibraryStore()
                if reopened.book(book.id)?.position==1 && reopened.book(book.id)?.layout != nil &&
                    reopened.chapters(book).count==2 {
                    result=["status":"passed","detail":"EPUB解析、书架持久化、章节与阅读位置保存"]
                } else { result=["status":"failed","detail":"书架或阅读位置持久化失败"] }
            } else { result=["status":"failed","detail":"书名、章节数或正文和预期不符"] }
        } else { result=["status":"failed","detail":error ?? "import failed"] }
        if let data=try? JSONSerialization.data(withJSONObject:result){try? data.write(to:receipt,options:.atomic)}
    }
}
#endif
enum HomeTab: String, CaseIterable {
    case books = "书架", sources = "找书", stats = "统计", style = "主题", settings = "设置"
    var icon: String { switch self { case .books: return "books.vertical"; case .sources: return "globe.asia.australia"; case .stats: return "chart.bar.xaxis"; case .style: return "paintpalette"; case .settings: return "gearshape" } }
}
// Use a native document picker in copy mode, so file-provider access
// is completed before ebook parsing starts.
struct BookDocumentPicker: UIViewControllerRepresentable {
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let supportedTypes = BookParser.supported.compactMap { UTType(filenameExtension: $0) }
        // .data lets file providers expose EPUB even when they label it as a generic ZIP/data file.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: supportedTypes + [.data], asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void
        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var tab: HomeTab = .books
    @State private var importer = false
    @State private var pickerAllowsMultiple = false
    @State private var pendingImportURLs: [URL] = []
    @State private var pendingImportErrors: [String] = []
    @State private var importStatus = ""
    @State private var importResult = ""
    @AppStorage("naifu.shelfList") private var listStyle = false
    @State private var importing = false
    @State private var selected: Book?
    @State private var detail: Book?
    @State private var query = ""
    @State private var category = "全部"
    @State private var sort = "最近阅读"
    @State private var pendingDelete: Book?
    var visible: [Book] {
        var b = store.books.filter { (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.author.localizedCaseInsensitiveContains(query)) && (category == "全部" || $0.category == category) }
        if sort == "书名" { b.sort {$0.title.localizedStandardCompare($1.title) == .orderedAscending} }
        else { b.sort {$0.lastOpened > $1.lastOpened} }
        return b
    }
    var body: some View {
        ZStack {
            nativeTabs
            if importing {
                ZStack {
                    Color.black.opacity(0.12).ignoresSafeArea()
                    VStack(spacing:14) {
                        ProgressView().controlSize(.large)
                        Text(importStatus).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                    }.padding(24).frame(maxWidth:280).readerGlass()
                }.accessibilityAddTraits(.isModal)
            }
        }
        .sheet(isPresented:$importer, onDismiss: {
            let urls = pendingImportURLs
            let errors = pendingImportErrors
            pendingImportURLs = []
            pendingImportErrors = []
            if urls.isEmpty {
                if !errors.isEmpty { store.error = errors.joined(separator:"\n") }
            } else {
                startImport(urls, staged:true, initialErrors:errors)
            }
        }) {
            BookDocumentPicker(allowsMultipleSelection:pickerAllowsMultiple, onPick:{ urls in
                // Copy while the provider grant is still active, before the picker is dismissed.
                pendingImportURLs = []
                pendingImportErrors = []
                for url in urls {
                    do { pendingImportURLs.append(try LibraryStore.stagePickedBook(url)) }
                    catch { pendingImportErrors.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
                }
                importer = false
            }, onCancel:{
                pendingImportURLs = []
                pendingImportErrors = []
                importer = false
            })
        }
        .fullScreenCover(item:$selected) { book in ReaderScreen(book:book).environmentObject(store) }
        .sheet(item:$detail) { book in BookDetail(id:book.id).environmentObject(store) }
        .alert("无法完成操作",isPresented:Binding(get:{store.error != nil},set:{if !$0 {store.error = nil}})) { Button("好"){store.error = nil} } message: {Text(store.error ?? "")}
        .confirmationDialog("删除这本书及其本地阅读记录？",isPresented:Binding(get:{pendingDelete != nil},set:{if !$0 {pendingDelete = nil}}),titleVisibility:.visible) {
            Button("删除",role:.destructive) { if let b = pendingDelete { store.remove(b) }; pendingDelete = nil }
            Button("取消",role:.cancel) {pendingDelete = nil}
        }
    }
    private var nativeTabs: some View {
        TabView(selection:$tab) {
            page(.books) { adaptiveShelf }
                .tabItem { Label(HomeTab.books.rawValue,systemImage:HomeTab.books.icon) }.tag(HomeTab.books)
            page(.sources) { SourcesView(root:store.root) { book in selected=book } }
                .tabItem { Label(HomeTab.sources.rawValue,systemImage:HomeTab.sources.icon) }.tag(HomeTab.sources)
            page(.stats) { StatisticsView() }
                .tabItem { Label(HomeTab.stats.rawValue,systemImage:HomeTab.stats.icon) }.tag(HomeTab.stats)
            page(.style) { ThemeView() }
                .tabItem { Label(HomeTab.style.rawValue,systemImage:HomeTab.style.icon) }.tag(HomeTab.style)
            page(.settings) { SettingsView() }
                .tabItem { Label(HomeTab.settings.rawValue,systemImage:HomeTab.settings.icon) }.tag(HomeTab.settings)
        }
    }
    private func page<Content:View>(_ kind:HomeTab, @ViewBuilder content: ()->Content) -> some View {
        NavigationStack {
            ZStack { Backdrop(); content() }
                .navigationTitle(kind.rawValue)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if kind == .books {
                        ToolbarItem(placement:.topBarTrailing) {
                            Menu {
                                Button { openBookPicker() } label:{ Label("导入一本书",systemImage:"doc") }
                                Button { openBookPicker(multiple:true) } label:{ Label("批量导入",systemImage:"doc.on.doc") }
                                Button { importFromDocuments() } label:{ Label("从应用文件夹导入",systemImage:"folder") }
                            } label:{ Image(systemName:"plus").font(.body.weight(.semibold)) }
                                .disabled(importing).accessibilityLabel("导入书籍")
                        }
                        if !store.books.isEmpty {
                            ToolbarItem(placement:.topBarLeading) {
                                Button { listStyle.toggle() } label:{ Image(systemName:listStyle ? "square.grid.2x2" : "list.bullet") }
                                    .accessibilityLabel(listStyle ? "网格视图" : "列表视图")
                            }
                        }
                    }
                }
        }
    }
    private func openBookPicker(multiple: Bool = false) {
        guard !importing else { return }
        pendingImportURLs = []
        pickerAllowsMultiple = multiple
        importer = true
    }
    private func startImport(_ urls: [URL], staged: Bool = false, initialErrors:[String] = []) {
        guard !urls.isEmpty, !importing else { return }
        importing = true
        importResult = ""
        importStatus = "正在准备导入…"
        Task { @MainActor in
            var errors = initialErrors
            var count = 0
            defer {
                importing = false
                importResult = count > 0 ? "成功导入 \(count) 本书" : ""
                if !errors.isEmpty { store.error = errors.joined(separator:"\n") }
            }
            for (index,url) in urls.enumerated() {
                importStatus = "正在导入 \(index+1)/\(urls.count)\n\(url.lastPathComponent)"
                if await store.importBook(url) != nil { count += 1 }
                else if let error = store.error { errors.append(error); store.error = nil }
                if staged { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) }
            }
        }
    }
    private func importFromDocuments() {
        do {
            let documents = store.root.deletingLastPathComponent()
            let files = try FileManager.default.contentsOfDirectory(at:documents, includingPropertiesForKeys:[.isRegularFileKey], options:[.skipsHiddenFiles])
            let books = files.filter { url in
                BookParser.supported.contains(url.pathExtension.lowercased()) &&
                (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true
            }
            guard !books.isEmpty else {
                store.error = "请在「文件」App 的「我的 iPad」中找到阅读器文件夹，把 EPUB 等书籍复制到文件夹最外层，再点击此按钮。"
                return
            }
            startImport(books)
        } catch { store.error = error.localizedDescription }
    }
    var adaptiveShelf: some View {
        shelf
    }
    var shelf: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                if !importResult.isEmpty {
                    Label(importResult,systemImage:"checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.vertical,8)
                }
                if store.books.isEmpty {
                    ContentUnavailableView {
                        Label("书架为空",systemImage:"books.vertical")
                    } description: {
                        Text("导入一本本地电子书，即可开始阅读。")
                    } actions: {
                        Button { openBookPicker() } label: { Label("导入书籍",systemImage:"plus") }
                            .buttonStyle(.borderedProminent).disabled(importing)
                        Button("从应用文件夹导入") { importFromDocuments() }.font(.subheadline)
                    }
                    .frame(minHeight:320)
                } else {
                    if query.isEmpty, category == "全部",
                       let recent = store.books.filter({$0.reading > 0 || $0.position > 0 || $0.pageOffset > 0}).max(by:{$0.lastOpened < $1.lastOpened}) {
                        VStack(alignment:.leading,spacing:12) {
                            Text("继续阅读").font(.headline)
                            Button { selected=recent } label:{
                                HStack(spacing:16) {
                                    Cover(book:recent).frame(width:70)
                                    VStack(alignment:.leading,spacing:8) {
                                        Text(recent.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                                        if !recent.author.isEmpty { Text(recent.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                                        ProgressView(value:Double(recent.position),total:Double(max(1,recent.count)))
                                        Text("第 \(recent.position+1) / \(recent.count) 章").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength:4)
                                    Image(systemName:"arrow.right.circle.fill").font(.title2)
                                }.padding(16).glassCard()
                            }.buttonStyle(.plain)
                        }
                    }
                    HStack(spacing:8) {
                        Text(category == "全部" ? "全部藏书" : category).font(.title3.weight(.semibold))
                        Text("\(visible.count) 本").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength:0)
                        Menu {
                            Button("最近阅读"){sort = "最近阅读"}
                            Button("书名"){sort = "书名"}
                        } label:{ Image(systemName:"arrow.up.arrow.down").frame(width:44,height:44) }
                            .accessibilityLabel("排序")
                        Menu {
                            ForEach(["全部"] + Array(Set(store.books.map(\.category))).sorted(),id:\.self) { value in
                                Button(value){category = value}
                            }
                        } label:{Image(systemName:"line.3.horizontal.decrease.circle").frame(width:44,height:44)}
                            .accessibilityLabel("分类筛选")
                    }
                    HStack(spacing:10) {
                        Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索书名或作者",text:$query)
                        if !query.isEmpty { Button {query = ""} label:{Image(systemName:"xmark.circle.fill")}.accessibilityLabel("清除搜索") }
                    }.padding(12).background(.thinMaterial,in:Capsule())
                    if visible.isEmpty {
                        ContentUnavailableView("没有匹配的书籍",systemImage:"magnifyingglass",description:Text("尝试其他关键词或分类。"))
                    } else if listStyle {
                        LazyVStack(spacing:12) {
                            ForEach(visible) { book in
                                HStack(spacing:14) {
                                    Button {selected=book} label:{Cover(book:book).frame(width:52)}.buttonStyle(.plain)
                                    Button {selected=book} label:{
                                        VStack(alignment:.leading,spacing:5) {
                                            Text(book.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                                            Text(book.author.isEmpty ? book.format.uppercased() : book.author).font(.caption).foregroundStyle(.secondary)
                                            Text("第 \(book.position+1) / \(book.count) 章").font(.caption2).foregroundStyle(.secondary)
                                        }.frame(maxWidth:.infinity,alignment:.leading)
                                    }.buttonStyle(.plain)
                                    Button {detail=book} label:{Image(systemName:"ellipsis").frame(width:44,height:44)}.accessibilityLabel("书籍详情")
                                }.padding(.vertical,6)
                            }
                        }
                    } else {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:115,maximum:174),spacing:18)],alignment:.leading,spacing:24) {
                            ForEach(visible) { book in
                                VStack(alignment:.leading,spacing:7) {
                                    Button {selected=book} label:{Cover(book:book)}.buttonStyle(.plain)
                                    HStack(alignment:.top,spacing:4) {
                                        Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                                        Button {detail=book} label:{Image(systemName:"ellipsis").frame(minWidth:28,minHeight:28)}.accessibilityLabel("书籍详情")
                                    }
                                    Text(book.author.isEmpty ? book.format.uppercased() : book.author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    ProgressView(value:Double(book.position),total:Double(max(1,book.count)))
                                    Text("第 \(book.position+1)/\(book.count) 章").font(.caption2).foregroundStyle(.secondary)
                                }.contextMenu {
                                    Button("书籍详情",systemImage:"info.circle"){detail=book}
                                    Button(role:.destructive){pendingDelete=book}label:{Label("删除",systemImage:"trash")}
                                }
                            }
                        }
                    }
                }
            }.padding(.horizontal,20).padding(.vertical,16).frame(maxWidth:1160)
        }
    }
}

struct BookDetail: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    let id: UUID
    @State private var title = ""
    @State private var category = ""
    @State private var author = ""
    @State private var photo: PhotosPickerItem?
    @State private var file = false
    var body: some View {
        NavigationStack {
            Form {
                if let b = store.book(id) {
                    Section { HStack { Cover(book:b).frame(width:105); VStack(alignment:.leading,spacing:8) { Text(b.title).font(.headline); Text(b.format.uppercased()); Text("阅读 "+duration(b.reading)); Text("听书 "+duration(b.listening)) }.font(.subheadline) } }
                    Section("书籍资料") { TextField("书名",text:$title); TextField("作者",text:$author); TextField("分类",text:$category) }
                    Section("更换封面") { PhotosPicker("从相册选择",selection:$photo,matching:.images); Button("从文件选择"){file = true}; Button("恢复默认生成封面",role:.destructive){store.update(id){$0.cover = nil}} }
                }
            }.navigationTitle("书籍详情").toolbar { ToolbarItem(placement:.confirmationAction) { Button("保存"){store.update(id){$0.title = title.isEmpty ? $0.title : title; $0.author = author; $0.category = category.isEmpty ? "未分类" : category}; dismiss()} } }
            .onAppear {if let b = store.book(id){title=b.title; author=b.author; category=b.category}}
            .onChange(of:photo) { _ in Task { if let data = try? await photo?.loadTransferable(type:Data.self) { setCover(data) } } }
            .fileImporter(isPresented:$file,allowedContentTypes:[.image]) { result in if case .success(let url) = result { let a = url.startAccessingSecurityScopedResource(); defer {if a {url.stopAccessingSecurityScopedResource()}}; if let d = try? Data(contentsOf:url){setCover(d)} } }
        }
    }
    func setCover(_ data:Data) { do {let name = try store.copyImage(data); store.update(id){$0.cover=name}} catch {store.error=error.localizedDescription} }
}
struct StatisticsView: View {
    @EnvironmentObject var store:LibraryStore
    @State private var period = 7
    var recent: [ReadingDay] {
        (0..<period).reversed().map { offset in
            let date = Calendar.current.date(byAdding:.day,value:-offset,to:Date()) ?? Date()
            let key = dayKey(date); return store.days.first(where:{$0.id == key}) ?? ReadingDay(id:key)
        }
    }
    var streak: Int {
        var count=0
        for i in 0..<3660 {
            let key=dayKey(Calendar.current.date(byAdding:.day,value:-i,to:Date()) ?? Date())
            if store.days.contains(where:{$0.id == key && $0.reading+$0.listening>0}) {count+=1}
            else if i > 0 {break}
        }
        return count
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                HStack(spacing:12) {
                    metric("累计阅读",duration(store.days.reduce(0){$0+$1.reading}),"book")
                    metric("累计听书",duration(store.days.reduce(0){$0+$1.listening}),"headphones")
                }
                HStack(spacing:12) {metric("今日阅读",duration(store.days.first(where:{$0.id==dayKey()})?.reading ?? 0),"sun.max"); metric("连续阅读","\(streak) 天","flame")}
                VStack(alignment:.leading,spacing:15) {
                    HStack {Text("阅读趋势").font(.headline); Spacer(); Picker("周期",selection:$period){Text("7天").tag(7);Text("30天").tag(30)}.pickerStyle(.segmented).frame(width:140)}
                    Text(duration(recent.reduce(0){$0+$1.reading+$1.listening})+" · 阅读与听书").font(.caption).foregroundStyle(.secondary)
                    let maxTime = max(1,recent.map{$0.reading+$0.listening}.max() ?? 1)
                    HStack(alignment:.bottom,spacing:period==7 ? 10:3) {
                        ForEach(recent) { day in
                            VStack(spacing:4) {
                                Spacer(minLength:0)
                                VStack(spacing:0) {
                                    Rectangle().fill(store.prefs.palette.1.opacity(0.40)).frame(height:CGFloat(day.listening/maxTime)*105)
                                    Rectangle().fill(store.prefs.palette.1).frame(height:CGFloat(day.reading/maxTime)*105)
                                }.background(.secondary.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius:4)).frame(minHeight:2)
                                if period==7 {Text(String(day.id.suffix(5))).font(.system(size:10)).lineLimit(1)}
                            }.accessibilityLabel("\(day.id) \(duration(day.reading+day.listening))")
                        }
                    }.frame(height:135)
                    HStack {Label("阅读",systemImage:"square.fill").foregroundStyle(store.prefs.palette.1);Label("听书",systemImage:"square.fill").foregroundStyle(store.prefs.palette.1.opacity(0.50))}.font(.caption)
                }.padding(20).glassCard()
                ReadingCalendar().environmentObject(store)
                Text("每本书的时间").font(.title2.bold())
                ForEach(store.books.sorted(by:{$0.reading+$0.listening > $1.reading+$1.listening})) { b in
                    HStack(spacing:13) {Cover(book:b).frame(width:45); VStack(alignment:.leading){Text(b.title).font(.headline).lineLimit(2);Text("阅读 \(duration(b.reading)) · 听书 \(duration(b.listening))").font(.caption).foregroundStyle(.secondary)};Spacer()}.padding(14).glassCard()
                }
            }.padding(24).frame(maxWidth:900)
        }
    }
    func metric(_ name:String,_ value:String,_ icon:String)->some View {
        VStack(alignment:.leading,spacing:10){Image(systemName:icon).foregroundStyle(store.prefs.palette.1);Text(name).font(.caption).foregroundStyle(.secondary);Text(value).font(.title3.bold()).minimumScaleFactor(0.65).lineLimit(1)}.frame(maxWidth:.infinity,alignment:.leading).padding(18).glassCard()
    }
}

// MARK: - Personalization
struct ThemeView: View {
    @EnvironmentObject var store:LibraryStore
    @State private var photo: PhotosPickerItem?
    @State private var file = false
    @State private var fontFile = false
    @State private var newName = ""
    let names = ["梦幻紫","奶油粉","复古纸张","护眼绿","纯黑夜间"]
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Text("阅读主题").font(.title2.bold())
                LazyVGrid(columns:[GridItem(.adaptive(minimum:130),spacing:12)],spacing:12) {
                    ForEach(names,id:\.self){name in
                        Button {store.prefs.theme=name;store.prefs.textHex=nil;store.prefs.accentHex=nil;store.prefs.paperHex=nil;store.save()} label:{
                            let p = palette(name)
                            VStack(alignment:.leading,spacing:10){Text("奈芙").font(.system(size:27,design:.serif));Text("愿每一页都有好心情。").font(.caption).lineLimit(2);HStack{Text(name).font(.caption.bold());Spacer();if store.prefs.theme==name{Image(systemName:"checkmark.circle.fill")}}}
                                .foregroundStyle(p.2).padding(14).frame(maxWidth:.infinity,alignment:.leading).background(p.0,in:RoundedRectangle(cornerRadius:18)).overlay(RoundedRectangle(cornerRadius:18).stroke(p.1.opacity(0.5)))
                        }.buttonStyle(.plain)
                    }
                }
                VStack(alignment:.leading,spacing:14) {
                    Text("自定义背景").font(.headline)
                    if let image=store.image(store.prefs.background) { Image(uiImage:image).resizable().scaledToFill().frame(height:145).frame(maxWidth:.infinity).clipped().clipShape(RoundedRectangle(cornerRadius:14)) }
                    HStack {PhotosPicker(selection:$photo,matching:.images){Label("相册",systemImage:"photo")};Spacer();Button("文件"){file=true};Spacer();Button("移除"){store.prefs.background=nil;store.save()}}
                    slider("透明度",value:$store.prefs.opacity,range:0...1)
                    slider("模糊",value:$store.prefs.blur,range:0...30)
                    slider("亮度",value:$store.prefs.brightness,range:-0.5...0.5)
                }.padding(18).glassCard()
                VStack(alignment:.leading,spacing:14) {
                    HStack{Text("字体库").font(.headline);Spacer();Button("导入字体",systemImage:"plus"){fontFile=true}}
                    Picker("当前字体",selection:$store.prefs.font) { Text("系统字体").tag(""); ForEach(store.fonts){f in Text(f.name).font(.custom(f.name,size:16)).tag(f.name)} }
                    Text("支持 TTF、OTF 文件；字体保存在本机。").font(.caption).foregroundStyle(.secondary)
                    Text("山水总相逢，来日皆可期。").font(store.prefs.font.isEmpty ? .system(size:24) : .custom(store.prefs.font,size:24))
                }.padding(18).glassCard()
                VStack(alignment:.leading,spacing:12) {
                    Text("自定义文字颜色").font(.headline)
                    ColorPicker("文字颜色",selection:Binding(get:{store.prefs.ink},set:{c in
                        let ui=UIColor(c);var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=0
                        if ui.getRed(&r,green:&g,blue:&b,alpha:&a){store.prefs.textHex=String(format:"%02X%02X%02X",Int(r*255),Int(g*255),Int(b*255));store.save()}
                    }),supportsOpacity:false)
                    Button("使用主题默认文字颜色"){store.prefs.textHex=nil;store.save()}
                    ColorPicker("主题强调色",selection:Binding(get:{store.prefs.palette.1},set:{c in store.prefs.accentHex=colorHex(c);store.save()}),supportsOpacity:false)
                    ColorPicker("阅读底色",selection:Binding(get:{store.prefs.palette.0},set:{c in store.prefs.paperHex=colorHex(c);store.save()}),supportsOpacity:false)
                    Button("恢复主题默认配色"){store.prefs.accentHex=nil;store.prefs.paperHex=nil;store.prefs.textHex=nil;store.save()}
                    Divider()
                    Text("我的主题").font(.headline)
                    HStack{TextField("输入主题名",text:$newName);Button("保存"){if !newName.trimmingCharacters(in:.whitespaces).isEmpty{store.themes.append(SavedTheme(name:newName,preferences:store.prefs));newName="";store.save()}}}
                    ForEach(store.themes){t in HStack{Button(t.name){store.prefs=t.preferences;store.save()};Spacer();Button(role:.destructive){store.themes.removeAll{$0.id==t.id};store.save()}label:{Image(systemName:"trash")}}}
                }.padding(18).glassCard()
            }.padding(24).frame(maxWidth:800)
        }
        .onChange(of:photo){_ in Task{if let data=try? await photo?.loadTransferable(type:Data.self){background(data)}}}
        .fileImporter(isPresented:$file,allowedContentTypes:[.image]){result in if case .success(let url)=result{let access=url.startAccessingSecurityScopedResource();defer{if access{url.stopAccessingSecurityScopedResource()}};if let d=try? Data(contentsOf:url){background(d)}}}
        .fileImporter(isPresented:$fontFile,allowedContentTypes:[UTType(filenameExtension:"ttf") ?? .data,UTType(filenameExtension:"otf") ?? .data]) {result in if case .success(let url)=result {do{try store.addFont(url)}catch{store.error=error.localizedDescription}}}
        .onChange(of:store.prefs.font){_ in store.save()}
    }
    func colorHex(_ c:Color)->String? {
        let ui=UIColor(c);var r:CGFloat=0,g:CGFloat=0,b:CGFloat=0,a:CGFloat=0
        guard ui.getRed(&r,green:&g,blue:&b,alpha:&a) else{return nil}
        return String(format:"%02X%02X%02X",Int(r*255),Int(g*255),Int(b*255))
    }
    func palette(_ name:String)->(Color,Color,Color){var p=Preferences();p.theme=name;return p.palette}
    func background(_ data:Data){do{store.prefs.background=try store.copyImage(data);store.save()}catch{store.error=error.localizedDescription}}
    func slider(_ label:String,value:Binding<Double>,range:ClosedRange<Double>)->some View{
        VStack(alignment:.leading){HStack{Text(label);Spacer();Text(String(format:"%.2f",value.wrappedValue)).font(.caption.monospacedDigit())};Slider(value:value,in:range,onEditingChanged:{editing in if !editing{store.save()}})}
    }
}
struct LayoutControls: View {
    @EnvironmentObject var store:LibraryStore
    @Binding var layout: BookLayout
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("字号").font(.subheadline.weight(.medium))
                Spacer()
                Button {layout.size=max(14,layout.size-1)} label:{Image(systemName:"textformat.size.smaller")}
                Text("\(Int(layout.size))").font(.body.monospacedDigit()).frame(minWidth:30)
                Button {layout.size=min(38,layout.size+1)} label:{Image(systemName:"textformat.size.larger")}
            }
            Picker("字体",selection:Binding(get:{layout.font ?? store.prefs.font},set:{layout.font=$0})) {
                Text("系统字体").tag("")
                ForEach(store.fonts){f in Text(f.name).font(.custom(f.name,size:16)).tag(f.name)}
            }.font(.subheadline)
            control("字间距",$layout.letter,0...5)
            control("行间距",$layout.line,0...22)
            control("段落间距",$layout.paragraph,0...32)
            control("页边距",$layout.margin,12...65)
            Toggle("智能排版",isOn:$layout.smart).font(.subheadline)
            Toggle("段首缩进",isOn:$layout.indentation).font(.subheadline)
            Picker("翻页方式",selection:$layout.paging){Text("左右滑动").tag("左右滑动");Text("上下滚动").tag("上下滚动");Text("仿真翻页").tag("仿真翻页")}
                .font(.subheadline)
            Button("恢复默认排版"){layout=BookLayout(Preferences())}.font(.subheadline)
        }.buttonStyle(.bordered)
    }
    func control(_ name:String,_ value:Binding<Double>,_ range:ClosedRange<Double>)->some View {
        HStack(spacing:12) {
            Text(name).font(.caption).frame(width:66,alignment:.leading)
            Slider(value:value,in:range,step:1)
            Text("\(Int(value.wrappedValue))").font(.caption.monospacedDigit()).frame(width:25,alignment:.trailing)
        }
    }
}
struct VoiceControls: View {
    @EnvironmentObject var store:LibraryStore
    var voices:[AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().sorted { a,b in
            let az=a.language.hasPrefix("zh"),bz=b.language.hasPrefix("zh")
            return az != bz ? az : a.name < b.name
        }
    }
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            Picker("系统朗读音色",selection:$store.prefs.voice){Text("系统普通话").tag("");ForEach(voices,id:\.identifier){v in Text("\(v.name) · \(v.language)").tag(v.identifier)}}
            Text("可在系统设置的辅助功能中下载更多声音。只有设备已有音色可离线朗读。").font(.caption).foregroundStyle(.secondary)
            Text("语速");Slider(value:$store.prefs.rate,in:0.15...0.65)
            Text("音调");Slider(value:$store.prefs.pitch,in:0.5...2)
            Text("音量");Slider(value:$store.prefs.volume,in:0...1)
        }.onDisappear{store.save()}
    }
}
struct SettingsView: View {
    @EnvironmentObject var store:LibraryStore
    private func metadata(_ key:String) -> String? {
        guard let text=Bundle.main.object(forInfoDictionaryKey:key) as? String,
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return nil}
        return text
    }
    var body:some View {
        Form {
            Section("应用") {
               LabeledContent("书籍存储", value: "本机")
                LabeledContent("版本",value: Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "2.5")
            }
            Section("离线听书默认设置") { VoiceControls() }
            Section("关于奈芙") {
                Text("奈芙阅读器").font(.headline)
                if let author=metadata("NaifuAuthor"){LabeledContent("作者",value: author)}
                if let email=metadata("NaifuAuthorEmail"),let url=URL(string:"mailto:"+email){Link(email,destination:url)}
                if let repo=metadata("NaifuRepository"),let url=URL(string:repo),url.scheme=="https"{Link("GitHub 项目",destination:url)}
                Text("仅供个人学习与使用。未经作者授权，不得倒卖本应用的自有部分。").font(.footnote).foregroundStyle(.secondary)
                NavigationLink("开源许可") {
                    List {
                        Link("ZIPFoundation · MIT",destination:URL(string:"https://github.com/weichsel/ZIPFoundation")!)
                        Link("SwiftSoup · MIT",destination:URL(string:"https://github.com/scinfu/SwiftSoup")!)
                    }.navigationTitle("开源许可")
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Reading text and pagination
func formattedText(_ text:String,_ p:Preferences)->NSAttributedString{
    var s=text
    if p.smart {
        s=BookParser.replace(s,"(?m)^[ \\t\\u3000]+","")
        s=BookParser.replace(s,"\\n[ \\t]*\\n(?:[ \\t]*\\n)+","\n\n")
        s=BookParser.replace(s,"[ \\t]{2,}"," ")
    }
    let style=NSMutableParagraphStyle();style.lineSpacing=CGFloat(p.line);style.paragraphSpacing=CGFloat(p.paragraph);style.firstLineHeadIndent=p.indentation ? CGFloat(p.size*2) : 0
    style.alignment = .natural
    return NSAttributedString(string:s,attributes:[.font:p.uiFont,.foregroundColor:UIColor(p.ink),.paragraphStyle:style,.kern:CGFloat(p.letter)])
}
func paginate(_ text:NSAttributedString,_ size:CGSize)->[NSAttributedString]{
    guard text.length>0,size.width>30,size.height>60 else{return [text]}
    let storage=NSTextStorage(attributedString:text);let manager=NSLayoutManager();storage.addLayoutManager(manager)
    var pages:[NSAttributedString]=[];var end=0
    while end<text.length {
        let container=NSTextContainer(size:size);container.lineFragmentPadding=0;manager.addTextContainer(container)
        let glyphs=manager.glyphRange(for:container);let range=manager.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
        if range.length==0 || NSMaxRange(range)<=end {break}
        pages.append(text.attributedSubstring(from:range));end=NSMaxRange(range)
    }
    if end<text.length {pages.append(text.attributedSubstring(from:NSRange(location:end,length:text.length-end)))}
    return pages.isEmpty ? [text] : pages
}
final class SelectableTextView:UITextView {
    var onSelection:((String)->Void)?
}
struct ReaderText:UIViewRepresentable{
    let text:NSAttributedString
    let scroll:Bool
    let onSelection:(String)->Void
    func makeCoordinator()->Coordinator{Coordinator()}
    func makeUIView(context:Context)->SelectableTextView{
        let tv=SelectableTextView();tv.isEditable=false;tv.isSelectable=true;tv.backgroundColor = .clear;tv.textContainerInset = .zero;tv.textContainer.lineFragmentPadding=0;tv.isScrollEnabled=scroll;tv.delegate=context.coordinator;tv.onSelection=onSelection;return tv
    }
    func updateUIView(_ uiView:SelectableTextView,context:Context){uiView.onSelection=onSelection;uiView.isScrollEnabled=scroll;if uiView.attributedText != text {let same=uiView.attributedText?.string == text.string;let offset=uiView.contentOffset;uiView.attributedText=text;uiView.setContentOffset(same ? offset : .zero,animated:false)}}
    final class Coordinator:NSObject,UITextViewDelegate{
        func textViewDidChangeSelection(_ textView:UITextView){
            guard let tv=textView as? SelectableTextView,tv.selectedRange.length>0,NSMaxRange(tv.selectedRange)<=tv.attributedText.length else{return}
            tv.onSelection?(tv.attributedText.attributedSubstring(from:tv.selectedRange).string)
        }
    }
}
struct CurlPages:UIViewControllerRepresentable{
    let pages:[NSAttributedString]
    @Binding var page:Int
    let onSelection:(String)->Void
    func makeCoordinator()->Coordinator{Coordinator(self)}
    func makeUIViewController(context:Context)->UIPageViewController{
        let vc=UIPageViewController(transitionStyle:.pageCurl,navigationOrientation:.horizontal,options:nil)
        vc.dataSource=context.coordinator;vc.delegate=context.coordinator;vc.isDoubleSided=false
        vc.view.backgroundColor = .clear
        if let initial=context.coordinator.controller(page){vc.setViewControllers([initial],direction:.forward,animated:false)}
        return vc
    }
    func updateUIViewController(_ vc:UIPageViewController,context:Context){
        let old=context.coordinator.parent.pages;context.coordinator.parent=self
        let current=vc.viewControllers?.first as? PageHost
        if current?.index != page || current == nil {
            if let target=context.coordinator.controller(page){vc.setViewControllers([target],direction:.forward,animated:false)}
        } else if old != pages,let current,pages.indices.contains(page) {
            current.rootView=ReaderText(text:pages[page],scroll:false,onSelection:onSelection)
        }
    }
    final class PageHost:UIHostingController<ReaderText>{let index:Int;init(index:Int,root:ReaderText){self.index=index;super.init(rootView:root);view.backgroundColor = .clear};@MainActor required dynamic init?(coder:NSCoder){fatalError("init(coder:)")}}
    @MainActor final class Coordinator:NSObject,UIPageViewControllerDataSource,UIPageViewControllerDelegate{
        var parent:CurlPages
        init(_ parent:CurlPages){self.parent=parent}
        func controller(_ index:Int)->PageHost?{guard parent.pages.indices.contains(index) else{return nil};return PageHost(index:index,root:ReaderText(text:parent.pages[index],scroll:false,onSelection:parent.onSelection))}
        func pageViewController(_ pageViewController:UIPageViewController,viewControllerBefore viewController:UIViewController)->UIViewController?{guard let host=viewController as? PageHost else{return nil};return controller(host.index-1)}
        func pageViewController(_ pageViewController:UIPageViewController,viewControllerAfter viewController:UIViewController)->UIViewController?{guard let host=viewController as? PageHost else{return nil};return controller(host.index+1)}
        func pageViewController(_ pageViewController:UIPageViewController,didFinishAnimating finished:Bool,previousViewControllers:[UIViewController],transitionCompleted completed:Bool){if completed,let host=pageViewController.viewControllers?.first as? PageHost{parent.page=host.index}}
    }
}
struct PDFPageView:UIViewRepresentable{
    let url:URL
    let index:Int
    func makeUIView(context:Context)->PDFView{let v=PDFView();v.autoScales=true;v.displayMode = .singlePage;v.displayDirection = .vertical;v.backgroundColor = .clear;v.document=PDFDocument(url:url);return v}
    func updateUIView(_ v:PDFView,context:Context){if let page=v.document?.page(at:index),v.currentPage != page{v.go(to:page)}}
}
struct DictionaryView:UIViewControllerRepresentable{
    let word:String
    func makeUIViewController(context:Context)->UIReferenceLibraryViewController{UIReferenceLibraryViewController(term:word)}
    func updateUIViewController(_ viewController:UIReferenceLibraryViewController,context:Context){}
}
func pinyin(_ word:String)->String{word.applyingTransform(.mandarinToLatin,reverse:false) ?? word}

// MARK: - System speech
final class SpeechPlayer:NSObject,ObservableObject,AVSpeechSynthesizerDelegate{
    private let synth=AVSpeechSynthesizer()
    @Published var playing=false
    @Published var range:NSRange?
    private var token:AVSpeechUtterance?
    private var speechTick:Date?
    var onTime:((Double)->Void)?
    var finished:(()->Void)?
    override init(){super.init();synth.delegate=self}
    func play(_ text:String,prefs:Preferences){
        stop()
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return}
        do{try AVAudioSession.sharedInstance().setCategory(.playback,mode:.spokenAudio);try AVAudioSession.sharedInstance().setActive(true)}catch{}
        let u=AVSpeechUtterance(string:text);u.voice=AVSpeechSynthesisVoice(identifier:prefs.voice) ?? AVSpeechSynthesisVoice(language:"zh-CN")
        u.rate=Float(prefs.rate);u.pitchMultiplier=Float(prefs.pitch);u.volume=Float(prefs.volume)
        token=u;playing=true;synth.speak(u)
    }
    func flushTime(_ now:Date=Date()){if let start=speechTick{let amount=now.timeIntervalSince(start);if amount>0{onTime?(min(amount,3600))};speechTick=now}}
    func stop(){flushTime();speechTick=nil;token=nil;synth.stopSpeaking(at:.immediate);playing=false;range=nil}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didStart utterance:AVSpeechUtterance){DispatchQueue.main.async{if self.token===utterance{self.speechTick=Date()}}}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,willSpeakRangeOfSpeechString characterRange:NSRange,utterance:AVSpeechUtterance){DispatchQueue.main.async{if self.token === utterance{self.range=characterRange}}}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didFinish utterance:AVSpeechUtterance){DispatchQueue.main.async{guard self.token === utterance else{return};self.flushTime();self.speechTick=nil;self.token=nil;self.playing=false;self.range=nil;self.finished?()}}
    func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didCancel utterance:AVSpeechUtterance){DispatchQueue.main.async{if self.token === utterance{self.flushTime();self.speechTick=nil;self.playing=false;self.range=nil;self.token=nil}}}
}

// MARK: - Reading workspace
struct ReaderScreen: View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    let book:Book
    @State private var chapters:[Chapter]=[]
    @State private var index=0
    @State private var page=0
    @State private var pages:[NSAttributedString]=[]
    @State private var dimensions=CGSize.zero
    @State private var toolbar=true
    @State private var layoutOpen=false
    @State private var layout=BookLayout(Preferences())
    private var readerPrefs: Preferences {layout.applying(to:store.prefs)}
    @State private var sheet:ReaderSheet?
    @State private var selection=""
    @State private var search=""
    @State private var deadline:Date?
    @State private var lastTick=Date()
    @State private var lastReadSave=Date()
    @State private var ready=false
    @State private var pdfReflow=false
    @State private var pendingPage:Int?
    @StateObject private var speech=SpeechPlayer()
    private let ticker=Timer.publish(every:1,on:.main,in:.common).autoconnect()
    enum ReaderSheet:String,Identifiable{case toc,voice,dictionary,lookup;var id:String{rawValue}}
    var current:Chapter?{chapters.indices.contains(index) ? chapters[index] : nil}
    var isText:Bool{(current?.pdfPage == nil || pdfReflow) && current?.image == nil}
    var pageText:NSAttributedString{pages.indices.contains(page) ? pages[page] : NSAttributedString(string:"")}
    var body:some View{
        ZStack{
            Backdrop(reading:true)
            VStack(spacing:0){
                if toolbar{topBar}
                if layoutOpen {
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:14) {
                            readingContent.frame(minWidth:430)
                            layoutPanel.frame(width:340)
                        }
                        VStack(spacing:8) {
                            readingContent
                            layoutPanel.frame(maxHeight:300)
                        }
                    }.padding(.horizontal,10)
                } else {
                    readingContent
                }
                if toolbar{bottomBar}
                else if !isText{Button("显示工具栏"){toolbar=true}.padding(8)}
            }
        }
        .foregroundStyle(store.prefs.ink)
        .onAppear{
            layout=store.book(book.id)?.layout ?? BookLayout(store.prefs)
            chapters=store.chapters(book);index=min(max(0,book.position),max(0,chapters.count-1));pendingPage=book.pageOffset;ready=true;repaginate()
            store.update(book.id){$0.lastOpened=Date()}
            lastTick=Date();lastReadSave=Date()
            speech.onTime={seconds in store.addTime(book.id,seconds,listening:true)}
            speech.finished={if deadline.map({Date()>=$0}) ?? false{return};if layout.paging=="上下滚动" {if index+1<chapters.count{move(to:index+1,auto:true)}}else if page+1<pages.count || index+1<chapters.count{next(auto:true)}}
        }
        .onDisappear{speech.stop();speech.finished=nil;speech.onTime=nil;savePosition();saveLayout();store.save()}
        .onChange(of:phase){_ in speech.flushTime();lastTick=Date();savePosition();saveLayout();store.save()}
        .onChange(of:page){_ in savePosition()}
        .onChange(of:layout){_ in repaginate(keepPage:true)}
        .onChange(of:store.prefs.font){_ in repaginate(keepPage:true)}
        .onChange(of:pdfReflow){_ in speech.stop();repaginate()}
        .onChange(of:store.prefs.theme){_ in repaginate(keepPage:true)}
        .onChange(of:store.prefs.textHex){_ in repaginate(keepPage:true)}
        .onReceive(ticker){now in
            let elapsed=now.timeIntervalSince(lastTick);lastTick=now
            if let deadline,now>=deadline{speech.stop();self.deadline=nil}
            if elapsed>0 && elapsed<5 && ready && current != nil {
                if speech.playing{speech.flushTime(now)}
                else if phase == .active && sheet == nil && !layoutOpen{store.addTime(book.id,elapsed,listening:false)}
            }
        }
        .alert("阅读提示",isPresented:Binding(get:{store.error != nil},set:{if !$0{store.error=nil}})){Button("好"){store.error=nil}}message:{Text(store.error ?? "")}
        .sheet(item:$sheet){item in
            NavigationStack {
                Group {
                    switch item {
                    case .toc: tocView
                    case .voice: ScrollView{VStack(alignment:.leading,spacing:20){VoiceControls();Text("睡眠定时").font(.headline);HStack{ForEach([15,30,60],id:\.self){n in Button("\(n)分钟"){deadline=Date().addingTimeInterval(Double(n*60))}.buttonStyle(.bordered)}};Button("取消定时"){deadline=nil};if let d=deadline{Text("将在 "+d.formatted(date:.omitted,time:.shortened)+" 停止")};Button(speech.playing ? "停止朗读":"开始朗读"){sheet=nil;if speech.playing{speech.stop()}else{startSpeech()}}.buttonStyle(.borderedProminent)}.padding(24)}
                    case .dictionary: DictionaryView(word:selection)
                    case .lookup: lookupView
                    }
                }.navigationTitle(sheetTitle(item)).navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){sheet=nil}}}
            }.presentationDetents(item == .toc ? [.large]:[.medium,.large])
        }
    }
    private func saveLayout() {
        guard ready,store.book(book.id)?.layout != layout else{return}
        store.update(book.id){$0.layout=layout}
    }
    private var layoutPanel: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("阅读排版").font(.headline)
                Spacer()
                Button { withAnimation(.easeInOut(duration:0.2)){layoutOpen=false};saveLayout() } label:{Image(systemName:"xmark.circle.fill").font(.title3)}
                    .accessibilityLabel("完成排版")
            }
            ScrollView {
                LayoutControls(layout:$layout)
                if current?.pdfPage != nil {Toggle("PDF 文字重排",isOn:$pdfReflow).disabled(current?.text.isEmpty != false && !pdfReflow)}
                HStack{Image(systemName:"sun.min");Slider(value:Binding(get:{Double(UIScreen.main.brightness)},set:{UIScreen.main.brightness=CGFloat($0)}),in:0.05...1);Image(systemName:"sun.max")}
            }
        }.padding(16).foregroundStyle(.primary).readerGlass()
    }
    private var readingContent: some View {
        GeometryReader{g in
                    let margin=CGFloat(layout.margin)
                    let textWidth=min(g.size.width,920)
                    let size=CGSize(width:max(50,textWidth-margin*2),height:max(70,g.size.height-22))
                    Group{
                        if let c=current{
                            if let pdf=c.pdfPage,!pdfReflow{PDFPageView(url:store.folder(book.id).appendingPathComponent(book.original),index:pdf)}
                            else if let image=c.image,let ui=UIImage(contentsOfFile:store.folder(book.id).appendingPathComponent(image).path){
                                ScrollView([.vertical,.horizontal]){Image(uiImage:ui).resizable().scaledToFit().frame(width:g.size.width)}
                            }else{
                                VStack(spacing:4){
                                    if layout.paging=="仿真翻页" && !pages.isEmpty {
                                        CurlPages(pages:displayPages(),page:$page,onSelection:selectWord)
                                    }else{
                                        ReaderText(text:displayPage(),scroll:layout.paging=="上下滚动",onSelection:selectWord)
                                            .id("\(index)-\(page)-\(layout.paging)")
                                            .gesture(DragGesture(minimumDistance:50).onEnded{v in
                                                if layout.paging=="左右滑动" && abs(v.translation.width)>abs(v.translation.height){if v.translation.width<0{next()}else{previous()}}
                                            },including:layout.paging=="左右滑动" ? .all : .none)
                                    }
                                    if !toolbar{Button{withAnimation{toolbar=true}}label:{Image(systemName:"ellipsis.circle").font(.title3)}.opacity(0.65)}
                                }.padding(.horizontal,margin).padding(.top,10).frame(maxWidth:920)
                            }
                        }else if ready{Text("未找到书籍内容，请重新导入。").foregroundStyle(.secondary)}
                        else{ProgressView("正在打开…")}
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    .onAppear{dimensions=size;repaginate(keepPage:true)}
                    .onChange(of:size){newSize in dimensions=newSize;repaginate(keepPage:true)}
                }
    }
    var topBar:some View{
        HStack(spacing:16){
            Button{dismiss()}label:{Image(systemName:"chevron.left").font(.title3.weight(.semibold))}
            VStack(alignment:.leading,spacing:3){Text(book.title).font(.subheadline.bold()).lineLimit(1);Text(current?.title ?? "").font(.caption2).lineLimit(1).foregroundStyle(.secondary)}
            Spacer()
            Button{store.update(book.id){if $0.bookmarks.contains(index){$0.bookmarks.removeAll{$0==index}}else{$0.bookmarks.append(index)}}}label:{Image(systemName:store.book(book.id)?.bookmarks.contains(index)==true ? "bookmark.fill":"bookmark")}
            Button{withAnimation{toolbar=false;layoutOpen=false};saveLayout()}label:{Image(systemName:"arrow.down.right.and.arrow.up.left")}
        }.padding(12).readerGlass().padding(.horizontal,16).padding(.vertical,6)
    }
    var bottomBar:some View{
        VStack(spacing:9){
            HStack{
                Button{previous()}label:{Image(systemName:"chevron.left.circle.fill").font(.title2)}.disabled(index==0 && page==0)
                Spacer()
                Text("\(index+1)/\(max(1,chapters.count))  ·  \(page+1)/\(max(1,pages.count))").font(.caption.monospacedDigit())
                Spacer()
                Button{next()}label:{Image(systemName:"chevron.right.circle.fill").font(.title2)}.disabled(index>=chapters.count-1 && page>=pages.count-1)
            }
            Slider(value:Binding(get:{Double(index)},set:{move(to:Int($0.rounded()))}),in:0...Double(max(1,chapters.count-1)),step:1).disabled(chapters.count<2)
            HStack{
                tool("目录","list.bullet"){sheet = .toc}
                tool(speech.playing ? "停止":"听书",speech.playing ? "stop.circle":"headphones"){if speech.playing{speech.stop()}else{startSpeech()}}
                tool("声音","slider.horizontal.3"){sheet = .voice}
                tool("查字","character.book.closed"){sheet = .lookup}
                tool("排版","textformat.size"){withAnimation(.easeInOut(duration:0.2)){layoutOpen.toggle()};if !layoutOpen{saveLayout()}}
            }
        }.padding(12).readerGlass().padding(.horizontal,16).padding(.bottom,8)
    }
    func tool(_ title:String,_ icon:String,_ action:@escaping()->Void)->some View{
        Button(action:action){VStack(spacing:5){Image(systemName:icon).font(.title3);Text(title).font(.caption2)}.frame(maxWidth:.infinity)}.buttonStyle(.plain)
    }
    var tocView:some View{
        List{
            if let b=store.book(book.id),!b.bookmarks.isEmpty{
                Section("书签"){ForEach(b.bookmarks.filter{chapters.indices.contains($0)},id:\.self){i in Button(chapters[i].title){move(to:i);sheet=nil}}}
            }
            Section("章节目录"){
                ForEach(chapters.indices.filter{search.isEmpty || chapters[$0].title.localizedCaseInsensitiveContains(search)},id:\.self){i in
                    Button{move(to:i);sheet=nil}label:{HStack{Text(chapters[i].title);Spacer();if index==i{Image(systemName:"checkmark.circle.fill")}}}
                }
            }
        }.searchable(text:$search,prompt:"搜索章节")
    }
    var lookupView:some View{
        Form{
            Section("汉字 / 词语"){TextField("输入或长按正文选择文字",text:$selection);if !selection.isEmpty{Text(pinyin(selection)).font(.title2);Button("查询系统词典"){sheet=nil;let term=selection;DispatchQueue.main.asyncAfter(deadline:.now()+0.35){selection=term;sheet = .dictionary}};Button("朗读读音"){speech.play(selection,prefs:store.prefs)}}}
            Section("联网百科"){
                if !selection.isEmpty{
                    if let encoded=selection.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed),let url=URL(string:"https://baike.baidu.com/item/"+encoded){Link("百度百科",destination:url)}
                    if let encoded=selection.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed),let url=URL(string:"https://zh.wikipedia.org/wiki/"+encoded){Link("维基百科",destination:url)}
                }
                Text("百科需联网，词典使用已下载的系统词库。").font(.caption)
            }
        }
    }
    func sheetTitle(_ item:ReaderSheet)->String{switch item{case .toc:return "目录与书签";case .voice:return "听书设置";case .dictionary:return selection;case .lookup:return "查词与拼音"}}
    func selectWord(_ word:String){if word.count<=80{selection=word}}
    func displayPage()->NSAttributedString{highlight(pageText)}
    func displayPages()->[NSAttributedString]{pages.enumerated().map{$0.offset==page ? highlight($0.element):$0.element}}
    func highlight(_ value:NSAttributedString)->NSAttributedString{
        guard speech.playing,let r=speech.range,NSMaxRange(r)<=value.length else{return value}
        let s=NSMutableAttributedString(attributedString:value);s.addAttribute(.backgroundColor,value:UIColor(store.prefs.palette.1.opacity(0.28)),range:r);return s
    }
    func repaginate(keepPage:Bool=false){
        let oldOffset = pages.prefix(max(0,min(page,pages.count))).reduce(0){$0+$1.length}
        guard let c=current else{pages=[];page=0;return}
        let a=formattedText(c.text,readerPrefs)
        pages=layout.paging=="上下滚动" || !isText ? [a] : paginate(a,dimensions)
        if let pending=pendingPage,dimensions.width>30,dimensions.height>60{page=min(pending,max(0,pages.count-1));pendingPage=nil}else if keepPage {
            var offset=oldOffset
            var target=0
            for (i,p) in pages.enumerated() {
                target=i
                if offset < p.length {break}
                offset -= p.length
            }
            page=target
        } else {page=0}
    }
    func savePosition(){guard ready,pendingPage==nil else{return};if let old=store.book(book.id),old.position != index || old.pageOffset != page{store.update(book.id){$0.position=index;$0.pageOffset=page}}}
    func move(to i:Int,auto:Bool=false){guard chapters.indices.contains(i) else{return};let should=auto || speech.playing;speech.stop();index=i;repaginate();savePosition();if should{startSpeech()}}
    func next(auto:Bool=false){
        let should=auto || speech.playing
        if page+1<pages.count{speech.stop();page+=1;if should{startSpeech()}}
        else if index+1<chapters.count{move(to:index+1,auto:should)}
        else{speech.stop()}
    }
    func previous(){
        let should=speech.playing;speech.stop()
        if page>0{page-=1}
        else if index>0{index-=1;repaginate();page=max(0,pages.count-1);savePosition()}
        if should{startSpeech()}
    }
    func startSpeech(){let text=pageText.string;if text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty{store.error="当前页没有可朗读的文字。";return};speech.play(text,prefs:store.prefs)}
}

// MARK: - User-managed online book sources, with local chapter caching
// This is intentionally a documented subset of common Legado JSON rules.
// No arbitrary JavaScript, credentials, login bypass, or remote code is executed.
struct SourceSpec: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var base: String
    var group: String
    var enabled = true
    var searchURL: String
    var resultList: String
    var titleRule: String
    var authorRule: String
    var detailLink: String
    var coverRule: String
    var descriptionRule: String
    var tocLink: String
    var chapterList: String
    var chapterTitle: String
    var chapterLink: String
    var contentRule: String
    var nextPageRule: String
    var unsupported: String? = nil
}
struct SourceHit: Identifiable, Hashable {
    var id: String { source.id.uuidString + "|" + url.absoluteString }
    let source: SourceSpec
    let title: String
    let author: String
    let url: URL
    let cover: URL?
    let summary: String
}
struct RemoteChapter: Identifiable, Hashable {
    var id: String { url.absoluteString }
    let title: String
    let url: URL
    let order: Int
}

// Network is opt-in and ephemeral. No app account, uploads, cookies, or persistent web cache.
final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
    let hosts: Set<String>
    init(hosts: Set<String>) { self.hosts = hosts }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, SourceNetwork.permitted(url, hosts: hosts) else { completionHandler(nil); return }
        completionHandler(request)
    }
}
enum SourceNetwork {
    static func permitted(_ url: URL, hosts: Set<String>) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), hosts.contains(host), url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        // Reject local/special-use literal names and IP literals. Intended for public HTTPS book sources.
        guard host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".internal"), !host.hasSuffix(".localhost"), !host.contains(":"), host.range(of: #"^\d+(\.\d+){0,3}$"#, options: .regularExpression) == nil else { return false }
        return true
    }
    static func base(_ value: String) throws -> URL {
        guard let url = URL(string:value.trimmingCharacters(in:.whitespacesAndNewlines)), let host=url.host?.lowercased(), permitted(url,hosts:[host]) else { throw ReaderError.message("仅支持不含登录信息的公开 HTTPS 网址。") }
        return url
    }
    static func resolve(_ value: String, relativeTo base: URL, source: URL) throws -> URL {
        guard !value.isEmpty, let url=URL(string:value,relativeTo:base)?.absoluteURL, let host=source.host?.lowercased(), permitted(url,hosts:[host]) else {throw ReaderError.message("链接为空、不是 HTTPS，或跳出了当前书源域名。")}
        var components=URLComponents(url:url,resolvingAgainstBaseURL:false)
        components?.fragment=nil
        return components?.url ?? url
    }
    static func get(_ url: URL, limit: Int = 4_000_000, hosts: Set<String>? = nil) async throws -> Data {
        let allowed=hosts ?? Set([url.host?.lowercased() ?? ""])
        guard permitted(url,hosts:allowed) else {throw ReaderError.message("拒绝访问无效或非 HTTPS 地址")}
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false; config.httpCookieStorage=nil; config.urlCredentialStorage=nil
        config.timeoutIntervalForRequest=20; config.timeoutIntervalForResource=50
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate=SameHostRedirects(hosts:allowed)
        let session=URLSession(configuration:config,delegate:delegate,delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        var request=URLRequest(url:url)
        request.setValue("NaifuReader/2.1",forHTTPHeaderField:"User-Agent")
        let (stream,response)=try await session.bytes(for:request)
        guard let status=response as? HTTPURLResponse,(200...299).contains(status.statusCode),let final=response.url,permitted(final,hosts:allowed) else{throw ReaderError.message("书源访问失败或发生不受支持的跳转")}
        if response.expectedContentLength>Int64(limit){throw ReaderError.message("响应超过大小限制")}
        var data=Data()
        for try await byte in stream {
            if data.count>=limit{throw ReaderError.message("响应超过大小限制")}
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }
}
enum SourceJSON {
    static func string(_ object:[String:Any],_ key:String)->String { (object[key] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
    static func read(_ data:Data)throws->([SourceSpec],Int) {
        guard data.count<=2_000_000 else{throw ReaderError.message("书源文件超过 2MB")}
        let json=try JSONSerialization.jsonObject(with:data)
        // Accept app backups, standard array or a single conventional rule object.
        if let own=try? JSONDecoder().decode([SourceSpec].self,from:data) {return (Array(own.prefix(300)).map(validate),max(0,own.count-300))}
        let rules:[[String:Any]]
        if let array=json as? [[String:Any]] {rules=array}
        else if let single=json as? [String:Any] {rules=[single]}
        else {throw ReaderError.message("书源应为 JSON 对象或数组")}
        var parsed:[SourceSpec]=[]
        var skipped=0
        for item in rules.prefix(300) {
            let base=string(item,"bookSourceUrl")
            let name=string(item,"bookSourceName")
            guard !base.isEmpty,!name.isEmpty else {skipped+=1;continue}
            let sr=item["ruleSearch"] as? [String:Any] ?? [:]
            let br=item["ruleBookInfo"] as? [String:Any] ?? [:]
            let tr=item["ruleToc"] as? [String:Any] ?? [:]
            let cr=item["ruleContent"] as? [String:Any] ?? [:]
            var source=SourceSpec(name:name,base:base,group:string(item,"bookSourceGroup"),enabled:item["enabled"] as? Bool ?? true,searchURL:string(item,"searchUrl"),resultList:string(sr,"bookList"),titleRule:string(sr,"name"),authorRule:string(sr,"author"),detailLink:string(sr,"bookUrl"),coverRule:string(sr,"coverUrl"),descriptionRule:string(sr,"intro"),tocLink:string(br,"tocUrl"),chapterList:string(tr,"chapterList"),chapterTitle:string(tr,"chapterName"),chapterLink:string(tr,"chapterUrl"),contentRule:string(cr,"content"),nextPageRule:string(cr,"nextContentUrl"))
            if item["header"] != nil && !string(item,"header").isEmpty || !string(item,"loginUrl").isEmpty || !string(tr,"nextTocUrl").isEmpty || !string(tr,"preUpdateJs").isEmpty || !string(cr,"replaceRegex").isEmpty {
                source.unsupported="需要登录、请求头、目录分页或特殊脚本/净化规则，暂不支持"
            }
            parsed.append(validate(source))
        }
        skipped += max(0,rules.count-300)
        guard !parsed.isEmpty else {throw ReaderError.message("没有识别到有效的书源定义")}
        return (parsed,skipped)
    }
    static func validate(_ source:SourceSpec)->SourceSpec {
        var s=source
        if s.unsupported==nil {
            do {
                _=try SourceNetwork.base(s.base)
                guard s.searchURL.contains("{{key}}") || s.searchURL.contains("{key}") else {throw ReaderError.message("搜索地址缺少 {{key}}")}
                guard !s.searchURL.contains(",{"),!s.searchURL.contains(", {"),!s.searchURL.lowercased().contains("@js"),!s.searchURL.contains("<js") else{throw ReaderError.message("暂不支持 POST 或脚本搜索")}
                for r in [s.resultList,s.titleRule,s.detailLink,s.chapterList,s.chapterTitle,s.chapterLink,s.contentRule] { guard !r.isEmpty else {throw ReaderError.message("缺少必要的搜索、目录或正文规则")}; _=try SourceCSS.rule(r) }
                for r in [s.authorRule,s.coverRule,s.descriptionRule,s.tocLink,s.nextPageRule] where !r.isEmpty { _=try SourceCSS.rule(r) }
            } catch {s.unsupported=error.localizedDescription}
        }
        if s.unsupported != nil {s.enabled=false}
        return s
    }
}
enum SourceCSS {
    struct Rule { let selector: String; let output: String }
    static func rule(_ input:String)throws->Rule {
        var s=input.trimmingCharacters(in:.whitespacesAndNewlines)
        if s.hasPrefix("@css:"){s=String(s.dropFirst(5))}
        let prohibited=["@js:","<js>","</js>","@json:","@xpath:","##","&&","||","{{","@put:","@get:"]
        guard !prohibited.contains(where:{s.lowercased().contains($0)}),!s.hasPrefix("//"),!s.hasPrefix("$.") else {throw ReaderError.message("不支持 JavaScript、XPath、JSONPath 或复杂组合规则")}
        var output=""
        if let at=s.lastIndex(of:"@") {
            let suffix=String(s[s.index(after:at)...])
            let supported=["text","ownText","html","href","src","data-src","title","content","alt"]
            if supported.contains(suffix) {output=suffix;s=String(s[..<at])}
        }
        // Convert the simple class.foo / id.foo / tag.a chain to ordinary CSS.
        if s.contains("@") || s.hasPrefix("class.") || s.hasPrefix("id.") || s.hasPrefix("tag.") {
            let pieces=s.components(separatedBy:"@")
            var selectors:[String]=[]
            for p in pieces {
                let part=p.components(separatedBy:".")
                if part.count>=2,["class","id","tag"].contains(part[0]) {
                    guard part.dropFirst(2).isEmpty else{throw ReaderError.message("暂不支持带索引的旧式书源规则")}
                    selectors.append((part[0]=="class" ? "." : part[0]=="id" ? "#" : "")+part[1])
                } else if !p.isEmpty && !p.contains("@") {selectors.append(p)}
            }
            s=selectors.joined(separator:" ")
        }
        if s.isEmpty && output.isEmpty {throw ReaderError.message("规则为空")}
        guard !s.contains("@"),s.count<=600 else{throw ReaderError.message("不支持此选择器")}
        if !s.isEmpty {
            // Parse and validate the selector without contacting the website.
            do { _=try SwiftSoup.parse("<html><body></body></html>").select(s) }
            catch { throw ReaderError.message("不支持的 CSS 规则：\(s)") }
        }
        return Rule(selector:s,output:output)
    }
    static func elements(_ root:Element,_ raw:String)throws->[Element] {
        let r=try rule(raw);if r.selector.isEmpty{return [root]}
        return try root.select(r.selector).array()
    }
    static func value(_ root:Element,_ raw:String,defaultOutput:String="text")throws->String {
        guard !raw.isEmpty else{return ""}
        let r=try rule(raw)
        guard let e=try elements(root,raw).first else{return ""}
        switch r.output.isEmpty ? defaultOutput:r.output {
        case "text":return try e.text()
        case "ownText":return try e.ownText()
        case "html":return try e.html()
        case let attr:return try e.attr(attr)
        }
    }
    static func body(_ root:Element,_ raw:String)throws->String {
        let list=try elements(root,raw)
        let r=try rule(raw)
        return try list.map { e in
            if r.output=="text"{return BookParser.plainHTML(try e.html())}
            if r.output=="ownText"{return try e.ownText()}
            return BookParser.plainHTML(try e.html())
        }.joined(separator:"\n\n").trimmingCharacters(in:.whitespacesAndNewlines)
    }
}
enum SourceEngine {
    static func search(_ text:String,in source:SourceSpec)async throws->[SourceHit]{
        let base=try SourceNetwork.base(source.base)
        var allowed=CharacterSet.urlQueryAllowed; allowed.remove(charactersIn:"&=+?#%/{}")
        guard let query=text.addingPercentEncoding(withAllowedCharacters:allowed) else{throw ReaderError.message("搜索词无法编码")}
        let raw=source.searchURL.replacingOccurrences(of:"{{key}}",with:query).replacingOccurrences(of:"{key}",with:query).replacingOccurrences(of:"{{page}}",with:"1")
        guard !raw.contains("{{") else{throw ReaderError.message("搜索地址包含暂未支持的变量")}
        let address=try SourceNetwork.resolve(raw,relativeTo:base,source:base)
        let data=try await SourceNetwork.get(address)
        guard let html=BookParser.decode(data) else{throw ReaderError.message("网页编码无法识别")}
        return try parseSearch(html,source:source,page:address)
    }
    static func parseSearch(_ html:String,source:SourceSpec,page:URL)throws->[SourceHit]{
        let base=try SourceNetwork.base(source.base)
        let doc=try SwiftSoup.parse(html)
        var results:[SourceHit]=[]
        for row in try SourceCSS.elements(doc,source.resultList).prefix(100) {
            let name=try SourceCSS.value(row,source.titleRule)
            let link=try SourceCSS.value(row,source.detailLink,defaultOutput:"href")
            guard !name.isEmpty,let url=try? SourceNetwork.resolve(link,relativeTo:page,source:base) else{continue}
            let author=(try? SourceCSS.value(row,source.authorRule)) ?? ""
            let intro=(try? SourceCSS.value(row,source.descriptionRule)) ?? ""
            let cover=(try? SourceCSS.value(row,source.coverRule,defaultOutput:"src")) ?? ""
            results.append(SourceHit(source:source,title:name,author:author,url:url,cover:try? SourceNetwork.resolve(cover,relativeTo:page,source:base),summary:intro))
        }
        var seen=Set<String>()
        return results.filter{seen.insert($0.id).inserted}
    }
    static func catalog(_ hit:SourceHit)async throws->[RemoteChapter]{
        let base=try SourceNetwork.base(hit.source.base)
        let data=try await SourceNetwork.get(hit.url)
        guard let html=BookParser.decode(data) else{throw ReaderError.message("详情页无法解码")}
        var doc=try SwiftSoup.parse(html)
        var page=hit.url
        if !hit.source.tocLink.isEmpty {
            let link=try SourceCSS.value(doc,hit.source.tocLink,defaultOutput:"href")
            if !link.isEmpty {
                let next=try SourceNetwork.resolve(link,relativeTo:page,source:base)
                if next != page {
                    let d=try await SourceNetwork.get(next)
                    guard let s=BookParser.decode(d) else{throw ReaderError.message("目录页无法解码")}
                    doc=try SwiftSoup.parse(s);page=next
                }
            }
        }
        var results:[RemoteChapter]=[];var seen=Set<String>()
        for ele in try SourceCSS.elements(doc,hit.source.chapterList).prefix(5000) {
            let title=try SourceCSS.value(ele,hit.source.chapterTitle)
            let href=try SourceCSS.value(ele,hit.source.chapterLink,defaultOutput:"href")
            guard !title.isEmpty,let url=try? SourceNetwork.resolve(href,relativeTo:page,source:base),seen.insert(url.absoluteString).inserted else{continue}
            results.append(RemoteChapter(title:title,url:url,order:results.count))
        }
        guard !results.isEmpty else{throw ReaderError.message("未识别到目录，可能是网站改版或规则不兼容")}
        return results
    }
    static func chapter(_ remote:RemoteChapter,source:SourceSpec)async throws->Chapter{
        let base=try SourceNetwork.base(source.base)
        var address=remote.url;var seen=Set<String>();var text:[String]=[]
        // Follow only distinct, same-origin explicitly configured chapter continuation links.
        for _ in 0..<6 {
            guard seen.insert(address.absoluteString).inserted else{break}
            let data=try await SourceNetwork.get(address)
            guard let html=BookParser.decode(data) else{throw ReaderError.message("正文编码无法识别")}
            let doc=try SwiftSoup.parse(html)
            let body=try SourceCSS.body(doc,source.contentRule)
            guard !body.isEmpty else{throw ReaderError.message("正文为空：\(remote.title)")}
            text.append(body)
            if source.nextPageRule.isEmpty{break}
            let next=try SourceCSS.value(doc,source.nextPageRule,defaultOutput:"href")
            if next.isEmpty{break}
            guard let u=try? SourceNetwork.resolve(next,relativeTo:address,source:base),u != address else{break}
            address=u
        }
        return Chapter(title:remote.title,text:text.joined(separator:"\n\n"),remoteURL:remote.url.absoluteString,remoteOrder:remote.order)
    }
    // A self-contained rule test: no website contacts and no external copyrighted content.
    static func demoTest()throws->String{
        let data=Data("""
        {"bookSourceName":"本地规则测试","bookSourceUrl":"https://example.org/","searchUrl":"/search?q={{key}}","ruleSearch":{"bookList":".book","name":"h2@text","bookUrl":"a@href","author":".author@text"},"ruleToc":{"chapterList":"a.chapter","chapterName":"@text","chapterUrl":"@href"},"ruleContent":{"content":"article"}}
        """.utf8)
        guard let source=try SourceJSON.read(data).0.first,source.unsupported==nil else{throw ReaderError.message("规则自测失败")}
        let hits=try parseSearch("<div class='book'><h2>雨后的花园</h2><span class='author'>奈芙</span><a href='/book/1'>阅读</a></div>",source:source,page:URL(string:"https://example.org/search")!)
        guard hits.first?.title=="雨后的花园",hits.first?.url.absoluteString=="https://example.org/book/1" else{throw ReaderError.message("搜索规则自测失败")}
        let doc=try SwiftSoup.parse("<article><p>晨光落在窗台。</p><p>故事开始了。</p></article>")
        let content=try SourceCSS.body(doc,"article")
        guard content.contains("晨光落在窗台") && content.contains("故事开始了") else{throw ReaderError.message("正文规则自测失败")}
        return "通过：JSON 导入、CSS 搜索结果提取、相对链接解析、正文提取。未联网。"
    }
}
extension LibraryStore {
    @MainActor func cacheRemote(_ hit:SourceHit, chapters new:[Chapter], cover:Data?) throws -> Book {
        guard !new.isEmpty else{throw ReaderError.message("没有成功缓存的章节")}
        let existing=books.first(where:{$0.sourceKey==hit.id})
        var value=existing ?? Book(title:hit.title,author:hit.author,format:"web",original:"",category:"在线缓存",sourceKey:hit.id)
        let old=existing.map{chapters($0)} ?? []
        let oldPosition=old.indices.contains(value.position) ? old[value.position].id : nil
        let oldBookmarks=Set(value.bookmarks.compactMap{old.indices.contains($0) ? old[$0].id : nil})
        var byURL:[String:Chapter]=[:]
        for c in old{if let url=c.remoteURL{byURL[url]=c}}
        for c in new{
            if let url=c.remoteURL{
                var update=c
                if let previous=byURL[url]{update.id=previous.id}
                byURL[url]=update
            }
        }
        let merged=byURL.values.sorted{($0.remoteOrder ?? 0)<($1.remoteOrder ?? 0)}
        let dir=folder(value.id)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try JSONEncoder().encode(merged).write(to:dir.appendingPathComponent("chapters.json"),options:.atomic)
        if value.cover==nil,let cover{value.cover=try? copyImage(cover)}
        value.count=merged.count
        if let oldPosition,let newIndex=merged.firstIndex(where:{$0.id==oldPosition}){value.position=newIndex}
        else{value.position=0;value.pageOffset=0}
        value.bookmarks=merged.indices.filter{oldBookmarks.contains(merged[$0].id)}
        if let idx=books.firstIndex(where:{$0.id==value.id}){books[idx]=value}else{books.insert(value,at:0)}
        save();return value
    }
}

// MARK: - Source management and online search UI
@MainActor final class SourceRepository: ObservableObject {
    let root: URL
    @Published var sources:[SourceSpec]=[]
    @Published var message:String?
    init(root:URL){
        self.root=root
        if let data=try? Data(contentsOf:root.appendingPathComponent("book-sources.json")),let values=try? JSONDecoder().decode([SourceSpec].self,from:data){sources=values}
    }
    func save(){do{try JSONEncoder().encode(sources).write(to:root.appendingPathComponent("book-sources.json"),options:.atomic)}catch{message=error.localizedDescription}}
    func merge(_ data:Data,replacing:UUID?=nil)throws{
        let (items,skipped)=try SourceJSON.read(data)
        var added=0;var updated=0
        if let replacing,items.count==1,let i=sources.firstIndex(where:{$0.id==replacing}){var v=items[0];v.id=replacing;sources[i]=v;save();message=v.unsupported ?? "已更新书源。";return}
        for var s in items {
            if let i=sources.firstIndex(where:{$0.base==s.base && $0.name==s.name}){s.id=sources[i].id;sources[i]=s;updated+=1}
            else{sources.append(s);added+=1}
        }
        save()
        message="新增 \(added) 个，更新 \(updated) 个，跳过 \(skipped) 个。\n其中 \(items.filter{$0.unsupported != nil}.count) 个规则暂不兼容，已自动停用。"
    }
    func exported()throws->URL{
        let url=root.appendingPathComponent("Naifu-BookSources.json")
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        try encoder.encode(sources).write(to:url,options:.atomic);return url
    }
    func enable(_ id:UUID,_ on:Bool){guard let i=sources.firstIndex(where:{$0.id==id}),sources[i].unsupported==nil else{return};sources[i].enabled=on;save()}
    func remove(_ id:UUID){sources.removeAll{$0.id==id};save()}
}
@MainActor struct SourcesView:View {
    @EnvironmentObject var store:LibraryStore
    @StateObject private var repo:SourceRepository
    let open:(Book)->Void
    @State private var query=""
    @State private var hits:[SourceHit]=[]
    @State private var selected:SourceHit?
    @State private var manager=false
    @State private var direct=false
    @State private var directURL=""
    @State private var busy=false
    @State private var progress=""
    @State private var note=""
    @State private var searchTask:Task<Void,Never>?
    init(root:URL,open:@escaping(Book)->Void){_repo=StateObject(wrappedValue:SourceRepository(root:root));self.open=open}
    var enabled:[SourceSpec]{repo.sources.filter{$0.enabled && $0.unsupported==nil}}
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:18){
                HStack(spacing:12){
                    VStack(alignment:.leading,spacing:5){
                        Text("在线找书").font(.title2.bold())
                        Text("已启用 \(enabled.count) 个书源").font(.caption).foregroundStyle(.secondary)
                    };Spacer()
                    Button{manager=true}label:{Label("书源管理",systemImage:"square.stack.3d.up").padding(11).glassCard()}.buttonStyle(.plain)
                }
                VStack(alignment:.leading,spacing:12){
                    HStack{Image(systemName:"magnifyingglass");TextField("搜索书名或作者",text:$query).submitLabel(.search).onSubmit{startSearch()};if !query.isEmpty{Button{query=""}label:{Image(systemName:"xmark.circle.fill")}}}
                    HStack{
                        Button{startSearch()}label:{Label("搜索书源",systemImage:"magnifyingglass").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent).disabled(busy || query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || enabled.isEmpty)
                        Button("导入电子书链接"){direct=true}.buttonStyle(.bordered).disabled(busy)
                    }
                }.padding(18).glassCard()
                if busy{HStack{ProgressView();Text(progress).font(.caption);Spacer();Button("取消"){searchTask?.cancel()}}.padding(12).glassCard()}
                if !note.isEmpty{Text(note).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)}
                if enabled.isEmpty{
                    VStack(spacing:11){
                        Image(systemName:"globe.asia.australia").font(.system(size:46,weight:.ultraLight)).foregroundStyle(store.prefs.palette.1)
                        Text("先导入一个书源").font(.headline)
                        Text("可从文件、链接或粘贴 JSON 导入。支持普通 HTTPS 网页与基础 CSS 规则，不包含预置盗版书源。").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("管理书源"){manager=true}.buttonStyle(.borderedProminent)
                    }.frame(maxWidth:.infinity).padding(25).glassCard()
                }
                if !hits.isEmpty{
                    Text("搜索结果 · \(hits.count)").font(.headline)
                    ForEach(hits){hit in
                        Button{selected=hit}label:{
                            HStack(alignment:.top,spacing:12){
                                RoundedRectangle(cornerRadius:9).fill(LinearGradient(colors:[store.prefs.palette.1.opacity(0.9),store.prefs.palette.1.opacity(0.35)],startPoint:.topLeading,endPoint:.bottomTrailing)).overlay(Image(systemName:"book.closed").font(.title2).foregroundStyle(.white)).frame(width:51,height:70)
                                VStack(alignment:.leading,spacing:6){
                                    Text(hit.title).font(.headline).foregroundStyle(.primary)
                                    if !hit.author.isEmpty{Text(hit.author).font(.caption).foregroundStyle(.secondary)}
                                    Text(hit.source.name).font(.caption).foregroundStyle(store.prefs.palette.1)
                                    if !hit.summary.isEmpty{Text(hit.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)}
                                };Spacer()
                                Image(systemName:"chevron.right").foregroundStyle(.secondary)
                            }.padding(14).glassCard()
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(24).frame(maxWidth:950)
        }
        .sheet(isPresented:$manager){SourceManagerView(repo:repo).environmentObject(store)}
        .sheet(item:$selected){hit in RemoteBookView(hit:hit){book in selected=nil;DispatchQueue.main.asyncAfter(deadline:.now()+0.35){open(book)}}.environmentObject(store)}
        .alert("通过链接导入电子书",isPresented:$direct){
            TextField("https://…/book.epub",text:$directURL).textInputAutocapitalization(.never)
            Button("导入"){importURL()}
            Button("取消",role:.cancel){}
        }message:{Text("HTTPS EPUB、TXT、PDF 等直接下载链接。仅导入你有权获取的文件。")}
        .onDisappear{searchTask?.cancel()}
    }
    func startSearch(){
        let key=query.trimmingCharacters(in:.whitespacesAndNewlines);guard !key.isEmpty,!enabled.isEmpty,!busy else{return}
        busy=true;hits=[];note=""
        // Sequential, capped search avoids hammering user-provided sites.
        let targets=Array(enabled.prefix(20))
        searchTask=Task{
            var failures:[String]=[]
            for source in targets{
                if Task.isCancelled{break}
                progress="正在查询 \(source.name)…"
                do{let values=try await SourceEngine.search(key,in:source);if Task.isCancelled{break};hits.append(contentsOf:values)}
                catch{if !Task.isCancelled{failures.append(source.name+"："+error.localizedDescription)}}
            }
            note=Task.isCancelled ? "搜索已取消。" : "搜索完成，共 \(hits.count) 条结果。"
            if enabled.count>20{note+=" 本次最多查询 20 个启用书源。"}
            if !failures.isEmpty{note+="\n"+failures.prefix(5).joined(separator:"\n")}
            busy=false;progress=""
        }
    }
    func importURL(){
        let value=directURL.trimmingCharacters(in:.whitespacesAndNewlines);guard !value.isEmpty else{return}
        busy=true;progress="正在下载电子书…";note=""
        searchTask=Task{
            do{
                let url=try SourceNetwork.base(value)
                let ext=url.pathExtension.lowercased()
                guard BookParser.supported.contains(ext) else{throw ReaderError.message("链接需要直接指向受支持的文件，例如 .epub 或 .txt")}
                let data=try await SourceNetwork.get(url,limit:80_000_000)
                let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                defer{try? FileManager.default.removeItem(at:dir)}
                let name=url.lastPathComponent.isEmpty ? "下载."+ext:url.lastPathComponent
                let file=dir.appendingPathComponent(name)
                try data.write(to:file,options:.atomic)
                let before=store.books.count
                await store.importBook(file)
                note=store.books.count>before ? "电子书已保存到本地书架。":"导入没有成功，请检查格式。"
            }catch{note=error.localizedDescription}
            busy=false;progress=""
        }
    }
}
@MainActor struct SourceManagerView:View {
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    @ObservedObject var repo:SourceRepository
    @State private var file=false
    @State private var linkSheet=false
    @State private var pasteSheet=false
    @State private var url=""
    @State private var json=""
    @State private var busy=false
    @State private var backup:URL?
    @State private var edit:SourceSpec?
    var body:some View{
        NavigationStack{
            List{
                Section{
                    Button{file=true}label:{Label("从 JSON 文件导入",systemImage:"doc.badge.plus")}
                    Button{linkSheet=true}label:{Label("从 HTTPS 链接导入",systemImage:"link")}
                    Button{json="";pasteSheet=true}label:{Label("粘贴书源 JSON",systemImage:"doc.on.clipboard")}
                    Button{json=example;pasteSheet=true}label:{Label("查看书源模板",systemImage:"doc.text")}
                    Button{do{backup=try repo.exported()}catch{repo.message=error.localizedDescription}}label:{Label("生成备份",systemImage:"square.and.arrow.up")}
                    if let backup{ShareLink(item:backup){Label("导出书源备份",systemImage:"square.and.arrow.up")}}
                    Button("规则引擎自测"){do{repo.message=try SourceEngine.demoTest()}catch{repo.message=error.localizedDescription}}
                    if busy{ProgressView("正在导入…")}
                }header:{Text("导入与备份")}footer:{Text("支持基础 CSS/Legado JSON，禁用脚本、登录规则、跨域链接等高级行为。只对手动启用的书源发出请求。")}
                Section("已导入 \(repo.sources.count) 个"){
                    ForEach(repo.sources){s in
                        VStack(alignment:.leading,spacing:7){
                            Toggle(s.name,isOn:Binding(get:{repo.sources.first(where:{$0.id==s.id})?.enabled ?? false},set:{repo.enable(s.id,$0)})).disabled(s.unsupported != nil)
                            Text(s.base).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if !s.group.isEmpty{Text(s.group).font(.caption).foregroundStyle(.secondary)}
                            if let reason=s.unsupported{Text(reason).font(.caption).foregroundStyle(.orange)}
                            HStack{Button("查看 / 编辑"){edit=s;json=editableJSON(s);pasteSheet=true}.buttonStyle(.borderless);Spacer();Button(role:.destructive){repo.remove(s.id)}label:{Image(systemName:"trash")}.buttonStyle(.borderless)}
                        }
                    }
                }
            }.navigationTitle("书源管理").toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}}}
            .fileImporter(isPresented:$file,allowedContentTypes:[.json,.plainText],allowsMultipleSelection:true){result in
                do{
                    let urls=try result.get()
                    for file in urls{
                        let access=file.startAccessingSecurityScopedResource();defer{if access{file.stopAccessingSecurityScopedResource()}}
                        let size=try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                        guard size<=2_000_000 else{throw ReaderError.message("书源文件超过 2MB")}
                        try repo.merge(Data(contentsOf:file))
                    }
                }catch{repo.message=error.localizedDescription}
            }
            .alert("导入书源网址",isPresented:$linkSheet){TextField("https://…/sources.json",text:$url).textInputAutocapitalization(.never);Button("导入"){Task{await importLink()}};Button("取消",role:.cancel){}}message:{Text("请输入 JSON 文件的 HTTPS 链接。")}
            .sheet(isPresented:$pasteSheet,onDismiss:{edit=nil}){
                NavigationStack{
                    VStack(alignment:.leading,spacing:12){
                        Text("输入或粘贴 JSON 规则。模板中的 example.org 只是示例，不是可用小说网站。").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text:$json).font(.system(.footnote,design:.monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled().border(.secondary.opacity(0.25))
                        Button("保存书源"){do{try repo.merge(Data(json.utf8),replacing:edit?.id);pasteSheet=false}catch{repo.message=error.localizedDescription}}.buttonStyle(.borderedProminent)
                    }.padding(18).navigationTitle("书源 JSON").toolbar{ToolbarItem(placement:.cancellationAction){Button("关闭"){pasteSheet=false}}}
                }
            }
            .alert("书源提示",isPresented:Binding(get:{repo.message != nil},set:{if !$0{repo.message=nil}})){Button("好"){repo.message=nil}}message:{Text(repo.message ?? "")}
        }
    }
    func importLink()async{
        busy=true;defer{busy=false}
        do{let address=try SourceNetwork.base(url);try repo.merge(await SourceNetwork.get(address,limit:2_000_000))}
        catch{repo.message=error.localizedDescription}
    }
    func editableJSON(_ s:SourceSpec)->String{
        let item:[String:Any]=[
            "bookSourceName":s.name,"bookSourceUrl":s.base,"bookSourceGroup":s.group,"enabled":s.enabled,"searchUrl":s.searchURL,
            "ruleSearch":["bookList":s.resultList,"name":s.titleRule,"author":s.authorRule,"bookUrl":s.detailLink,"coverUrl":s.coverRule,"intro":s.descriptionRule],
            "ruleBookInfo":["tocUrl":s.tocLink],
            "ruleToc":["chapterList":s.chapterList,"chapterName":s.chapterTitle,"chapterUrl":s.chapterLink],
            "ruleContent":["content":s.contentRule,"nextContentUrl":s.nextPageRule]
        ]
        guard let data=try? JSONSerialization.data(withJSONObject:item,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])else{return ""}
        return String(data:data,encoding:.utf8) ?? ""
    }
    var example:String{
        """
        {
          "bookSourceName": "我的书源",
          "bookSourceUrl": "https://example.org/",
          "searchUrl": "/search?q={{key}}",
          "ruleSearch": {
            "bookList": ".book",
            "name": "h2@text",
            "author": ".author@text",
            "bookUrl": "a@href",
            "coverUrl": "img@src"
          },
          "ruleBookInfo": {"tocUrl": "a.toc@href"},
          "ruleToc": {
            "chapterList": "a.chapter",
            "chapterName": "@text",
            "chapterUrl": "@href"
          },
          "ruleContent": {"content": "article"}
        }
        """
    }
}
@MainActor struct RemoteBookView:View{
    @EnvironmentObject var store:LibraryStore
    @Environment(\.dismiss) var dismiss
    let hit:SourceHit
    let open:(Book)->Void
    @State private var chapters:[RemoteChapter]=[]
    @State private var selected=Set<String>()
    @State private var busy=false
    @State private var message=""
    @State private var progress=0
    @State private var work:Task<Void,Never>?
    @State private var start=1
    @State private var end=10
    @State private var completed:Book?
    @State private var consent=false
    var body:some View{
        NavigationStack{
            List{
                Section{
                    Text(hit.title).font(.title2.bold())
                    if !hit.author.isEmpty{Text(hit.author).foregroundStyle(.secondary)}
                    if !hit.summary.isEmpty{Text(hit.summary).font(.subheadline)}
                    Link("查看原网站",destination:hit.url)
                }
                Section("离线缓存"){
                    if let existing=store.books.first(where:{$0.sourceKey==hit.id}){Button("打开已缓存的 \(existing.count) 章"){open(existing)}}
                    if !chapters.isEmpty{
                        Stepper("起始章节：\(start)",value:$start,in:1...max(1,chapters.count))
                        Stepper("结束章节：\(end)",value:$end,in:1...max(1,chapters.count))
                        Button("选择这一段（最多30章）"){
                            let lo=min(start,end)-1,hi=min(max(start,end)-1,lo+29)
                            if chapters.indices.contains(lo),chapters.indices.contains(hi){selected=Set(chapters[lo...hi].map(\.id))}
                        }
                        Toggle("我有权下载选中的章节",isOn:$consent)
                        Button("缓存选中的 \(selected.count) 章"){cache()}.buttonStyle(.borderedProminent).disabled(busy || selected.isEmpty || selected.count>30 || !consent)
                    }
                    if busy{ProgressView(value:chapters.isEmpty ? 0:Double(progress),total:Double(max(1,selected.count)));Button("停止",role:.cancel){work?.cancel()}}
                    if !message.isEmpty{Text(message).font(.caption).textSelection(.enabled)}
                    if let completed{Button("开始离线阅读"){open(completed)}.buttonStyle(.borderedProminent)}
                }
                Section("目录 · \(chapters.count) 章"){
                    ForEach(chapters){chapter in
                        Button{if selected.contains(chapter.id){selected.remove(chapter.id)}else if selected.count<30{selected.insert(chapter.id)}}label:{HStack{Text(chapter.title).foregroundStyle(.primary);Spacer();Image(systemName:selected.contains(chapter.id) ? "checkmark.circle.fill":"circle")}}.buttonStyle(.plain).disabled(busy)
                    }
                }
            }.navigationTitle("书籍详情").toolbar{ToolbarItem(placement:.cancellationAction){Button("关闭"){dismiss()}}}
            .onAppear{if chapters.isEmpty{load()}}
            .onDisappear{work?.cancel()}
        }
    }
    func load(){
        busy=true;message="正在加载目录…"
        work=Task{do{chapters=try await SourceEngine.catalog(hit);selected=Set(chapters.prefix(10).map(\.id));end=min(10,chapters.count);message="请选择要缓存的章节。"}catch{message=error.localizedDescription};busy=false}
    }
    func cache(){
        guard consent,!busy,selected.count<=30 else{return}
        let targets=chapters.filter{selected.contains($0.id)};guard !targets.isEmpty else{return}
        busy=true;progress=0;message="正在缓存章节…";completed=nil
        work=Task{
            var parsed:[Chapter]=[];var errors:[String]=[]
            for c in targets{
                if Task.isCancelled{break}
                do{parsed.append(try await SourceEngine.chapter(c,source:hit.source))}
                catch{if !Task.isCancelled{errors.append(c.title+"："+error.localizedDescription)}}
                progress+=1
                if !Task.isCancelled{try? await Task.sleep(nanoseconds:350_000_000)}
            }
            var cover:Data?
            if let url=hit.cover,!Task.isCancelled{cover=try? await SourceNetwork.get(url,limit:2_000_000)}
            if !parsed.isEmpty{
                do{completed=try store.cacheRemote(hit,chapters:parsed,cover:cover);message="已缓存 \(parsed.count) 章，可断网阅读。"}
                catch{message=error.localizedDescription}
            }else{message=Task.isCancelled ? "已取消，没有新增章节。":"没有成功缓存的章节。"}
            if !errors.isEmpty{message+="\n失败 \(errors.count) 章："+errors.prefix(3).joined(separator:"\n")}
            busy=false
        }
    }
}

struct ReadingCalendar:View{
    @EnvironmentObject var store:LibraryStore
    @State private var monthOffset=0
    @State private var selected:String?
    var month:Date{Calendar.current.date(byAdding:.month,value:monthOffset,to:Date()) ?? Date()}
    var start:Date{Calendar.current.dateInterval(of:.month,for:month)?.start ?? month}
    var slots:[Date?]{
        let cal=Calendar.current
        let weekday=cal.component(.weekday,from:start)
        let pad=(weekday+5)%7
        let count=cal.range(of:.day,in:.month,for:start)?.count ?? 30
        return Array<Date?>(repeating:nil,count:pad)+(0..<count).map{cal.date(byAdding:.day,value:$0,to:start)}
    }
    var monthLabel:String{let f=DateFormatter();f.dateFormat="yyyy年M月";return f.string(from:month)}
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            HStack{Text("阅读打卡").font(.headline);Spacer();Button{monthOffset-=1;selected=nil}label:{Image(systemName:"chevron.left")};Text(monthLabel).font(.subheadline.monospacedDigit());Button{monthOffset+=1;selected=nil}label:{Image(systemName:"chevron.right")}.disabled(monthOffset>=0)}
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5),count:7),spacing:7){
                ForEach(["一","二","三","四","五","六","日"],id:\.self){Text($0).font(.caption).foregroundStyle(.secondary)}
                ForEach(slots.indices,id:\.self){i in
                    if let date=slots[i]{
                        let key=dayKey(date)
                        let total=store.days.first(where:{$0.id==key}).map{$0.reading+$0.listening} ?? 0
                        Button{selected=key}label:{Text("\(Calendar.current.component(.day,from:date))").font(.subheadline.monospacedDigit()).frame(maxWidth:.infinity,minHeight:32).background(total>0 ? store.prefs.palette.1.opacity(0.30):Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:8)).overlay(RoundedRectangle(cornerRadius:8).stroke(selected==key ? store.prefs.palette.1:Color.clear,lineWidth:2))}
                            .buttonStyle(.plain).accessibilityLabel("\(key) \(duration(total))")
                    }else{Color.clear.frame(height:32)}
                }
            }
            if let selected{let day=store.days.first(where:{$0.id==selected});Text("\(selected) · 阅读 \(duration(day?.reading ?? 0)) · 听书 \(duration(day?.listening ?? 0))").font(.caption)}
            else{Text("点选日期查看当天时长。有颜色表示当天有阅读或听书记录。").font(.caption).foregroundStyle(.secondary)}
        }.padding(20).glassCard()
    }
}
