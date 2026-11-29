import Foundation
import CoreGraphics
import ImageIO

extension RoundTrip {
    static func checkAttachments() async throws {
        let sample = Data("添付の本文です。".utf8)
        func line(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        let def = try line(["filename": "資料.txt"])
        let rows = try [
            line(["kind":"header","schema":2]),
            line(["kind":"attachment","id":"A1","parent_candidate":"AbC","path":"a/default/files/AbC/A1","candidate_base64":sample.base64EncodedString(),
                  "source_base64":Data("元データ".utf8).base64EncodedString()]),
            line(["kind":"item","id":"ABC","status":"recovered","details":[:]]),
            line(["kind":"definition","id":"a1","parent_candidate":"abc","path":"a/default/files/AbC/a1.def","source_base64":Data(def.utf8).base64EncodedString()]),
            line(["kind":"icon","parent_candidate":"abc","id":"A1"]),
            line(["kind":"attachment","id":"A2","parent_candidate":"abc","source_base64":sample.base64EncodedString()]),
            line(["kind":"item","id":"B","status":"recovered","details":[:]]),
            line(["kind":"item","id":"b","status":"recovered","details":[:]]),
            line(["kind":"attachment","id":"B1","parent_candidate":"B","candidate_base64":sample.base64EncodedString()]),
            line(["kind":"attachment","id":"Z1","parent_candidate":"Z","candidate_base64":""]),
            line(["kind":"summary","summary":[:]])
        ]
        let data = Data((rows.joined(separator: "\n")+"\n").utf8)
        let doc = try VaultDocument(data)
        let entry = doc.entries[0]
        let linked = doc.linkedAttachments[entry.id] ?? []
        require(doc.linkedAttachments.count == 1 && linked.count == 2, "親が一意の添付のみを関連付け")
        require(linked[0].name == "資料.txt" && linked[1].name == "A2", "添付名")
        require(doc.previewRecord(linked[1], for: entry) == nil && doc.previewRecord(linked[0], for: doc.entries[1]) == nil, "候補なし・別の親")
        guard let record = doc.previewRecord(linked[0], for: entry) else { fatalError("候補行がありません") }
        guard case .text(let actual) = await AttachmentRenderer(record: record).page(1).content else { fatalError("テキスト") }
        let unchanged = try doc.serialized()
        require(Data(actual.utf8) == sample && unchanged == data, "閲覧した候補と未変更の保管庫")
        func renderer(_ bytes: Data) throws -> AttachmentRenderer {
            AttachmentRenderer(record: Data(try line(["candidate_base64":bytes.base64EncodedString()]).utf8))
        }
        let missing = AttachmentRenderer(record: Data(#"{"source_base64":"YWJj"}"#.utf8))
        guard case .notice = await missing.page(1).content,
              case .notice = await AttachmentRenderer(record: Data(#"{"candidate_base64":"!!!!"}"#.utf8)).page(1).content,
              case .notice = try await renderer(Data()).page(1).content else { fatalError("候補なし・破損・空ファイル") }
        guard case .bytes(let hex) = try await renderer(Data([0,255,1])).page(1).content else { fatalError("バイナリ") }
        require(hex.contains("00 FF 01"), "16進表示")
        let longText = "a" + String(repeating: "界", count: 12000)
        guard case .text(let prefix) = try await renderer(Data(longText.utf8)).page(1).content else { fatalError("長い UTF-8") }
        require(longText.hasPrefix(prefix) && prefix.utf8.count <= 32768, "文字境界")

        let badBoundary = Data(repeating: 65, count: 32767) + Data([255, 65])
        guard case .bytes = try await renderer(badBoundary).page(1).content else { fatalError("不正な UTF-8") }

        let bitmap = CGContext(data:nil,width:12,height:8,bitsPerComponent:8,bytesPerRow:0,
                               space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        bitmap.setFillColor(gray:0.4,alpha:1)
        bitmap.fill(CGRect(x:0,y:0,width:12,height:8))
        let png = NSMutableData()
        let dest = CGImageDestinationCreateWithData(png,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(dest,bitmap.makeImage()!,nil)
        require(CGImageDestinationFinalize(dest),"PNG生成")
        guard case .image(let image) = try await renderer(png as Data).page(1).content else { fatalError("画像表示") }
        require(image.width > 0 && image.height > 0,"画像寸法")

        let pdf = NSMutableData()
        var box = CGRect(x:0,y:0,width:100,height:120)
        let context = CGContext(consumer: CGDataConsumer(data:pdf)!,mediaBox:&box,nil)!
        for shade in [CGFloat(0.2), CGFloat(0.8)] {
            context.beginPDFPage(nil)
            context.setFillColor(gray:shade,alpha:1)
            context.fill(box)
            context.endPDFPage()
        }
        context.closePDF()
        let viewer = try renderer(pdf as Data)
        let first = await viewer.page(1), second = await viewer.page(2)
        guard case .image(let one) = first.content, case .image(let two) = second.content else { fatalError("PDF ページ表示") }
        let badPage = await viewer.page(3)
        require(badPage.pageCount == 2, "ページエラー後の移動")
        require(first.pageCount == 2 && second.pageCount == 2 && one.height == 1800 &&
                (one.dataProvider!.data! as Data) != (two.dataProvider!.data! as Data), "別々の PDF ページ")
    }
}
