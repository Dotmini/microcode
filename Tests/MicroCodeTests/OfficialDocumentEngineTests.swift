import XCTest
import PDFKit
@testable import MicroCodeAgentKit

final class OfficialDocumentEngineTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("microcode-doc-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testThaiDigitConversionSkipsInlineCode() {
        let input = "คำนวณจาก `q4_2569_incidents.csv` จำนวน 12 เหตุการณ์ ค่าเฉลี่ย 99.926%"
        let converted = OfficialDocumentParser.toThaiDigits(input)
        XCTAssertTrue(converted.contains("`q4_2569_incidents.csv`"), "Inline code digits must stay Arabic")
        XCTAssertTrue(converted.contains("จำนวน ๑๒ เหตุการณ์"))
        XCTAssertTrue(converted.contains("๙๙.๙๒๖%"))
    }

    func testTemplateAutoDetectionForThaiGovAndCorporate() {
        XCTAssertEqual(
            OfficialDocumentTemplate.resolve(nil, markdown: "บันทึกข้อความ ส่วนราชการ กรมบัญชีกลาง", title: ""),
            .thaiGovMemo
        )
        XCTAssertEqual(
            OfficialDocumentTemplate.resolve(nil, markdown: "ที่ กค 0401/12 ส่วนราชการ ขอแสดงความนับถือ", title: "ขอเชิญประชุม"),
            .thaiGovExternal
        )
        XCTAssertEqual(
            OfficialDocumentTemplate.resolve(nil, markdown: "อาศัยอำนาจตามความในมาตรา 12", title: "ประกาศ สำนักเทคโนโลยีสารสนเทศ"),
            .thaiGovAnnouncement
        )
        XCTAssertEqual(
            OfficialDocumentTemplate.resolve(nil, markdown: "รายการสินค้าและบริการ", title: "ใบเสนอราคา"),
            .corporateInvoice
        )
        XCTAssertEqual(
            OfficialDocumentTemplate.resolve("gov_memo"),
            .thaiGovMemo
        )
        XCTAssertEqual(
            OfficialDocumentTemplate.resolve("quotation"),
            .corporateInvoice
        )
    }

    func testAllEightTemplatesRenderValidPDFsAndDOCXs() throws {
        let sampleBody = """
        ## 1. สรุปภาพรวม

        เอกสารฉบับนี้จัดทำขึ้นเพื่อทดสอบความถูกต้องของโครงสร้างเอกสารทางการทั้งแบบราชการและแบบเอกชน โดยอ้างอิงข้อมูลจาก `audit_2569.csv`

        :::kpi
        MTTR เฉลี่ย | 57.0 นาที | เป้าหมาย P1 ≤ 45 นาที
        SLA Uptime | 99.926% | เป้าหมาย 99.95%
        งบประมาณใช้จริง | 13,520,000 บาท | 98.69% ของแผน
        :::

        ## 2. ตารางเปรียบเทียบ 6 คอลัมน์

        | ฝ่าย | แผน (บาท) | ใช้จริง (บาท) | ผลต่าง (บาท) | ร้อยละ | คะแนน |
        |---|---:|---:|---:|---:|---:|
        | ฝ่ายโครงสร้างพื้นฐานไอที | 4,200,000 | 4,485,000 | +285,000 | 106.79% | 91.5 |
        | ฝ่ายความมั่นคงปลอดภัยไซเบอร์ | 3,100,000 | 2,940,000 | -160,000 | 94.84% | 97.2 |
        | ฝ่ายการเงินและบัญชี | 2,450,000 | 2,390,000 | -60,000 | 97.55% | 95.8 |
        | **รวมทั้งสิ้น** | **9,750,000** | **9,815,000** | **+65,000** | **100.67%** | **94.8** |

        > หมายเหตุ: ตัวเลขทุกช่องคำนวณจากข้อมูลจริงโดยไม่มีการประมาณค่า

        :::totals
        รวมเป็นเงิน (Subtotal) | 120,000.00
        ภาษีมูลค่าเพิ่ม 7% (VAT) | 8,400.00
        **ยอดรวมสุทธิ (Grand Total)** | **128,400.00 บาท**
        WORDS: ตัวอักษร: (หนึ่งแสนสองหมื่นแปดพันสี่ร้อยบาทถ้วน)
        :::
        """

        for template in OfficialDocumentTemplate.allCases {
            let opts = OfficialDocumentOptions(
                template: template,
                title: template.isThaiGovernment ? "ขออนุมัติแผนปรับปรุงระบบโครงสร้างพื้นฐานไอที" : "รายงานสรุปผลการดำเนินงานไตรมาส 4/2569",
                subtitle: template == .corporateInvoice ? "QUOTATION" : "Official Document Verification",
                organization: template.isThaiGovernment ? "กองเทคโนโลยีสารสนเทศ สำนักงานปลัดกระทรวง" : "บริษัท ดอทมินิ ซอฟต์แวร์ จำกัด",
                orgAddress: "123 ถนนพระราม 9 แขวงห้วยขวาง เขตห้วยขวาง กรุงเทพมหานคร 10310",
                orgContact: "โทร. 0 2123 4567  อีเมล contact@example.th",
                taxId: template.isThaiGovernment ? nil : "0105568001234",
                documentNumber: template.isThaiGovernment ? "อว 0601/124" : "DOC-2569-0042",
                documentDate: "10 ธันวาคม 2569",
                sender: "ฝ่ายวิศวกรรมระบบ",
                recipient: template.isThaiGovernment ? "ผู้อำนวยการสำนักเทคโนโลยีสารสนเทศ" : "คณะกรรมการบริหาร",
                reference: "แผนแม่บทเทคโนโลยีสารสนเทศ พ.ศ. 2569",
                attachments: "รายละเอียดงบประมาณ จำนวน 1 ชุด",
                classification: template.isThaiGovernment ? "ด่วนที่สุด" : "CONFIDENTIAL",
                signatoryName: "นายสมชาย วัฒนากูล",
                signatoryTitle: template.isThaiGovernment ? "ผู้อำนวยการกองเทคโนโลยีสารสนเทศ" : "กรรมการผู้จัดการ",
                countersignName: template == .corporateInvoice ? "นางสาววิภาดา ศรีสุข" : nil,
                countersignTitle: template == .corporateInvoice ? "ผู้อำนวยการฝ่ายจัดซื้อ" : nil,
                thaiNumerals: template == .thaiGovExternal
            )

            // 1. PDF Export
            let pdfURL = tempDir.appendingPathComponent("\(template.rawValue).pdf")
            let pages = try OfficialDocumentPDFRenderer.render(markdown: sampleBody, options: opts, to: pdfURL)
            XCTAssertGreaterThanOrEqual(pages, 1, "Template \(template.rawValue) must produce >= 1 PDF page")
            let pdfDoc = try XCTUnwrap(PDFDocument(url: pdfURL), "PDFKit must open \(template.rawValue).pdf")
            XCTAssertEqual(pdfDoc.pageCount, pages)
            let extracted = (0..<pdfDoc.pageCount).compactMap { pdfDoc.page(at: $0)?.string }.joined(separator: "\n")
            XCTAssertTrue(extracted.contains("ฝ่ายโครงสร้างพื้นฐานไอที") || extracted.contains("สมชาย"), "PDF must preserve Thai text for \(template.rawValue)")

            // 2. DOCX Export
            let docxURL = tempDir.appendingPathComponent("\(template.rawValue).docx")
            let docxRes = try OfficialDocumentDOCXExporter.export(markdown: sampleBody, options: opts, to: docxURL)
            XCTAssertGreaterThan(docxRes.byteCount, 1000, "DOCX for \(template.rawValue) must be non-trivial")

            // Verify valid ZIP structure via unzip -t
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = ["-tqq", docxURL.path]
            try unzip.run()
            unzip.waitUntilExit()
            XCTAssertEqual(unzip.terminationStatus, 0, "DOCX archive for \(template.rawValue) must pass unzip -t")

            // Verify Thai Saraban DOCX embeds TH Sarabun New 16pt (w:szCs="32") and Saraban margins (1701 twips = 3cm)
            if template.isThaiGovernment {
                let unzipDoc = Process()
                unzipDoc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                unzipDoc.arguments = ["-p", docxURL.path, "word/document.xml"]
                let pipe = Pipe()
                unzipDoc.standardOutput = pipe
                try unzipDoc.run()
                let xmlData = pipe.fileHandleForReading.readDataToEndOfFile()
                unzipDoc.waitUntilExit()
                let xml = String(data: xmlData, encoding: .utf8) ?? ""
                XCTAssertTrue(xml.contains("TH Sarabun New"), "Thai gov DOCX must specify TH Sarabun New")
                XCTAssertTrue(xml.contains("w:szCs w:val=\"32\""), "Thai gov DOCX must set 16pt Thai Complex Script size")
                XCTAssertTrue(xml.contains("w:left=\"1701\""), "Thai gov DOCX must use 3cm left Saraban margin")
                XCTAssertTrue(xml.contains("<w:tblHeader/>"), "DOCX tables must mark repeating header row")
            }
        }
    }

    func testMultiPageVectorTableRepeatsHeaderWithoutCrashing() throws {
        var rows = ["| ลำดับ | รหัสเหตุการณ์ | ระบบ | MTTR (นาที) | Uptime (%) |", "|---:|---|---|---:|---:|"]
        for i in 1...48 {
            rows.append("| \(i) | INC-2569-\(100 + i) | ระบบบริการหลักชุดที่ \(i) | \(25 + (i % 45)) | 99.\(900 + (i % 95)) |")
        }
        let md = "## รายการเหตุการณ์ทั้งปี (48 รายการ)\n\n" + rows.joined(separator: "\n")
        let pdfURL = tempDir.appendingPathComponent("multipage_table.pdf")
        let pages = try OfficialDocumentPDFRenderer.render(
            markdown: md,
            options: OfficialDocumentOptions(
                template: .corporateReport,
                title: "รายงานเหตุการณ์ประจำปี 2569",
                organization: "สำนักเทคโนโลยีสารสนเทศ"
            ),
            to: pdfURL
        )
        XCTAssertGreaterThanOrEqual(pages, 2, "48-row table must paginate across >= 2 pages")
        let doc = try XCTUnwrap(PDFDocument(url: pdfURL))
        // Verify page 2 repeats the header "รหัสเหตุการณ์"
        let page2Text = doc.page(at: 1)?.string ?? ""
        XCTAssertTrue(page2Text.contains("รหัสเหตุการณ์") || page2Text.contains("MTTR"), "Continuation page must repeat table header row")
    }
}
