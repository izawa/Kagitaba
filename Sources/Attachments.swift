import Foundation
import Darwin
import CoreGraphics
import ImageIO

struct VaultAttachment: Identifiable, Equatable {
    enum Source { case vault, candidate, missing, invalid }

    let id: Int                 // 行番号。添付 UUID が重複しても各行を保持する。
    let name: String
    let source: Source
    var hasCandidate: Bool { source == .candidate }
    var available: Bool { source == .vault || hasCandidate }

    var suggestedName: String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let clean = name.components(separatedBy: forbidden).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return ["", ".", ".."].contains(clean) ? "添付ファイル" : clean
    }

    var exportWarning: String {
        let warning = "書き出したファイルは、保管庫の暗号化で守られません。同期するフォルダに保存すると、ほかの機器にも複製されることがあります。使い終えたら、要らないファイルを削除してください。"
        return hasCandidate ? warning + "\n\nこのファイルは 1Password から移したときの復号候補で、元のファイルと同じかは確かめていません。" : warning
    }
}

/// 選んだ時点で行を作り、下書きにはパスを残さない。容量の検査にも同じ行を使う。
struct PendingAttachment: Identifiable {
    let id: String
    let name: String
    let line: Data
    let parent: String

    init(name: String, data: Data, parent: String, id: String = VaultDocument.makeID()) throws {
        guard data.count <= AttachmentFile.limit else { throw VaultError.attachmentLimit }
        self.id = id
        self.name = name
        self.parent = parent
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        line = try encoder.encode(["kind": "attachment", "parent_candidate": parent, "id": id,
                                   "vault_filename": name, "vault_data_base64": data.base64EncodedString()])
    }
}

enum AttachmentFile {
    static let limit = 4 * 1024 * 1024

    static func read(_ url: URL, parent: String) async throws -> PendingAttachment {
        let data = try VaultFile.read(at: AT_FDCWD, name: url.path, limit: limit, exceeded: .attachmentLimit)
        return try PendingAttachment(name: url.lastPathComponent, data: data, parent: parent)
    }

    static func export(_ record: Data, to url: URL) async throws {
        guard let data = try? VaultCodec.transform(5, record) else { throw VaultError.attachmentData }
        try writeNewFile(at: url) { try $0.write(contentsOf: data) }
    }

    /// 平文を書く前に、作ったファイルが引き継いだ ACL を調べる。失敗したら、同じファイルが残っている場合だけ消す。
    /// Kagitaba がロックファイルや一時ファイルに使う名前には書かない（保存のときに消されたり、保存を妨げたりする）。
    static func writeNewFile(at url: URL, write: (FileHandle) throws -> Void) throws {
        guard !VaultFile.isReserved(url.lastPathComponent) else { throw VaultError.reservedName }
        let path = url.path
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == EEXIST ? VaultError.exists : VaultError.write }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw VaultError.write }
        do {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, fchmod(fd, 0o600) == 0 else { throw VaultError.write }
            guard !VaultFile.aclAllows(fd) else { throw VaultError.attachmentACL }
            // 書き込み用の記述子を閉じるときに失敗しても、元の記述子でファイルを空にできる。
            let writer = fcntl(fd, F_DUPFD_CLOEXEC, 0)
            guard writer >= 0 else { throw VaultError.write }
            let file = FileHandle(fileDescriptor: writer, closeOnDealloc: true)
            try write(file)
            try file.close()
        } catch {
            _ = ftruncate(fd, 0)
            var current = stat()
            if lstat(path, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino {
                guard unlink(path) == 0 else { throw VaultError.write }
            }
            throw error as? VaultError ?? .write
        }
    }
}

struct AttachmentIndex {
    private struct Metadata: Decodable {
        let parent: String?
        let uuid: String?
        let path: String?
        let filename: String?
        let source: VaultAttachment.Source
        enum CodingKeys: String, CodingKey {
            case path, parent = "parent_candidate", uuid = "id", candidate = "candidate_base64", issues
            case filename = "vault_filename", data = "vault_data_base64"
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let issues = try values.decodeIfPresent([String].self, forKey: .issues)
            parent = issues?.contains("attachment_parent_unresolved") == true ? nil : try values.decodeIfPresent(String.self, forKey: .parent)
            path = try values.decodeIfPresent(String.self, forKey: .path)
            uuid = try values.decodeIfPresent(String.self, forKey: .uuid)
            filename = try? values.decode(String.self, forKey: .filename)
            // キーの有無で判定する。null や片方だけの行を移行元の候補として開かない。
            if values.contains(.filename) || values.contains(.data) {
                source = filename?.isEmpty == false && !values.contains(.candidate) && values.contains(.data)
                    && (try? values.decodeNil(forKey: .data)) == false ? .vault : .invalid
            } else {
                source = values.contains(.candidate) && (try? values.decodeNil(forKey: .candidate)) == false ? .candidate : .missing
            }
        }
    }
    private struct Definition: Decodable { let path, parent_candidate, id, source_base64: String? }

    private var records: [(line: Int, parent: String, uuid: String?, directory: String?, filename: String?, source: VaultAttachment.Source)] = []
    private var names: [[String]: String] = [:]

    private func directory(_ path: String?) -> String? {
        guard let path, let slash = path.lastIndex(of: "/") else { return nil }
        return String(path[..<slash])
    }

    mutating func register(line: Data, index: Int) {
        guard let meta = try? JSONDecoder().decode(Metadata.self, from: line),
              let parent = meta.parent, !parent.isEmpty else { return }
        records.append((index, parent.uppercased(), meta.uuid, directory(meta.path), meta.filename, meta.source))
    }

