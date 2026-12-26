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

