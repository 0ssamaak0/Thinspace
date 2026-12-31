import Foundation
import PDFKit
import Darwin

/// A reference to a file the user selected. A path alone is never permission
/// to open a different file which happens to occupy the same location later.
struct AgentDocument: Codable, Equatable, Sendable {
    let path: String
    let size: Int
    private let device: Int32
    private let inode: UInt64
    private let modified: Int
    private let nanoseconds: Int

    var url: URL { URL(fileURLWithPath: path) }

    init(url: URL) throws {
        guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else {
            throw AgentFailure("Choose local files.")
        }
        let path = url.standardizedFileURL.path
        let (handle, info) = try Self.openFile(path)
        defer { try? handle.close() }
        self.init(path: path, info: info)

        // Preserve the early diagnostic for unsupported binary documents.
        // PDFs and images keep their own native readers.
        if url.pathExtension.lowercased() != "pdf", !AgentInput.isImage(url) {
            let prefix = try handle.read(upToCount: 4096) ?? Data()
            if prefix.contains(0), Self.encoding(prefix) == .utf8 {
                throw AgentFailure("Can’t read \(url.lastPathComponent). Attach a PDF, picture or text file.")
            }
        }
    }

    private init(path: String, info: stat) {
        self.path = path
        size = Int(info.st_size)
        device = info.st_dev
        inode = info.st_ino
        modified = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    private static func openFile(_ path: String) throws -> (FileHandle, stat) {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            if fd >= 0 { close(fd) }
            throw AgentFailure("Choose an individual readable file. Attach it again if it moved.")
        }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), info)
    }

    /// Keep a single verified descriptor through the read. Never reopen an
    /// arbitrary path supplied in a tool call.
    func read(_ args: AgentJSON) throws -> [AgentJSON] {
        let (handle, info) = try Self.openFile(path)
        defer { try? handle.close() }
        guard self == Self(path: path, info: info) else {
            throw AgentFailure("This attachment changed. Ask the user to attach it again.")
        }
        let offset = args["offset"] as? Int ?? 0
        guard offset >= 0 else { throw AgentFailure("Use a nonnegative offset.") }
        if url.pathExtension.lowercased() == "pdf" {
            return try pdf(handle, args: args, offset: offset)
        }
        return try text(handle, offset: offset)
    }

    private static let chunk = 32_768
    private static func encoding(_ data: Data) -> String.Encoding {
        if data.starts(with: [0xff, 0xfe]) { return .utf16LittleEndian }
        if data.starts(with: [0xfe, 0xff]) { return .utf16BigEndian }
        return .utf8
    }

    private func text(_ handle: FileHandle, offset: Int) throws -> [AgentJSON] {
        guard offset <= size else { throw AgentFailure("Offset exceeds the file size.") }
        let encoding = Self.encoding(try handle.read(upToCount: 2) ?? Data())
        guard encoding == .utf8 || offset.isMultiple(of: 2) else {
            throw AgentFailure("Use the continuation offset from the previous result.")
        }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: Self.chunk) ?? Data()
        let count = data.count
        // Foundation silently drops an odd trailing byte from UTF-16 data.
        // Always retry on a code unit boundary when a scalar spans chunks.
        let maxTrim = offset + count < size ? min(3, count) : 0
        for trim in 0...maxTrim {
            guard encoding == .utf8 || (count - trim).isMultiple(of: 2),
                  var body = String(data: data.dropLast(trim), encoding: encoding) else { continue }
            if offset == 0 && body.first == "\u{feff}" { body.removeFirst() }
            let next = offset + count - trim
            let more = next < size ? "\n[More text available. Continue at offset \(next).]" : ""
            return [["type": "text", "text": body + more]]
        }
        throw AgentFailure("Could not decode this text. Use a UTF-8 or UTF-16 document.")
    }

    private func pdf(_ handle: FileHandle, args: AgentJSON, offset: Int) throws -> [AgentJSON] {
        // Memory-map the selected file on demand. A question about page one
        // does not require rendering every page or loading the PDF into the prompt.
        guard size > 0, let mapped = mmap(nil, size, PROT_READ, MAP_PRIVATE, handle.fileDescriptor, 0),
              mapped != MAP_FAILED else { throw AgentFailure("Couldn’t open the PDF.") }
        let bytes = Data(bytesNoCopy: mapped, count: size, deallocator: .unmap)
        guard let doc = PDFDocument(data: bytes), !doc.isLocked, doc.pageCount > 0 else {
            throw AgentFailure("Couldn’t read this PDF. Check if it is password protected.")
        }
        let first = args["page"] as? Int ?? 1
        let last = args["end_page"] as? Int ?? first
        guard (1...doc.pageCount).contains(first), last >= first else {
            throw AgentFailure("Choose pages between 1 and \(doc.pageCount).")
        }
        let visual = args["as_image"] as? Bool == true
        var output = "PDF with \(doc.pageCount) pages."
        if let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String {
            output += " Title: " + title.prefix(500)
        }
        var remaining = Self.chunk - output.count
        for number in first...min(last, doc.pageCount) {
            guard let page = doc.page(at: number - 1) else { throw AgentFailure("Cannot open page \(number).") }
            let value = visual ? "" : (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                let image = try render(page)
                output += "\nPage \(number) (image)."
                if number < last && number < doc.pageCount { output += " Continue at page \(number + 1)." }
                return [["type": "text", "text": output],
                        ["type": "image", "mimeType": image.mime, "data": image.base64]]
            }
            let header = "\n\nPage \(number)\n"
            // Count only new characters. A trailing CR joins the header's first LF.
            remaining -= header.count - (output.utf8.last == 13 ? 1 : 0)
            output += header
            let start = number == first ? offset : 0
            guard let index = value.index(value.startIndex, offsetBy: start, limitedBy: value.endIndex) else {
                throw AgentFailure("Offset exceeds page length.")
            }
            if remaining <= 0 {
                output += "\n[Continue at page \(number).]"
                break
            }
            let part = value[index...].prefix(remaining)
            output += part
            if part.endIndex != value.endIndex {
                output += "\n[Continue at page \(number), offset \(start + remaining).]"
                break
            }
            remaining -= part.count
        }
        return [["type": "text", "text": output]]
    }

    private func render(_ page: PDFPage) throws -> AgentImage {
        guard let ref = page.pageRef else { throw AgentFailure("Cannot render the PDF page.") }
        let box = ref.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else {
            throw AgentFailure("Invalid PDF page size.")
        }
        let rotated = ref.rotationAngle % 180 != 0
        let edge = max(box.width, box.height)
        let width = max(1, Int((rotated ? box.height : box.width) / edge * 1560))
        let height = max(1, Int((rotated ? box.width : box.height) / edge * 1560))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw AgentFailure("Cannot render the PDF page.") }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(target)
        ctx.concatenate(ref.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(ref)
        guard let image = ctx.makeImage() else { throw AgentFailure("Cannot render the PDF page.") }
        return try AgentImage(image, filename: url.lastPathComponent)
    }
}
