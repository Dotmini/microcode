import XCTest
import PDFKit
@testable import MicroCodeAgentKit

/// Production-hardening coverage for the document engine (ZIP packaging, XML safety, Word page
/// numbering, PDF metadata, oversized content) and the Live Preview URL extractor.
final class OfficialDocumentHardeningTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("microcode-doc-hardening-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    // MARK: - Helpers

    private func run(_ exe: String, _ args: [String]) throws -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    private func zipEntry(_ archive: URL, _ entry: String) throws -> String {
        try run("/usr/bin/unzip", ["-p", archive.path, entry]).output
    }

    // MARK: - ZIP writer

    func testCRC32MatchesStandardCheckValue() {
        XCTAssertEqual(MinimalZipWriter.crc32(Data("123456789".utf8)), 0xCBF43926)
        XCTAssertEqual(MinimalZipWriter.crc32(Data()), 0)
    }

    func testZipWriterProducesArchiveThatUnzipValidates() throws {
        var zip = MinimalZipWriter()
        let thai = String(repeating: "บันทึกข้อความ ส่วนราชการ กองเทคโนโลยีสารสนเทศ ", count: 200)
        try zip.addFile(path: "a/compressible.txt", string: thai)
        try zip.addFile(path: "tiny.txt", string: "x")
        XCTAssertThrowsError(try zip.addFile(path: "tiny.txt", string: "dup"))

        let url = tempDir.appendingPathComponent("t.zip")
        try zip.finalize().write(to: url)
        XCTAssertEqual(try run("/usr/bin/unzip", ["-tqq", url.path]).status, 0)
        XCTAssertEqual(try zipEntry(url, "a/compressible.txt"), thai)
        XCTAssertEqual(try zipEntry(url, "tiny.txt"), "x")

        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber).intValue
        XCTAssertLessThan(size, thai.utf8.count / 4, "Repetitive content must be DEFLATE-compressed")
    }

    // MARK: - DOCX

    func testDOCXStripsIllegalXMLControlCharacters() throws {
        XCTAssertEqual(OfficialDocumentDOCXExporter.sanitizeXMLText("a\u{0001}b\u{000B}c\td\ne"), "abc\td\ne")

        let md = "## สรุป\n\nข้อมูลที่วางมาจาก Excel\u{0001}มีอักขระควบคุม\u{0008}ปนอยู่\n\n| รายการ | ยอด |\n|---|---:|\n| ค่า\u{000C}บริการ | 1,000 |"
        let url = tempDir.appendingPathComponent("control.docx")
        try OfficialDocumentDOCXExporter.export(markdown: md, options: OfficialDocumentOptions(template: .corporateReport, title: "ทดสอบ"), to: url)

        XCTAssertEqual(try run("/usr/bin/unzip", ["-tqq", url.path]).status, 0)
        let xml = try zipEntry(url, "word/document.xml")
        XCTAssertFalse(xml.unicodeScalars.contains { $0.value < 0x20 && ![0x9, 0xA, 0xD].contains($0.value) })
        XCTAssertTrue(xml.contains("มีอักขระควบคุม"))
        // Must be well-formed XML, otherwise Word refuses to open the file.
        XCTAssertNoThrow(try XMLDocument(xmlString: xml, options: []))
    }

    func testThaiGovDOCXHasSarabanPageNumberHeaderFromPageTwo() throws {
        let url = tempDir.appendingPathComponent("gov.docx")
        let opts = OfficialDocumentOptions(
            template: .thaiGovMemo,
            title: "ขออนุมัติงบประมาณ",
            organization: "กองเทคโนโลยีสารสนเทศ",
            documentNumber: "อว 0601/248",
            classification: "ด่วนที่สุด",
            signatoryName: "นายสมชาย วัฒนากูล",
            thaiNumerals: true
        )
        try OfficialDocumentDOCXExporter.export(markdown: "ด้วยกองเทคโนโลยีสารสนเทศมีความประสงค์ขออนุมัติงบประมาณ", options: opts, to: url)

        let doc = try zipEntry(url, "word/document.xml")
        XCTAssertTrue(doc.contains("<w:titlePg/>"), "Page 1 must not show a page number")
        XCTAssertTrue(doc.contains("w:type=\"first\""))

        let header = try zipEntry(url, "word/header1.xml")
        XCTAssertTrue(header.contains("PAGE \\* ThaiArabic"), "Thai numerals option must format the page field as Thai digits")
        XCTAssertTrue(header.contains("ด่วนที่สุด"))
        XCTAssertTrue(header.contains("<w:jc w:val=\"center\"/>"))

        let core = try zipEntry(url, "docProps/core.xml")
        XCTAssertTrue(core.contains("<dc:title>ขออนุมัติงบประมาณ</dc:title>"))
        XCTAssertTrue(core.contains("นายสมชาย วัฒนากูล"))
        // unzip treats "[...]" as a glob character class, so the literal bracket must be escaped.
        let contentTypes = try zipEntry(url, "\\[Content_Types].xml")
        XCTAssertTrue(contentTypes.contains("/word/header1.xml"))
        XCTAssertTrue(contentTypes.contains("/docProps/core.xml"))
        for part in [doc, header, core, contentTypes, try zipEntry(url, "word/_rels/document.xml.rels")] {
            XCTAssertNoThrow(try XMLDocument(xmlString: part, options: []))
        }
    }

    func testCorporateDOCXHasPageXofYFooter() throws {
        let url = tempDir.appendingPathComponent("corp.docx")
        try OfficialDocumentDOCXExporter.export(
            markdown: "## Summary\n\nQuarterly results.",
            options: OfficialDocumentOptions(template: .corporateReport, title: "Q4 Report", organization: "Dotmini Software", language: "en"),
            to: url
        )
        let footer = try zipEntry(url, "word/footer1.xml")
        XCTAssertTrue(footer.contains(" PAGE "))
        XCTAssertTrue(footer.contains(" NUMPAGES "))
        XCTAssertTrue(footer.contains("Page "))
        XCTAssertTrue(footer.contains("Dotmini Software"))
        XCTAssertNoThrow(try XMLDocument(xmlString: footer, options: []))
    }

    func testDOCXProportionalColumnWidthsSumExactlyAndFavorLongColumns() {
        let headers = ["ลำดับ", "รายละเอียดสินค้าและบริการ", "จำนวน", "ราคา (บาท)"]
        let rows = [["1", "แพลตฟอร์ม MicroCode Enterprise License สำหรับทีมวิศวกร 25 ที่นั่ง", "25", "300,000.00"]]
        let widths = OfficialDocumentDOCXExporter.proportionalColumnWidths(headers: headers, rows: rows, totalWidth: 9638)
        XCTAssertEqual(widths.count, 4)
        XCTAssertEqual(widths.reduce(0, +), 9638)
        XCTAssertGreaterThan(widths[1], widths[0] * 2, "Description column must be widest")
        XCTAssertTrue(widths.allSatisfy { $0 >= 300 })
    }

    // MARK: - PDF

    func testPDFEmbedsDocumentMetadata() throws {
        let url = tempDir.appendingPathComponent("meta.pdf")
        try OfficialDocumentPDFRenderer.render(
            markdown: "## ภาพรวม\n\nเนื้อหา",
            options: OfficialDocumentOptions(template: .corporateReport, title: "รายงานผู้บริหาร Q4", subtitle: "Executive Audit", organization: "Dotmini", signatoryName: "นายกิตติพงษ์ สุขสวัสดิ์"),
            to: url
        )
        let attrs = try XCTUnwrap(PDFDocument(url: url)?.documentAttributes)
        XCTAssertEqual(attrs[PDFDocumentAttribute.titleAttribute] as? String, "รายงานผู้บริหาร Q4")
        XCTAssertEqual(attrs[PDFDocumentAttribute.authorAttribute] as? String, "นายกิตติพงษ์ สุขสวัสดิ์")
        XCTAssertEqual(attrs[PDFDocumentAttribute.creatorAttribute] as? String, "MicroCode Official Document Engine")
    }

    func testOversizedTableRowAndCodeBlockPaginateWithoutLosingText() throws {
        let hugeCell = String(repeating: "รายละเอียดข้อกำหนดทางเทคนิคของระบบที่ต้องส่งมอบตามสัญญา ", count: 160) + "ENDOFCELL"
        let hugeCode = (1...140).map { "let line\($0) = compute(\($0))" }.joined(separator: "\n") + "\n// ENDOFCODE"
        let md = """
        ## ข้อกำหนด

        | ข้อ | รายละเอียด |
        |---|---|
        | 1 | สั้น |
        | 2 | \(hugeCell) |
        | 3 | AFTERHUGE |

        ```swift
        \(hugeCode)
        ```
        """
        let url = tempDir.appendingPathComponent("oversized.pdf")
        let pages = try OfficialDocumentPDFRenderer.render(markdown: md, options: OfficialDocumentOptions(template: .corporateReport, title: "TOR"), to: url)
        XCTAssertGreaterThanOrEqual(pages, 3)

        let doc = try XCTUnwrap(PDFDocument(url: url))
        let allText = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(allText.contains("ENDOFCELL"), "Oversized row text must not be clipped")
        XCTAssertTrue(allText.contains("AFTERHUGE"), "Rows after an oversized row must still render")
        XCTAssertTrue(allText.contains("ENDOFCODE"), "Long code blocks must paginate, not run off the page")
    }

    func testRejectsOversizedInputWithClearError() {
        let tooBig = String(repeating: "a", count: OfficialDocumentLimits.maxMarkdownBytes + 1)
        let url = tempDir.appendingPathComponent("big.pdf")
        XCTAssertThrowsError(try OfficialDocumentPDFRenderer.render(markdown: tooBig, options: OfficialDocumentOptions(), to: url)) { error in
            guard case OfficialDocumentError.contentTooLarge = error else {
                return XCTFail("Expected contentTooLarge, got \(error)")
            }
        }
        XCTAssertThrowsError(try OfficialDocumentDOCXExporter.export(markdown: tooBig, options: OfficialDocumentOptions(), to: tempDir.appendingPathComponent("big.docx")))
    }

    // MARK: - Live Preview URL extraction

    func testPreviewIgnoresProxyVariablesAndConnectionFailures() {
        XCTAssertNil(LiveServerURLExtractor.extract(from: "HTTP_PROXY=http://127.0.0.1:52081\nhttps_proxy=http://127.0.0.1:52081\nALL_PROXY=socks5://127.0.0.1:52082"))
        XCTAssertNil(LiveServerURLExtractor.extract(from: "curl: (7) Failed to connect to 127.0.0.1 port 4186 after 0 ms: Connection refused"))
        XCTAssertNil(LiveServerURLExtractor.extract(from: "MicroCode bridge http://127.0.0.1:8471 ready\nollama http://127.0.0.1:11434"))

        let mixed = """
        http_proxy=http://127.0.0.1:52081
        2026/12/10 17:08:01 sre-console listening on http://127.0.0.1:4186
        """
        XCTAssertEqual(LiveServerURLExtractor.extract(from: mixed)?.port, 4186)
    }

    func testPreviewDetectsCommonDevServerBanners() {
        let vite = "\u{1B}[32m  VITE v6.0.0\u{1B}[0m  ready in 312 ms\n\n  \u{1B}[1m➜\u{1B}[0m  Local:   http://localhost:5173/\n"
        XCTAssertEqual(LiveServerURLExtractor.extract(from: vite)?.absoluteString, "http://localhost:5173/")
        XCTAssertEqual(LiveServerURLExtractor.extract(from: "Serving HTTP on 0.0.0.0 port 8000 (http://0.0.0.0:8000/) ...")?.absoluteString, "http://127.0.0.1:8000/")
        // A server whose banner mentions a reverse proxy is still a real server (old filter dropped this line).
        XCTAssertEqual(LiveServerURLExtractor.extract(from: "caddy reverse_proxy listening on :8080")?.port, 8080)
    }
}
