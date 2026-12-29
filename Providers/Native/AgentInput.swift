import Foundation
import CoreGraphics
import UniformTypeIdentifiers
import ImageIO

struct AgentImage: Sendable {
    let mime: String
    let base64: String
}

struct AgentInput: Sendable {
    var text = ""
    var images: [AgentImage] = []
    static let maxBytes = 20 * 1024 * 1024
    static let maxText = 150_000

    /// A file never becomes a path in a prompt. Read explicitly selected
    /// documents locally; a CLI needs no filesystem tool to view their contents.
    init(_ request: AgentRequest) throws {
        if request.temporary && !request.history.isEmpty {
            let recent = request.history.filter { !$0.isError }.suffix(20).map {
                "\($0.role.rawValue): \($0.text)"
            }.joined(separator: "\n\n")
            text = "Previous turns in this temporary chat:\n" + String(recent.suffix(50_000)) + "\n\nCurrent message:\n"
        }
        text += request.text
        var remaining = Self.maxBytes
        for url in request.files {
            guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else { throw AgentFailure("Choose local files.") }
            let scope = url.startAccessingSecurityScopedResource()
            defer { if scope { url.stopAccessingSecurityScopedResource() } }
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard properties.isRegularFile == true, let size = properties.fileSize else {
                throw AgentFailure("Choose individual readable files.")
            }
            guard size <= remaining else { throw AgentFailure("Use up to 20 MB of files per message.") }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: size + 1) ?? Data()
            guard data.count == size else { throw AgentFailure("The file changed while being read. Try again.") }
            remaining -= size
            let type = UTType(filenameExtension: url.pathExtension)
            let name = url.lastPathComponent.replacingOccurrences(of: "\n", with: " ")
            if type?.conforms(to: .image) == true && type != .svg {
                try appendImage(data, filename: name)
            } else if type == .pdf {
                try appendPDF(data, filename: name)
            } else if let content = Self.documentText(data) {
                try appendText(content, filename: name)
            } else {
                throw AgentFailure("Can’t read \(name). Attach an image, PDF or text file instead.")
            }
        }
        if !images.isEmpty && request.model?.supportsImages == false {
            throw AgentFailure("This model doesn’t support images. Choose a model with image input.")
        }
        if request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text += "\nDescribe the attached material."
        }
        if text.count > Self.maxText { throw AgentFailure("The message and documents are too long. Send a smaller excerpt.") }
        guard images.count <= 12, images.reduce(0, { $0 + $1.base64.count }) <= 28 * 1024 * 1024 else {
            throw AgentFailure("Attach fewer or smaller images.")
        }
    }

    private static func documentText(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            return String(data: data, encoding: .utf16)
        }
        guard !data.contains(0), let string = String(data: data, encoding: .utf8) else { return nil }
        return string
    }

    private mutating func appendText(_ content: String, filename: String) throws {
        guard content.utf8.count <= Self.maxText * 4, text.count + content.count <= Self.maxText else {
            throw AgentFailure("\(filename) is too long. Try a shorter excerpt.")
        }
        text += "\n\n--- Attached document: " + filename + " ---\n" + content + "\n--- End of document ---"
    }

    private mutating func appendImage(_ data: Data, filename: String) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw AgentFailure("Couldn’t open \(filename) as an image.") }
        try appendRaster(image, filename: filename)
    }

    private mutating func appendRaster(_ image: CGImage, filename: String) throws {
        guard images.count < 12 else { throw AgentFailure("Use up to 12 images, including scanned pages.") }
        let bytes = NSMutableData()
        let lossless = image.width * image.height < 1_000_000
        let type: UTType = lossless ? .png : .jpeg
        guard let output = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else {
            throw AgentFailure("Couldn’t convert \(filename).")
        }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw AgentFailure("Couldn’t convert \(filename).") }
        text += "\n[Image \(images.count + 1): \(filename)]"
        images.append(AgentImage(mime: lossless ? "image/png" : "image/jpeg", base64: bytes.base64EncodedString()))
    }

    private mutating func appendPDF(_ data: Data, filename: String) throws {
        guard let source = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(source),
              doc.isUnlocked, doc.numberOfPages > 0 else {
            throw AgentFailure("Can’t open \(filename). Check whether the PDF is protected.")
        }
        guard doc.numberOfPages <= 12 - images.count else {
            throw AgentFailure("Attach an excerpt of up to \(12 - images.count) PDF pages.")
        }
        for index in 1...doc.numberOfPages {
            try autoreleasepool {
                guard let page = doc.page(at: index) else { throw AgentFailure("Can’t read page \(index).") }
                let rect = page.getBoxRect(.cropBox)
                guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite else {
                    throw AgentFailure("Invalid PDF page size.")
                }
                let factor = 1560 / max(rect.width, rect.height)
                let rotated = page.rotationAngle % 180 != 0
                let width = max(1, Int((rotated ? rect.height : rect.width) * factor))
                let height = max(1, Int((rotated ? rect.width : rect.height) * factor))
                guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                    throw AgentFailure("Can’t render \(filename).")
                }
                let target = CGRect(x: 0, y: 0, width: width, height: height)
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.fill(target)
                ctx.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
                ctx.drawPDFPage(page)
                guard let image = ctx.makeImage() else { throw AgentFailure("Can’t render \(filename).") }
                try appendRaster(image, filename: "\(filename) · page \(index)")
            }
        }
    }
}