    mutating func registerDefinition(_ line: Data) {
        guard line.count <= 128 * 1024, let record = try? JSONDecoder().decode(Definition.self, from: line),
              let parent = record.parent_candidate, let uuid = record.id, let encoded = record.source_base64,
              let data = Data(base64Encoded: encoded),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        for field in ["originalFilename", "filename", "fileName", "name", "title"] {
            if let name = object[field] as? String, !name.isEmpty {
                guard let dir = directory(record.path) else { return }
                let key = [dir, parent.uppercased(), uuid.uppercased()]
                let label = String(name.prefix(200)).components(separatedBy: .controlCharacters).joined(separator: " ")
                if let old = names[key], old != label { names[key] = "" } else { names[key] = label }
                break
            }
        }
    }

    func linked(to entries: [Entry]) -> [Int: [VaultAttachment]] {
        let parents = Dictionary(grouping: entries, by: { $0.uuid.uppercased() })
        var result: [Int: [VaultAttachment]] = [:]
        for record in records {
            guard let matches = parents[record.parent], matches.count == 1, let parent = matches.first else { continue }
            let label = record.directory.flatMap { dir in record.uuid.flatMap { names[[dir, record.parent, $0.uppercased()]] } }
            let fallback = record.uuid.flatMap { $0.isEmpty ? nil : $0 } ?? "添付ファイル"
            let name = (record.filename ?? label).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            result[parent.id, default: []].append(VaultAttachment(id: record.line, name: name, source: record.source))
        }
        return result
    }
}

enum CandidateContent {
    case image(CGImage)
    case text(String)
    case bytes(String)
    case notice(String)
}

struct CandidatePage {
    let content: CandidateContent
    let caption: String
    var pageCount = 1
}

// 描画と Base64 のデコードを UI スレッド外で行う。ファイル URL は使用しない。
actor AttachmentRenderer {
    private var record: Data
    private var pdf: CGPDFDocument?
    init(record: Data) { self.record = record }

    func page(_ number: Int) -> CandidatePage {
        if Task.isCancelled { return notice("表示を中止しました。") }
        if let pdf { return render(pdf, number) }
        let data: Data
        do { data = try VaultCodec.transform(4, record) }
        catch { return notice("添付のデータがないか、形式またはサイズが表示範囲外です。") }
        record = Data()
        if Task.isCancelled { return notice("表示を中止しました。") }
        if data.isEmpty { return notice("空のファイルです。") }
        if data.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: data as CFData),
           let doc = CGPDFDocument(provider), doc.isUnlocked, doc.numberOfPages > 0 {
            if Task.isCancelled { return notice("表示を中止しました。") }
            pdf = doc
            return render(doc, number)
        }
        if Task.isCancelled { return notice("表示を中止しました。") }
        if let image = thumbnail(data) {
            return CandidatePage(content: .image(image), caption: "画像")
        }
        if Task.isCancelled { return notice("表示を中止しました。") }
        let length = min(data.count, 32 * 1024)
        // 文字境界をまたぐ場合は、後続バイトでその文字が完成することを確かめる。
        for extra in 0...min(3, data.count - length) {
            guard let decoded = String(data: data.prefix(length + extra), encoding: .utf8) else { continue }
            let text = extra == 0 ? decoded : String(decoded.unicodeScalars.dropLast())
            if text.unicodeScalars.allSatisfy({ $0.value >= 32 && !(127...159).contains($0.value) || "\r\n\t".unicodeScalars.contains($0) }) {
                return CandidatePage(content: .text(text), caption: length < data.count ? "テキスト・先頭 32 KiB" : "テキスト")
            }
            break
        }
        let chunk = Array(data.prefix(512))
        let dump = stride(from: 0, to: chunk.count, by: 16).map { offset in
            let line = chunk[offset..<min(offset + 16, chunk.count)]
            return String(format: "%04X   ", offset) + line.map { String(format: "%02X", $0) }.joined(separator: " ")
        }.joined(separator: "\n")
        return CandidatePage(content: .bytes(dump), caption: "バイナリ・\(data.count) バイト中の先頭 \(chunk.count) バイト")
    }

    private func notice(_ text: String) -> CandidatePage { CandidatePage(content: .notice(text), caption: "") }

    private func thumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "com.compuserve.gif", "public.tiff", "public.heic", "public.heif", "com.microsoft.bmp"].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = props[kCGImagePropertyPixelWidth as String] as? Int,
              let height = props[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0, width <= 64_000_000 / height else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1800
        ] as CFDictionary)
    }

    private func render(_ pdf: CGPDFDocument, _ number: Int) -> CandidatePage {
        func failed(_ text: String) -> CandidatePage {
            CandidatePage(content: .notice(text), caption: "PDF", pageCount: pdf.numberOfPages)
        }
        guard !Task.isCancelled else { return notice("表示を中止しました。") }
        guard let page = pdf.page(at: number) else { return failed("このページを読み取れません。") }
        let box = page.getBoxRect(.cropBox)
        let rotated = page.rotationAngle % 180 != 0
        let w = rotated ? box.height : box.width
        let h = rotated ? box.width : box.height
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return failed("PDF のページサイズを読み取れません。") }
        let longest = max(w, h)
        let width = max(1, Int(w / longest * 1800))
        let height = max(1, Int(h / longest * 1800))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return failed("PDF を表示できません。") }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: frame, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return failed("PDF を表示できません。") }
        return CandidatePage(content: .image(image), caption: "PDF", pageCount: pdf.numberOfPages)
    }
}
