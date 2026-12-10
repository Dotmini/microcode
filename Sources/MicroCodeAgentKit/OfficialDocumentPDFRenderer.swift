//
//  OfficialDocumentPDFRenderer.swift
//  MicroCodeAgentKit
//
//  Publication-grade ISO A4 vector PDF renderer for both Thai Government
//  official documents (ระเบียบสำนักนายกรัฐมนตรี ว่าด้วยงานสารบรรณ พ.ศ. 2526)
//  and Private Corporate documents (Reports, Memos, Letters, Quotations/Invoices).
//
//  Engineered with pure CoreGraphics + TextKit/CoreText block pagination and a
//  custom proportional vector table renderer — zero NSTextTable overlap bugs,
//  zero WebKit deadlocks, full Thai stacked vowel/tone mark shaping, automatic
//  TH Sarabun New 16pt resolution for Thai government standards, and multi-page
//  repeating table headers.
//

import Foundation
import AppKit
import CoreGraphics
import PDFKit

public enum OfficialDocumentTemplate: String, CaseIterable, Sendable {
    // MARK: - Private Sector / Corporate (เอกสารเอกชน)
    case corporateReport = "corporate_report"
    case corporateMemo = "corporate_memo"
    case corporateLetter = "corporate_letter"
    case corporateInvoice = "corporate_invoice"

    // MARK: - Thai Government / Saraban (เอกสารราชการไทย — แบบรัฐ)
    case thaiGovMemo = "thai_gov_memo"               // บันทึกข้อความ
    case thaiGovExternal = "thai_gov_external"       // หนังสือภายนอก
    case thaiGovAnnouncement = "thai_gov_announcement" // ประกาศ / คำสั่งราชการ
    case thaiGovReport = "thai_gov_report"           // รายงานราชการ

    public var isThaiGovernment: Bool {
        switch self {
        case .thaiGovMemo, .thaiGovExternal, .thaiGovAnnouncement, .thaiGovReport:
            return true
        case .corporateReport, .corporateMemo, .corporateLetter, .corporateInvoice:
            return false
        }
    }

    public static func resolve(_ raw: String?, markdown: String = "", title: String = "") -> OfficialDocumentTemplate {
        if let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
            if let exact = OfficialDocumentTemplate(rawValue: raw) {
                return exact
            }
            switch raw {
            case "gov_memo", "government_memo", "saraban_memo", "memo_gov", "บันทึกข้อความ":
                return .thaiGovMemo
            case "gov_external", "gov_letter", "government_letter", "saraban_external", "หนังสือภายนอก", "หนังสือราชการ":
                return .thaiGovExternal
            case "gov_announcement", "gov_order", "announcement", "ประกาศ", "คำสั่ง":
                return .thaiGovAnnouncement
            case "gov_report", "government_report", "รายงานราชการ":
                return .thaiGovReport
            case "invoice", "quotation", "quote", "receipt", "tax_invoice", "billing", "ใบเสนอราคา", "ใบแจ้งหนี้", "ใบกำกับภาษี", "ใบเสร็จ":
                return .corporateInvoice
            case "letter", "business_letter", "proposal", "contract", "หนังสือธุรกิจ", "ข้อเสนอโครงการ":
                return .corporateLetter
            case "memo", "internal_memo", "sop", "policy", "บันทึกภายใน":
                return .corporateMemo
            case "report", "executive_report", "technical", "default", "official":
                return .corporateReport
            default:
                break
            }
        }
        // Smart heuristic detection if template was omitted
        let probe = (title + "\n" + String(markdown.prefix(600))).lowercased()
        if probe.contains("บันทึกข้อความ") {
            return .thaiGovMemo
        }
        if probe.contains("ขอแสดงความนับถือ") && (probe.contains("ส่วนราชการ") || probe.contains("ที่ ") || probe.contains("อ้างถึง")) {
            return .thaiGovExternal
        }
        if probe.contains("ประกาศ ") && probe.contains("อาศัยอำนาจ") {
            return .thaiGovAnnouncement
        }
        if probe.contains("ใบเสนอราคา") || probe.contains("ใบแจ้งหนี้") || probe.contains("ใบกำกับภาษี") || probe.contains("quotation") || probe.contains("tax invoice") {
            return .corporateInvoice
        }
        return .corporateReport
    }
}

public struct OfficialDocumentOptions: Sendable {
    public var template: OfficialDocumentTemplate
    public var title: String?
    public var subtitle: String?
    public var organization: String?
    public var orgAddress: String?
    public var orgContact: String?
    public var taxId: String?
    public var documentNumber: String?
    public var documentDate: String?
    public var sender: String?
    public var recipient: String?
    public var recipientAddress: String?
    public var reference: String?
    public var attachments: String?
    public var classification: String?       // e.g. "CONFIDENTIAL", "INTERNAL", "ลับ", "ด่วนที่สุด"
    public var signatoryName: String?
    public var signatoryTitle: String?
    public var closingPhrase: String?        // e.g. "ขอแสดงความนับถือ" / "Sincerely,"
    public var countersignName: String?
    public var countersignTitle: String?
    public var accentHex: String?            // e.g. "#1E3A5F" (Corporate only)
    public var thaiNumerals: Bool            // Convert Arabic digits to ๐-๙ for Thai Gov docs
    public var language: String?             // "th" | "en" | nil (auto-detect)

    public init(
        template: OfficialDocumentTemplate = .corporateReport,
        title: String? = nil,
        subtitle: String? = nil,
        organization: String? = nil,
        orgAddress: String? = nil,
        orgContact: String? = nil,
        taxId: String? = nil,
        documentNumber: String? = nil,
        documentDate: String? = nil,
        sender: String? = nil,
        recipient: String? = nil,
        recipientAddress: String? = nil,
        reference: String? = nil,
        attachments: String? = nil,
        classification: String? = nil,
        signatoryName: String? = nil,
        signatoryTitle: String? = nil,
        closingPhrase: String? = nil,
        countersignName: String? = nil,
        countersignTitle: String? = nil,
        accentHex: String? = nil,
        thaiNumerals: Bool = false,
        language: String? = nil
    ) {
        self.template = template
        self.title = title
        self.subtitle = subtitle
        self.organization = organization
        self.orgAddress = orgAddress
        self.orgContact = orgContact
        self.taxId = taxId
        self.documentNumber = documentNumber
        self.documentDate = documentDate
        self.sender = sender
        self.recipient = recipient
        self.recipientAddress = recipientAddress
        self.reference = reference
        self.attachments = attachments
        self.classification = classification
        self.signatoryName = signatoryName
        self.signatoryTitle = signatoryTitle
        self.closingPhrase = closingPhrase
        self.countersignName = countersignName
        self.countersignTitle = countersignTitle
        self.accentHex = accentHex
        self.thaiNumerals = thaiNumerals
        self.language = language
    }
}

public enum OfficialDocumentError: Error, LocalizedError {
    case emptyContent
    case contentTooLarge(Int)
    case pdfContextFailed
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyContent: return "Document markdown content is empty."
        case .contentTooLarge(let bytes):
            return "Document markdown is \(bytes / 1024) KB; the limit is \(OfficialDocumentLimits.maxMarkdownBytes / 1024) KB. Split it into several documents."
        case .pdfContextFailed: return "Failed to initialize CoreGraphics ISO A4 PDF context."
        case .writeFailed(let msg): return "Failed to write document: \(msg)"
        }
    }
}

public enum OfficialDocumentLimits {
    /// Upper bound for one document's Markdown source (~1,500 A4 pages of dense Thai text).
    public static let maxMarkdownBytes = 4 * 1024 * 1024
}

// MARK: - Parsed Document Block AST (Shared by PDF & DOCX Exporters)

public enum DocColumnAlign: Sendable {
    case left, center, right
}

public struct DocKPICard: Sendable {
    public let label: String
    public let value: String
    public let note: String?
    public init(label: String, value: String, note: String? = nil) {
        self.label = label
        self.value = value
        self.note = note
    }
}

public enum DocBlock: Sendable {
    case heading(level: Int, text: String)
    case paragraph(text: String, indented: Bool)
    case bulletItem(text: String, level: Int)
    case numberedItem(marker: String, text: String, level: Int)
    case blockquote(text: String)
    case codeBlock(language: String?, code: String)
    case table(headers: [String], alignments: [DocColumnAlign], rows: [[String]])
    case kpiGrid(cards: [DocKPICard])
    case totalsBox(rows: [(label: String, value: String, isGrandTotal: Bool)], amountInWords: String?)
    case horizontalRule
    case spacer(CGFloat)
}

public struct ParsedOfficialDocument: Sendable {
    public let detectedTitle: String
    public let blocks: [DocBlock]
    public let isThaiPrimary: Bool
}

// MARK: - Shared Helpers & Markdown Block Parser

public enum OfficialDocumentParser {
    private static let thaiDigitMap: [Character: Character] = [
        "0": "๐", "1": "๑", "2": "๒", "3": "๓", "4": "๔",
        "5": "๕", "6": "๖", "7": "๗", "8": "๘", "9": "๙"
    ]

    public static func toThaiDigits(_ input: String) -> String {
        // Avoid mangling URLs, emails, or inline code spans wrapped in backticks
        var out = ""
        out.reserveCapacity(input.count)
        var inCode = false
        for ch in input {
            if ch == "`" {
                inCode.toggle()
                out.append(ch)
                continue
            }
            if !inCode, let mapped = thaiDigitMap[ch] {
                out.append(mapped)
            } else {
                out.append(ch)
            }
        }
        return out
    }

    public static func containsThai(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x0E00 && $0.value <= 0x0E7F }
    }

    public static func formatThaiDate(_ date: Date = Date(), thaiNumerals: Bool = false) -> String {
        let cal = Calendar(identifier: .buddhist)
        let comps = cal.dateComponents([.day, .month, .year], from: date)
        let months = [
            "มกราคม", "กุมภาพันธ์", "มีนาคม", "เมษายน", "พฤษภาคม", "มิถุนายน",
            "กรกฎาคม", "สิงหาคม", "กันยายน", "ตุลาคม", "พฤศจิกายน", "ธันวาคม"
        ]
        let day = comps.day ?? 1
        let month = months[max(0, min(11, (comps.month ?? 1) - 1))]
        let year = comps.year ?? 2569
        let str = "\(day) \(month) \(year)"
        return thaiNumerals ? toThaiDigits(str) : str
    }

    public static func formatISODate(_ date: Date = Date()) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    public static func parse(
        markdown: String,
        options: OfficialDocumentOptions,
        fallbackTitle: String
    ) -> ParsedOfficialDocument {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var detectedTitle = (options.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var startIdx = 0

        // Strip leading H1 if it duplicates or supplies the document title
        for (idx, line) in lines.prefix(6).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("# ") {
                let h1 = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if detectedTitle.isEmpty {
                    detectedTitle = h1
                }
                startIdx = idx + 1
            }
            break
        }
        if detectedTitle.isEmpty {
            detectedTitle = fallbackTitle
        }

        let isThaiPrimary: Bool = {
            if let lang = options.language?.lowercased() {
                if lang.hasPrefix("th") { return true }
                if lang.hasPrefix("en") { return false }
            }
            if options.template.isThaiGovernment { return true }
            return containsThai(detectedTitle) || containsThai(String(normalized.prefix(1500)))
        }()

        let shouldIndentSaraban = options.template == .thaiGovMemo || options.template == .thaiGovExternal
        var blocks: [DocBlock] = []
        var i = startIdx

        while i < lines.count {
            let rawLine = lines[i]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Custom :::kpi fenced block (for Executive Corporate Reports)
            // Format:
            // :::kpi
            // Label | Value | Optional note
            // :::
            if trimmed.lowercased() == ":::kpi" {
                i += 1
                var cards: [DocKPICard] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != ":::" {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    if !row.isEmpty {
                        let parts = row.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                        if parts.count >= 2 {
                            let note = parts.count >= 3 && !parts[2].isEmpty ? parts[2] : nil
                            cards.append(DocKPICard(label: parts[0], value: parts[1], note: note))
                        }
                    }
                    i += 1
                }
                if i < lines.count { i += 1 }
                if !cards.isEmpty {
                    blocks.append(.kpiGrid(cards: cards))
                }
                continue
            }

            // Custom :::totals fenced block (for Corporate Quotations / Invoices)
            // Format:
            // :::totals
            // รวมเป็นเงิน (Subtotal) | 120,000.00
            // ภาษีมูลค่าเพิ่ม 7% (VAT) | 8,400.00
            // **ยอดรวมสุทธิ (Grand Total)** | **128,400.00 บาท**
            // WORDS: (หนึ่งแสนสองหมื่นแปดพันสี่ร้อยบาทถ้วน)
            // :::
            if trimmed.lowercased() == ":::totals" {
                i += 1
                var rows: [(String, String, Bool)] = []
                var words: String? = nil
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != ":::" {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    if row.uppercased().hasPrefix("WORDS:") {
                        words = String(row.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    } else if row.contains("|") {
                        let parts = row.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                        if parts.count >= 2 {
                            let isGrand = parts[0].contains("**") || parts[1].contains("**")
                                || parts[0].lowercased().contains("grand total")
                                || parts[0].contains("ยอดรวมสุทธิ")
                                || parts[0].contains("รวมทั้งสิ้น")
                            let cleanL = parts[0].replacingOccurrences(of: "**", with: "")
                            let cleanV = parts[1].replacingOccurrences(of: "**", with: "")
                            rows.append((cleanL, cleanV, isGrand))
                        }
                    }
                    i += 1
                }
                if i < lines.count { i += 1 }
                if !rows.isEmpty {
                    blocks.append(.totalsBox(rows: rows, amountInWords: words))
                }
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1
                var codeLines: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.codeBlock(language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Markdown Pipe Table
            if trimmed.hasPrefix("|") && trimmed.filter({ $0 == "|" }).count >= 2 {
                var tableLines: [String] = []
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    guard rowTrim.hasPrefix("|") && rowTrim.filter({ $0 == "|" }).count >= 2 else { break }
                    tableLines.append(rowTrim)
                    i += 1
                }
                if let parsedTable = parseMarkdownTable(tableLines) {
                    blocks.append(parsedTable)
                }
                continue
            }

            // Horizontal Rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.horizontalRule)
                i += 1
                continue
            }

            // Headings
            if trimmed.hasPrefix("#### ") {
                blocks.append(.heading(level: 4, text: cleanHeading(String(trimmed.dropFirst(5)))))
                i += 1; continue
            }
            if trimmed.hasPrefix("### ") {
                blocks.append(.heading(level: 3, text: cleanHeading(String(trimmed.dropFirst(4)))))
                i += 1; continue
            }
            if trimmed.hasPrefix("## ") {
                blocks.append(.heading(level: 2, text: cleanHeading(String(trimmed.dropFirst(3)))))
                i += 1; continue
            }
            if trimmed.hasPrefix("# ") {
                blocks.append(.heading(level: 1, text: cleanHeading(String(trimmed.dropFirst(2)))))
                i += 1; continue
            }

            // Blockquote (group consecutive `>` lines)
            if trimmed.hasPrefix(">") {
                var quoteParts: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qt.hasPrefix(">") else { break }
                    quoteParts.append(String(qt.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.blockquote(text: quoteParts.joined(separator: "\n")))
                continue
            }

            // Bullet list item
            let leadingSpaces = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count
            let indentLevel = min(2, leadingSpaces / 2)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                blocks.append(.bulletItem(text: String(trimmed.dropFirst(2)), level: indentLevel))
                i += 1; continue
            }

            // Numbered list item (Arabic `1. `, `1.1 `, or Thai `๑. `, `ข้อ ๑ `)
            if let (marker, body) = parseNumberedListItem(trimmed) {
                blocks.append(.numberedItem(marker: marker, text: body, level: indentLevel))
                i += 1; continue
            }

            // Standard paragraph (coalesce consecutive plain lines unless forced line break)
            var paraLines: [String] = [trimmed]
            i += 1
            while i < lines.count {
                let nextRaw = lines[i]
                let nextTrim = nextRaw.trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty
                    || nextTrim.hasPrefix("#")
                    || nextTrim.hasPrefix("|")
                    || nextTrim.hasPrefix("```")
                    || nextTrim.hasPrefix(":::")
                    || nextTrim.hasPrefix(">")
                    || nextTrim.hasPrefix("- ")
                    || nextTrim.hasPrefix("* ")
                    || nextTrim.hasPrefix("+ ")
                    || nextTrim == "---" || nextTrim == "***" || nextTrim == "___"
                    || parseNumberedListItem(nextTrim) != nil {
                    break
                }
                paraLines.append(nextTrim)
                i += 1
            }
            let joined = paraLines.joined(separator: " ")
            // In Thai Saraban docs, short bold label lines or "หมายเหตุ:" are not indented
            let isShortLabel = joined.hasPrefix("**") && joined.hasSuffix("**") && joined.count < 80
            let isNoteLine = joined.hasPrefix("หมายเหตุ") || joined.hasPrefix("ข้อสังเกต")
            blocks.append(.paragraph(text: joined, indented: shouldIndentSaraban && !isShortLabel && !isNoteLine))
        }

        return ParsedOfficialDocument(detectedTitle: detectedTitle, blocks: blocks, isThaiPrimary: isThaiPrimary)
    }

    private static func cleanHeading(_ raw: String) -> String {
        raw.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
    }

    private static func parseNumberedListItem(_ trimmed: String) -> (String, String)? {
        // Match "1. text", "12) text", "๑. text", "๒.๑ text"
        let chars = Array(trimmed)
        var idx = 0
        var sawDigit = false
        while idx < chars.count {
            let c = chars[idx]
            if (c >= "0" && c <= "9") || (c >= "๐" && c <= "๙") {
                sawDigit = true
                idx += 1
            } else if c == "." && sawDigit {
                // Allow multi-level like 1.1 or trailing dot
                if idx + 1 < chars.count && chars[idx + 1] == " " {
                    let marker = String(chars[0...idx])
                    let body = String(chars[(idx + 2)...]).trimmingCharacters(in: .whitespaces)
                    return body.isEmpty ? nil : (marker, body)
                }
                idx += 1
            } else if c == ")" && sawDigit && idx + 1 < chars.count && chars[idx + 1] == " " {
                let marker = String(chars[0...idx])
                let body = String(chars[(idx + 2)...]).trimmingCharacters(in: .whitespaces)
                return body.isEmpty ? nil : (marker, body)
            } else {
                break
            }
        }
        return nil
    }

    private static func parseMarkdownTable(_ lines: [String]) -> DocBlock? {
        func splitCells(_ row: String) -> [String] {
            var s = row.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("|") { s.removeFirst() }
            if s.hasSuffix("|") { s.removeLast() }
            return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        func isSeparatorRow(_ cells: [String]) -> Bool {
            !cells.isEmpty && cells.allSatisfy { cell in
                let stripped = cell.replacingOccurrences(of: "-", with: "")
                    .replacingOccurrences(of: ":", with: "")
                    .trimmingCharacters(in: .whitespaces)
                return stripped.isEmpty && cell.contains("-")
            }
        }

        var parsedRows: [[String]] = []
        var alignments: [DocColumnAlign] = []

        for line in lines {
            let cells = splitCells(line)
            if isSeparatorRow(cells) {
                alignments = cells.map { cell in
                    let t = cell.trimmingCharacters(in: .whitespaces)
                    let left = t.hasPrefix(":")
                    let right = t.hasSuffix(":")
                    if left && right { return .center }
                    if right { return .right }
                    return .left
                }
            } else if !cells.isEmpty {
                parsedRows.append(cells)
            }
        }

        guard !parsedRows.isEmpty else { return nil }
        let colCount = max(1, parsedRows.map(\.count).max() ?? 1)
        let headerRow = padRow(parsedRows[0], to: colCount)
        let bodyRows = parsedRows.dropFirst().map { padRow($0, to: colCount) }

        // Pad alignments and auto right-align purely numeric/currency columns if alignment was unspecified
        var finalAligns = alignments
        while finalAligns.count < colCount { finalAligns.append(.left) }
        if alignments.isEmpty && !bodyRows.isEmpty {
            for c in 0..<colCount {
                let samples = bodyRows.compactMap { row -> String? in
                    let v = row[c].replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
                    return v.isEmpty || v == "-" ? nil : v
                }
                if !samples.isEmpty && samples.allSatisfy(Self.looksNumericCell) {
                    finalAligns[c] = .right
                }
            }
        }

        return .table(headers: headerRow, alignments: Array(finalAligns.prefix(colCount)), rows: bodyRows)
    }

    private static func padRow(_ row: [String], to count: Int) -> [String] {
        if row.count >= count { return Array(row.prefix(count)) }
        return row + Array(repeating: "", count: count - row.count)
    }

    public static func looksNumericCell(_ s: String) -> Bool {
        let cleaned = s.replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "฿", with: "")
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: "+", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "บาท", with: "")
            .replacingOccurrences(of: "THB", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard !cleaned.isEmpty else { return false }
        var hasDigit = false
        for ch in cleaned {
            if (ch >= "0" && ch <= "9") || (ch >= "๐" && ch <= "๙") {
                hasDigit = true
            } else if ch == "." {
                continue
            } else {
                return false
            }
        }
        return hasDigit
    }
}

// MARK: - CoreGraphics Vector A4 PDF Renderer

public enum OfficialDocumentPDFRenderer {
    // ISO A4 in points (210mm x 297mm @ 72pt/in)
    static let pageW: CGFloat = 595.28
    static let pageH: CGFloat = 841.89

    private struct PageLayout {
        let marginLeft: CGFloat
        let marginRight: CGFloat
        let marginTop: CGFloat
        let marginBottom: CGFloat
        var contentW: CGFloat { OfficialDocumentPDFRenderer.pageW - marginLeft - marginRight }
        var contentTopY: CGFloat { marginTop }
        var contentBottomY: CGFloat { OfficialDocumentPDFRenderer.pageH - marginBottom }
    }

    private struct Theme {
        let isGov: Bool
        let useThaiDigits: Bool
        let isThaiPrimary: Bool
        let layout: PageLayout

        let bodyFont: NSFont
        let bodyBoldFont: NSFont
        let bodyItalicFont: NSFont
        let h1Font: NSFont
        let h2Font: NSFont
        let h3Font: NSFont
        let h4Font: NSFont
        let metaFont: NSFont
        let metaBoldFont: NSFont
        let tableHeaderFont: NSFont
        let tableBodyFont: NSFont
        let tableBodyBoldFont: NSFont
        let monoFont: NSFont

        let inkPrimary: NSColor
        let inkSecondary: NSColor
        let accent: NSColor
        let accentSoft: NSColor
        let borderColor: NSColor
        let tableHeaderFill: NSColor
        let tableHeaderText: NSColor
        let tableZebraFill: NSColor
        let codeFill: NSColor

        func fmt(_ s: String) -> String {
            useThaiDigits ? OfficialDocumentParser.toThaiDigits(s) : s
        }
    }

    private final class PageCanvas {
        let pdfCtx: CGContext
        let theme: Theme
        let runningTitle: String
        let runningOrg: String
        let classification: String?
        let template: OfficialDocumentTemplate
        var pageIndex: Int = 0
        var cursorY: CGFloat

        // Drawing is recorded per page and replayed at the end so the footer can print "Page X of Y".
        var pages: [[(CGContext) -> Void]] = [[]]

        init(
            pdfCtx: CGContext,
            theme: Theme,
            runningTitle: String,
            runningOrg: String,
            classification: String?,
            template: OfficialDocumentTemplate
        ) {
            self.pdfCtx = pdfCtx
            self.theme = theme
            self.runningTitle = runningTitle
            self.runningOrg = runningOrg
            self.classification = classification
            self.template = template
            self.cursorY = theme.layout.contentTopY
        }

        var remainingHeight: CGFloat {
            theme.layout.contentBottomY - cursorY
        }

        func addDraw(_ fn: @escaping (CGContext) -> Void) {
            pages[pageIndex].append(fn)
        }

        func startNewPage() {
            pages.append([])
            pageIndex += 1
            // On pages 2+, leave breathing room below running header / Saraban page number
            cursorY = theme.isGov ? max(theme.layout.marginTop, 62.0) : max(theme.layout.marginTop, 58.0)
        }

        func ensureSpace(_ needed: CGFloat) {
            let maxSinglePage = theme.layout.contentBottomY - theme.layout.contentTopY
            if needed > remainingHeight && cursorY > theme.layout.contentTopY + 1 && needed <= maxSinglePage {
                startNewPage()
            }
        }

        func finishAndEmitPDF() {
            let totalPages = max(1, pages.count)
            for (idx, ops) in pages.enumerated() {
                pdfCtx.beginPDFPage(nil)
                pdfCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                pdfCtx.fill(CGRect(x: 0, y: 0, width: pageW, height: pageH))

                pdfCtx.saveGState()
                pdfCtx.translateBy(x: 0, y: pageH)
                pdfCtx.scaleBy(x: 1, y: -1)

                let nsGraphics = NSGraphicsContext(cgContext: pdfCtx, flipped: true)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsGraphics

                // Draw running header / footer
                drawChrome(pageNumber: idx + 1, totalPages: totalPages)

                // Execute recorded drawing ops for this page
                for op in ops {
                    op(pdfCtx)
                }

                NSGraphicsContext.restoreGraphicsState()
                pdfCtx.restoreGState()
                pdfCtx.endPDFPage()
            }
        }

        private func drawChrome(pageNumber: Int, totalPages: Int) {
            let L = theme.layout
            if theme.isGov {
                // Thai Saraban Regulation: Page 1 has NO page number at top;
                // Pages 2+ show centered "- ๒ -" (or "- 2 -") at ~1.5cm (42pt) from top.
                if pageNumber > 1 {
                    let numText = theme.fmt("- \(pageNumber) -")
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: theme.bodyFont,
                        .foregroundColor: theme.inkPrimary
                    ]
                    let size = (numText as NSString).size(withAttributes: attrs)
                    let centerX = L.marginLeft + (L.contentW - size.width) / 2.0
                    (numText as NSString).draw(at: NSPoint(x: centerX, y: 28), withAttributes: attrs)
                }
                // Optional classification stamp top-right (e.g. "ด่วนที่สุด", "ลับ")
                if let cls = classification, !cls.isEmpty {
                    let clsAttrs: [NSAttributedString.Key: Any] = [
                        .font: theme.bodyBoldFont,
                        .foregroundColor: NSColor(calibratedRed: 0.72, green: 0.11, blue: 0.11, alpha: 1.0)
                    ]
                    let sz = (cls as NSString).size(withAttributes: clsAttrs)
                    (cls as NSString).draw(at: NSPoint(x: pageW - L.marginRight - sz.width, y: 26), withAttributes: clsAttrs)
                }
            } else {
                // Corporate running header on pages 2+
                if pageNumber > 1 {
                    let headerAttrs: [NSAttributedString.Key: Any] = [
                        .font: theme.metaFont,
                        .foregroundColor: theme.inkSecondary
                    ]
                    let maxTitleW = L.contentW * 0.68
                    let shortTitle = truncatedString(runningTitle, font: theme.metaFont, maxWidth: maxTitleW)
                    (shortTitle as NSString).draw(at: NSPoint(x: L.marginLeft, y: 24), withAttributes: headerAttrs)

                    if !runningOrg.isEmpty {
                        let shortOrg = truncatedString(runningOrg, font: theme.metaFont, maxWidth: L.contentW * 0.30)
                        let orgSize = (shortOrg as NSString).size(withAttributes: headerAttrs)
                        (shortOrg as NSString).draw(at: NSPoint(x: pageW - L.marginRight - orgSize.width, y: 24), withAttributes: headerAttrs)
                    }

                    theme.borderColor.setStroke()
                    let rule = NSBezierPath()
                    rule.lineWidth = 0.5
                    rule.move(to: NSPoint(x: L.marginLeft, y: 40))
                    rule.line(to: NSPoint(x: pageW - L.marginRight, y: 40))
                    rule.stroke()
                }

                // Corporate running footer on ALL pages
                theme.borderColor.setStroke()
                let footRule = NSBezierPath()
                footRule.lineWidth = 0.5
                footRule.move(to: NSPoint(x: L.marginLeft, y: pageH - 38))
                footRule.line(to: NSPoint(x: pageW - L.marginRight, y: pageH - 38))
                footRule.stroke()

                let footAttrs: [NSAttributedString.Key: Any] = [
                    .font: theme.metaFont,
                    .foregroundColor: theme.inkSecondary
                ]
                let leftFoot = [runningOrg, classification].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
                if !leftFoot.isEmpty {
                    (leftFoot as NSString).draw(at: NSPoint(x: L.marginLeft, y: pageH - 31), withAttributes: footAttrs)
                }

                let pageLabel: String = theme.isThaiPrimary
                    ? "หน้า \(pageNumber) จาก \(totalPages)"
                    : "Page \(pageNumber) of \(totalPages)"
                let labelSize = (pageLabel as NSString).size(withAttributes: footAttrs)
                (pageLabel as NSString).draw(
                    at: NSPoint(x: pageW - L.marginRight - labelSize.width, y: pageH - 31),
                    withAttributes: footAttrs
                )
            }
        }

        private func truncatedString(_ s: String, font: NSFont, maxWidth: CGFloat) -> String {
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            if (s as NSString).size(withAttributes: attrs).width <= maxWidth { return s }
            var cur = s
            while cur.count > 4 {
                cur.removeLast()
                let cand = cur + "…"
                if (cand as NSString).size(withAttributes: attrs).width <= maxWidth { return cand }
            }
            return cur
        }
    }

    // MARK: - Public Render Entry Point

    @discardableResult
    public static func render(
        markdown: String,
        options: OfficialDocumentOptions,
        to outputURL: URL
    ) throws -> Int {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OfficialDocumentError.emptyContent
        }
        guard markdown.utf8.count <= OfficialDocumentLimits.maxMarkdownBytes else {
            throw OfficialDocumentError.contentTooLarge(markdown.utf8.count)
        }

        let fallbackTitle = outputURL.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        let parsed = OfficialDocumentParser.parse(markdown: markdown, options: options, fallbackTitle: fallbackTitle)
        let theme = buildTheme(options: options, isThaiPrimary: parsed.isThaiPrimary)

        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Embedded document info shown by Preview / Acrobat "Document Properties" and used by search indexers.
        var info: [CFString: Any] = [
            kCGPDFContextTitle: parsed.detectedTitle,
            kCGPDFContextCreator: "MicroCode Official Document Engine",
            kCGPDFContextKeywords: options.template.rawValue
        ]
        if let author = options.signatoryName ?? options.organization, !author.isEmpty {
            info[kCGPDFContextAuthor] = author
        }
        if let subject = options.subtitle ?? options.organization, !subject.isEmpty {
            info[kCGPDFContextSubject] = subject
        }

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData),
              var mediaBox = Optional(CGRect(x: 0, y: 0, width: pageW, height: pageH)),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else {
            throw OfficialDocumentError.pdfContextFailed
        }

        let canvas = PageCanvas(
            pdfCtx: pdfCtx,
            theme: theme,
            runningTitle: parsed.detectedTitle,
            runningOrg: options.organization ?? "",
            classification: options.classification,
            template: options.template
        )

        // 1. Render Template-Specific Document Header
        drawDocumentHeader(canvas: canvas, parsed: parsed, options: options)

        // 2. Render Document Body Blocks
        for block in parsed.blocks {
            drawBlock(block, canvas: canvas)
        }

        // 3. Render Official Signature / Contact Footer Block (if requested)
        drawSignatureBlockIfNeeded(canvas: canvas, options: options)

        // 4. Emit All Pages
        canvas.finishAndEmitPDF()
        pdfCtx.closePDF()

        do {
            try (pdfData as Data).write(to: outputURL, options: .atomic)
        } catch {
            throw OfficialDocumentError.writeFailed(error.localizedDescription)
        }

        let verifiedPages = PDFDocument(url: outputURL)?.pageCount ?? canvas.pages.count
        return max(1, verifiedPages)
    }

    // MARK: - Font & Color Resolution

    private static let fontCacheLock = NSLock()
    nonisolated(unsafe) private static var fontCache: [String: NSFont] = [:]

    private static func resolveFont(isGov: Bool, size: CGFloat, bold: Bool = false, italic: Bool = false, tabular: Bool = false) -> NSFont {
        let key = "\(isGov)|\(size)|\(bold)|\(italic)|\(tabular)"
        fontCacheLock.lock()
        if let cached = fontCache[key] {
            fontCacheLock.unlock()
            return cached
        }
        fontCacheLock.unlock()
        let font = resolveFontUncached(isGov: isGov, size: size, bold: bold, italic: italic, tabular: tabular)
        fontCacheLock.lock()
        fontCache[key] = font
        fontCacheLock.unlock()
        return font
    }

    private static func resolveFontUncached(isGov: Bool, size: CGFloat, bold: Bool, italic: Bool, tabular: Bool) -> NSFont {
        let candidates: [String]
        if isGov {
            // Thai Government standard: TH Sarabun New 16pt (installed or system fallback)
            if bold && italic {
                candidates = ["THSarabunNew-BoldItalic", "THSarabunPSK-BoldItalic", "Sarabun-BoldItalic", "SukhumvitSet-Bold", "Thonburi-Bold"]
            } else if bold {
                candidates = ["THSarabunNew-Bold", "THSarabunPSK-Bold", "Sarabun-Bold", "SukhumvitSet-Bold", "Thonburi-Bold"]
            } else if italic {
                candidates = ["THSarabunNew-Italic", "THSarabunPSK-Italic", "Sarabun-Italic", "SukhumvitSet-Text", "Thonburi"]
            } else {
                candidates = ["THSarabunNew", "THSarabunPSK", "Sarabun-Regular", "SukhumvitSet-Text", "Thonburi"]
            }
        } else {
            // Corporate modern formal sans-serif
            if bold {
                candidates = ["Sarabun-Bold", "SukhumvitSet-Bold", "Thonburi-Bold", "THSarabunNew-Bold"]
            } else {
                candidates = ["Sarabun-Regular", "SukhumvitSet-Text", "SukhumvitSet-Medium", "Thonburi", "THSarabunNew"]
            }
        }

        var base: NSFont? = nil
        for name in candidates {
            if let f = NSFont(name: name, size: size) {
                base = f
                break
            }
        }
        let resolved = base ?? NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        if tabular {
            let desc = resolved.fontDescriptor.addingAttributes([
                .featureSettings: [
                    [
                        NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                        NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
                    ]
                ]
            ])
            if let tabFont = NSFont(descriptor: desc, size: size) {
                return tabFont
            }
        }
        return resolved
    }

    private static func parseHexColor(_ hex: String?) -> NSColor? {
        guard var s = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let val = UInt64(s, radix: 16) else { return nil }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0)
    }

    private static func buildTheme(options: OfficialDocumentOptions, isThaiPrimary: Bool) -> Theme {
        let isGov = options.template.isThaiGovernment
        let hasTHSarabun = NSFont(name: "THSarabunNew", size: 16) != nil

        // TH Sarabun New's x-height is optically ~0.72x of SukhumvitSet, so 16pt TH Sarabun New
        // matches official Thai Saraban; if falling back to SukhumvitSet, 12.5pt gives equivalent optical size.
        let govBodyPt: CGFloat = hasTHSarabun ? 16.0 : 12.5
        let govH2Pt: CGFloat = hasTHSarabun ? 18.0 : 14.0
        let govH3Pt: CGFloat = hasTHSarabun ? 16.5 : 13.0

        let layout: PageLayout = isGov
            // Official Thai Saraban A4 margins: Left 3.0cm (85pt), Right 2.0cm (57pt), Top 2.5cm (71pt), Bottom 2.0cm (57pt)
            ? PageLayout(marginLeft: 85.0, marginRight: 57.0, marginTop: 65.0, marginBottom: 57.0)
            // Corporate A4 margins: ~18mm left/right/top; bottom leaves clear space above the running footer rule
            // so Thai below-base vowels on the last line never touch it.
            : PageLayout(marginLeft: 50.0, marginRight: 50.0, marginTop: 48.0, marginBottom: 64.0)

        let accent = isGov
            ? NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.12, alpha: 1.0)
            : (parseHexColor(options.accentHex) ?? NSColor(calibratedRed: 0.12, green: 0.23, blue: 0.37, alpha: 1.0)) // Formal Navy #1E3A5F

        let accentSoft = accent.blended(withFraction: 0.90, of: .white) ?? NSColor(calibratedWhite: 0.95, alpha: 1.0)

        return Theme(
            isGov: isGov,
            useThaiDigits: options.thaiNumerals,
            isThaiPrimary: isThaiPrimary,
            layout: layout,
            bodyFont: resolveFont(isGov: isGov, size: isGov ? govBodyPt : 10.5, bold: false),
            bodyBoldFont: resolveFont(isGov: isGov, size: isGov ? govBodyPt : 10.5, bold: true),
            bodyItalicFont: resolveFont(isGov: isGov, size: isGov ? govBodyPt : 10.5, italic: true),
            h1Font: resolveFont(isGov: isGov, size: isGov ? (hasTHSarabun ? 20.0 : 16.0) : 18.0, bold: true),
            h2Font: resolveFont(isGov: isGov, size: isGov ? govH2Pt : 13.5, bold: true),
            h3Font: resolveFont(isGov: isGov, size: isGov ? govH3Pt : 11.5, bold: true),
            h4Font: resolveFont(isGov: isGov, size: isGov ? govBodyPt : 10.5, bold: true),
            metaFont: resolveFont(isGov: isGov, size: isGov ? (hasTHSarabun ? 14.0 : 10.5) : 9.0, bold: false),
            metaBoldFont: resolveFont(isGov: isGov, size: isGov ? (hasTHSarabun ? 14.0 : 10.5) : 9.0, bold: true),
            tableHeaderFont: resolveFont(isGov: isGov, size: isGov ? (hasTHSarabun ? 14.5 : 11.0) : 9.5, bold: true, tabular: true),
            tableBodyFont: resolveFont(isGov: isGov, size: isGov ? (hasTHSarabun ? 14.5 : 11.0) : 9.5, bold: false, tabular: true),
            tableBodyBoldFont: resolveFont(isGov: isGov, size: isGov ? (hasTHSarabun ? 14.5 : 11.0) : 9.5, bold: true, tabular: true),
            monoFont: NSFont.monospacedSystemFont(ofSize: 8.8, weight: .regular),
            inkPrimary: NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.13, alpha: 1.0),
            inkSecondary: NSColor(calibratedRed: 0.34, green: 0.38, blue: 0.44, alpha: 1.0),
            accent: accent,
            accentSoft: accentSoft,
            borderColor: isGov
                ? NSColor(calibratedWhite: 0.35, alpha: 1.0)
                : NSColor(calibratedRed: 0.82, green: 0.85, blue: 0.89, alpha: 1.0),
            tableHeaderFill: isGov
                ? NSColor(calibratedWhite: 0.93, alpha: 1.0)
                : accent,
            tableHeaderText: isGov
                ? NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.13, alpha: 1.0)
                : NSColor.white,
            tableZebraFill: NSColor(calibratedRed: 0.975, green: 0.980, blue: 0.988, alpha: 1.0),
            codeFill: NSColor(calibratedRed: 0.955, green: 0.962, blue: 0.972, alpha: 1.0)
        )
    }

    // MARK: - Inline Markdown Builder (Zero Orphan Background Box Bug!)

    private static func buildInlineAttributed(
        _ raw: String,
        theme: Theme,
        baseFont: NSFont,
        boldFont: NSFont,
        textColor: NSColor,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let text = theme.fmt(raw)
        let target = NSMutableAttributedString()
        var idx = text.startIndex

        while idx < text.endIndex {
            // Bold **text**
            if text[idx...].hasPrefix("**"),
               let closeRange = text.range(of: "**", range: text.index(idx, offsetBy: 2)..<text.endIndex) {
                let inner = String(text[text.index(idx, offsetBy: 2)..<closeRange.lowerBound])
                target.append(NSAttributedString(string: inner, attributes: [
                    .font: boldFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraphStyle
                ]))
                idx = closeRange.upperBound
                continue
            }
            // Inline code `code` — NO leading/trailing space inside backgroundColor, so wrapping NEVER leaves an orphan grey box!
            if text[idx] == "`",
               let closeIdx = text[text.index(after: idx)...].firstIndex(of: "`") {
                let inner = String(text[text.index(after: idx)..<closeIdx])
                target.append(NSAttributedString(string: inner, attributes: [
                    .font: theme.monoFont,
                    .foregroundColor: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.34, alpha: 1.0),
                    .backgroundColor: theme.codeFill,
                    .paragraphStyle: paragraphStyle
                ]))
                idx = text.index(after: closeIdx)
                continue
            }
            var next = text.index(after: idx)
            while next < text.endIndex && !text[next...].hasPrefix("**") && text[next] != "`" {
                next = text.index(after: next)
            }
            let plain = String(text[idx..<next])
            target.append(NSAttributedString(string: plain, attributes: [
                .font: baseFont,
                .foregroundColor: textColor,
                .paragraphStyle: paragraphStyle
            ]))
            idx = next
        }
        return target
    }

    private static func measureAttributed(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        guard attr.length > 0 else { return 0 }
        let rect = attr.boundingRect(
            with: NSSize(width: max(10, width), height: 100_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return ceil(rect.height) + 1.0
    }

    // MARK: - Template Headers (4 Thai Government + 4 Corporate)

    private static func drawDocumentHeader(
        canvas: PageCanvas,
        parsed: ParsedOfficialDocument,
        options: OfficialDocumentOptions
    ) {
        switch options.template {
        case .thaiGovMemo:
            drawThaiGovMemoHeader(canvas: canvas, parsed: parsed, options: options)
        case .thaiGovExternal:
            drawThaiGovExternalHeader(canvas: canvas, parsed: parsed, options: options)
        case .thaiGovAnnouncement:
            drawThaiGovAnnouncementHeader(canvas: canvas, parsed: parsed, options: options)
        case .thaiGovReport:
            drawThaiGovReportHeader(canvas: canvas, parsed: parsed, options: options)
        case .corporateReport:
            drawCorporateReportHeader(canvas: canvas, parsed: parsed, options: options)
        case .corporateMemo:
            drawCorporateMemoHeader(canvas: canvas, parsed: parsed, options: options)
        case .corporateLetter:
            drawCorporateLetterHeader(canvas: canvas, parsed: parsed, options: options)
        case .corporateInvoice:
            drawCorporateInvoiceHeader(canvas: canvas, parsed: parsed, options: options)
        }
    }

    // 1. บันทึกข้อความ (Thai Government Internal Memo — Saraban Regulation)
    private static func drawThaiGovMemoHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout
        let hasTHSarabun = NSFont(name: "THSarabunNew", size: 16) != nil
        let bannerFont = resolveFont(isGov: true, size: hasTHSarabun ? 29.0 : 22.0, bold: true)
        let fieldLabelFont = resolveFont(isGov: true, size: hasTHSarabun ? 20.0 : 14.5, bold: true)

        // Centered "บันทึกข้อความ" banner (with clean subtle seal frame left for official emblem placement)
        let yTop = canvas.cursorY
        let bannerStr = "บันทึกข้อความ"
        let bannerAttrs: [NSAttributedString.Key: Any] = [.font: bannerFont, .foregroundColor: t.inkPrimary]
        let bSize = (bannerStr as NSString).size(withAttributes: bannerAttrs)

        canvas.addDraw { _ in
            // Clean minimalist 1.5cm (42pt) official emblem box indicator on top-left per Saraban memo spec
            let emblemRect = NSRect(x: L.marginLeft, y: yTop - 4, width: 34, height: 34)
            NSColor(calibratedWhite: 0.78, alpha: 1.0).setStroke()
            let box = NSBezierPath(roundedRect: emblemRect, xRadius: 3, yRadius: 3)
            box.lineWidth = 0.6
            let dash: [CGFloat] = [2.5, 2.0]
            box.setLineDash(dash, count: 2, phase: 0)
            box.stroke()
            let markAttrs: [NSAttributedString.Key: Any] = [
                .font: resolveFont(isGov: true, size: hasTHSarabun ? 10.5 : 8.0, bold: false),
                .foregroundColor: NSColor(calibratedWhite: 0.52, alpha: 1.0)
            ]
            let mark = "ตรา"
            let mSz = (mark as NSString).size(withAttributes: markAttrs)
            (mark as NSString).draw(
                at: NSPoint(x: emblemRect.midX - mSz.width / 2, y: emblemRect.midY - mSz.height / 2),
                withAttributes: markAttrs
            )

            // Centered bold "บันทึกข้อความ"
            let cx = L.marginLeft + (L.contentW - bSize.width) / 2.0
            (bannerStr as NSString).draw(at: NSPoint(x: cx, y: yTop), withAttributes: bannerAttrs)
        }
        canvas.cursorY += max(bSize.height, 36.0) + 10.0

        // Helper for Saraban header lines with hairline underline
        func drawSarabanFieldRow(leftLabel: String, leftVal: String, rightLabel: String? = nil, rightVal: String? = nil) {
            let y = canvas.cursorY
            let labelAttrs: [NSAttributedString.Key: Any] = [.font: fieldLabelFont, .foregroundColor: t.inkPrimary]
            let valAttrs: [NSAttributedString.Key: Any] = [.font: t.bodyFont, .foregroundColor: t.inkPrimary]

            let lLabelSize = (leftLabel as NSString).size(withAttributes: labelAttrs)
            let formattedLeft = t.fmt(leftVal)
            let rowMaxW = rightLabel != nil ? (L.contentW * 0.50 - lLabelSize.width - 8) : (L.contentW - lLabelSize.width - 6)
            let leftAttr = NSAttributedString(string: formattedLeft, attributes: valAttrs)
            let leftH = max(lLabelSize.height, measureAttributed(leftAttr, width: max(80, rowMaxW)))

            var rightH: CGFloat = 0
            var rAttr: NSAttributedString? = nil
            var rLabelSize = NSSize.zero
            if let rl = rightLabel {
                rLabelSize = (rl as NSString).size(withAttributes: labelAttrs)
                let rv = t.fmt(rightVal ?? "")
                rAttr = NSAttributedString(string: rv, attributes: valAttrs)
                rightH = max(rLabelSize.height, measureAttributed(rAttr!, width: max(60, L.contentW * 0.48 - rLabelSize.width - 6)))
            }
            let rowH = max(leftH, rightH)
            let baselineOffset = max(0, (lLabelSize.height - t.bodyFont.pointSize) * 0.25)

            canvas.addDraw { _ in
                (leftLabel as NSString).draw(at: NSPoint(x: L.marginLeft, y: y), withAttributes: labelAttrs)
                leftAttr.draw(with: NSRect(x: L.marginLeft + lLabelSize.width + 6, y: y + baselineOffset, width: max(80, rowMaxW), height: rowH), options: [.usesLineFragmentOrigin, .usesFontLeading])

                if let rl = rightLabel, let ra = rAttr {
                    let midX = L.marginLeft + L.contentW * 0.52
                    (rl as NSString).draw(at: NSPoint(x: midX, y: y), withAttributes: labelAttrs)
                    ra.draw(with: NSRect(x: midX + rLabelSize.width + 6, y: y + baselineOffset, width: max(60, L.contentW * 0.48 - rLabelSize.width - 6), height: rowH), options: [.usesLineFragmentOrigin, .usesFontLeading])
                }
            }
            canvas.cursorY += rowH + 3.0
        }

        let orgFull = [options.organization, options.orgContact].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ")
        drawSarabanFieldRow(leftLabel: "ส่วนราชการ", leftVal: orgFull.isEmpty ? "—" : orgFull)

        let docNo = options.documentNumber ?? "—"
        let docDate = options.documentDate ?? OfficialDocumentParser.formatThaiDate(thaiNumerals: t.useThaiDigits)
        drawSarabanFieldRow(leftLabel: "ที่", leftVal: docNo, rightLabel: "วันที่", rightVal: docDate)
        drawSarabanFieldRow(leftLabel: "เรื่อง", leftVal: parsed.detectedTitle)

        // Full-width Saraban divider rule
        let ruleY = canvas.cursorY + 3.0
        canvas.addDraw { _ in
            t.inkPrimary.setStroke()
            let p = NSBezierPath()
            p.lineWidth = 0.9
            p.move(to: NSPoint(x: L.marginLeft, y: ruleY))
            p.line(to: NSPoint(x: pageW - L.marginRight, y: ruleY))
            p.stroke()
        }
        canvas.cursorY = ruleY + 10.0

        // เรียน / อ้างถึง / สิ่งที่ส่งมาด้วย
        if let rec = options.recipient, !rec.isEmpty {
            drawSarabanMetaLine(canvas: canvas, label: "เรียน", value: rec)
        }
        if let ref = options.reference, !ref.isEmpty {
            drawSarabanMetaLine(canvas: canvas, label: "อ้างถึง", value: ref)
        }
        if let att = options.attachments, !att.isEmpty {
            drawSarabanMetaLine(canvas: canvas, label: "สิ่งที่ส่งมาด้วย", value: att)
        }
        canvas.cursorY += 6.0
    }

    // 2. หนังสือภายนอก (Thai Government External Official Letter — Saraban Regulation)
    private static func drawThaiGovExternalHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout
        let hasTHSarabun = NSFont(name: "THSarabunNew", size: 16) != nil

        // Top official emblem zone (centered) + ที่ (left) + ส่วนราชการเจ้าของเรื่อง (right)
        let topY = canvas.cursorY
        let emblemH: CGFloat = 48.0
        canvas.addDraw { _ in
            let cx = L.marginLeft + L.contentW / 2.0
            let r = NSRect(x: cx - 22, y: topY, width: 44, height: 44)
            NSColor(calibratedWhite: 0.78, alpha: 1.0).setStroke()
            let box = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            box.lineWidth = 0.6
            let dash: [CGFloat] = [2.5, 2.0]
            box.setLineDash(dash, count: 2, phase: 0)
            box.stroke()
            let mAttrs: [NSAttributedString.Key: Any] = [
                .font: resolveFont(isGov: true, size: hasTHSarabun ? 11.0 : 8.5),
                .foregroundColor: NSColor(calibratedWhite: 0.50, alpha: 1.0)
            ]
            let mark = "ตราครุฑ"
            let sz = (mark as NSString).size(withAttributes: mAttrs)
            (mark as NSString).draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: mAttrs)
        }

        // Row below emblem: Left "ที่ ..." | Right Org Name & Address (aligned from right column at ~58%)
        let infoY = topY + emblemH + 4.0
        let leftText = t.fmt("ที่  \(options.documentNumber ?? "—")")
        let rightLines = [options.organization, options.orgAddress].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        let rightText = t.fmt(rightLines)

        let pStyle = NSMutableParagraphStyle()
        pStyle.lineSpacing = 2.0
        let leftAttr = NSAttributedString(string: leftText, attributes: [.font: t.bodyFont, .foregroundColor: t.inkPrimary, .paragraphStyle: pStyle])
        let rightAttr = NSAttributedString(string: rightText, attributes: [.font: t.bodyFont, .foregroundColor: t.inkPrimary, .paragraphStyle: pStyle])
        let rightColX = L.marginLeft + L.contentW * 0.56
        let rightColW = L.contentW * 0.44
        let infoH = max(measureAttributed(leftAttr, width: L.contentW * 0.50), measureAttributed(rightAttr, width: rightColW))

        canvas.addDraw { _ in
            leftAttr.draw(with: NSRect(x: L.marginLeft, y: infoY, width: L.contentW * 0.50, height: infoH), options: [.usesLineFragmentOrigin, .usesFontLeading])
            rightAttr.draw(with: NSRect(x: rightColX, y: infoY, width: rightColW, height: infoH), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        canvas.cursorY = infoY + infoH + 6.0

        // Date starting near horizontal center (Saraban standard!)
        let dateText = t.fmt(options.documentDate ?? OfficialDocumentParser.formatThaiDate(thaiNumerals: t.useThaiDigits))
        let dateAttr = NSAttributedString(string: dateText, attributes: [.font: t.bodyFont, .foregroundColor: t.inkPrimary])
        let dateH = measureAttributed(dateAttr, width: L.contentW * 0.55)
        let dateY = canvas.cursorY
        canvas.addDraw { _ in
            dateAttr.draw(at: NSPoint(x: L.marginLeft + L.contentW * 0.46, y: dateY))
        }
        canvas.cursorY += dateH + 8.0

        // Metadata lines: เรื่อง / เรียน / อ้างถึง / สิ่งที่ส่งมาด้วย
        drawSarabanMetaLine(canvas: canvas, label: "เรื่อง", value: parsed.detectedTitle)
        if let rec = options.recipient, !rec.isEmpty {
            drawSarabanMetaLine(canvas: canvas, label: "เรียน", value: rec)
        }
        if let ref = options.reference, !ref.isEmpty {
            drawSarabanMetaLine(canvas: canvas, label: "อ้างถึง", value: ref)
        }
        if let att = options.attachments, !att.isEmpty {
            drawSarabanMetaLine(canvas: canvas, label: "สิ่งที่ส่งมาด้วย", value: att)
        }
        canvas.cursorY += 8.0
    }

    // 3. ประกาศ / คำสั่งราชการ (Thai Government Announcement / Official Order)
    private static func drawThaiGovAnnouncementHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout
        let hasTHSarabun = NSFont(name: "THSarabunNew", size: 16) != nil

        let centerPara = NSMutableParagraphStyle()
        centerPara.alignment = .center
        centerPara.lineSpacing = 3.0

        // Centered emblem indicator
        let topY = canvas.cursorY
        canvas.addDraw { _ in
            let cx = L.marginLeft + L.contentW / 2.0
            let r = NSRect(x: cx - 22, y: topY, width: 44, height: 44)
            NSColor(calibratedWhite: 0.78, alpha: 1.0).setStroke()
            let box = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            box.lineWidth = 0.6
            let dash: [CGFloat] = [2.5, 2.0]
            box.setLineDash(dash, count: 2, phase: 0)
            box.stroke()
            let mAttrs: [NSAttributedString.Key: Any] = [
                .font: resolveFont(isGov: true, size: hasTHSarabun ? 11.0 : 8.5),
                .foregroundColor: NSColor(calibratedWhite: 0.50, alpha: 1.0)
            ]
            let mark = "ตราครุฑ"
            let sz = (mark as NSString).size(withAttributes: mAttrs)
            (mark as NSString).draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: mAttrs)
        }
        canvas.cursorY = topY + 54.0

        if let org = options.organization, !org.isEmpty {
            let orgStr = t.fmt(org)
            let orgAttr = NSAttributedString(string: orgStr, attributes: [.font: t.h2Font, .foregroundColor: t.inkPrimary, .paragraphStyle: centerPara])
            let h = measureAttributed(orgAttr, width: L.contentW)
            let y = canvas.cursorY
            canvas.addDraw { _ in orgAttr.draw(with: NSRect(x: L.marginLeft, y: y, width: L.contentW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
            canvas.cursorY += h + 2.0
        }

        if let docNo = options.documentNumber, !docNo.isEmpty {
            let noStr = t.fmt("ที่ \(docNo)")
            let noAttr = NSAttributedString(string: noStr, attributes: [.font: t.bodyBoldFont, .foregroundColor: t.inkPrimary, .paragraphStyle: centerPara])
            let h = measureAttributed(noAttr, width: L.contentW)
            let y = canvas.cursorY
            canvas.addDraw { _ in noAttr.draw(with: NSRect(x: L.marginLeft, y: y, width: L.contentW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
            canvas.cursorY += h + 2.0
        }

        let subjStr = t.fmt(parsed.detectedTitle.hasPrefix("เรื่อง") ? parsed.detectedTitle : "เรื่อง \(parsed.detectedTitle)")
        let subjAttr = NSAttributedString(string: subjStr, attributes: [.font: t.bodyBoldFont, .foregroundColor: t.inkPrimary, .paragraphStyle: centerPara])
        let sh = measureAttributed(subjAttr, width: L.contentW)
        let sy = canvas.cursorY
        canvas.addDraw { _ in subjAttr.draw(with: NSRect(x: L.marginLeft, y: sy, width: L.contentW, height: sh), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
        canvas.cursorY += sh + 8.0

        // Short centered official divider line
        let ry = canvas.cursorY
        canvas.addDraw { _ in
            t.inkPrimary.setStroke()
            let p = NSBezierPath()
            p.lineWidth = 0.8
            p.move(to: NSPoint(x: L.marginLeft + L.contentW * 0.30, y: ry))
            p.line(to: NSPoint(x: L.marginLeft + L.contentW * 0.70, y: ry))
            p.stroke()
        }
        canvas.cursorY = ry + 12.0
    }

    // 4. รายงานราชการ (Thai Government Formal Audit / Policy Report)
    private static func drawThaiGovReportHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout

        let yStart = canvas.cursorY
        if let org = options.organization, !org.isEmpty {
            let orgAttr = NSAttributedString(string: t.fmt(org), attributes: [.font: t.metaBoldFont, .foregroundColor: t.inkSecondary])
            let oh = measureAttributed(orgAttr, width: L.contentW)
            canvas.addDraw { _ in orgAttr.draw(with: NSRect(x: L.marginLeft, y: yStart, width: L.contentW, height: oh), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
            canvas.cursorY += oh + 2.0
        }

        let titlePara = NSMutableParagraphStyle()
        titlePara.lineSpacing = 3.0
        let titleAttr = NSAttributedString(string: t.fmt(parsed.detectedTitle), attributes: [.font: t.h1Font, .foregroundColor: t.inkPrimary, .paragraphStyle: titlePara])
        let th = measureAttributed(titleAttr, width: L.contentW)
        let ty = canvas.cursorY
        canvas.addDraw { _ in titleAttr.draw(with: NSRect(x: L.marginLeft, y: ty, width: L.contentW, height: th), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
        canvas.cursorY += th + 4.0

        var metaParts: [String] = []
        if let sub = options.subtitle, !sub.isEmpty { metaParts.append(sub) }
        if let no = options.documentNumber, !no.isEmpty { metaParts.append("ที่ \(no)") }
        let dt = options.documentDate ?? OfficialDocumentParser.formatThaiDate(thaiNumerals: t.useThaiDigits)
        metaParts.append("วันที่ \(dt)")
        let metaAttr = NSAttributedString(string: t.fmt(metaParts.joined(separator: "  ·  ")), attributes: [.font: t.metaFont, .foregroundColor: t.inkSecondary])
        let mh = measureAttributed(metaAttr, width: L.contentW)
        let my = canvas.cursorY
        canvas.addDraw { _ in metaAttr.draw(with: NSRect(x: L.marginLeft, y: my, width: L.contentW, height: mh), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
        canvas.cursorY += mh + 8.0

        // Double official rule
        let ry = canvas.cursorY
        canvas.addDraw { _ in
            t.inkPrimary.setStroke()
            let p1 = NSBezierPath(); p1.lineWidth = 1.4
            p1.move(to: NSPoint(x: L.marginLeft, y: ry)); p1.line(to: NSPoint(x: pageW - L.marginRight, y: ry)); p1.stroke()
            let p2 = NSBezierPath(); p2.lineWidth = 0.5
            p2.move(to: NSPoint(x: L.marginLeft, y: ry + 2.5)); p2.line(to: NSPoint(x: pageW - L.marginRight, y: ry + 2.5)); p2.stroke()
        }
        canvas.cursorY = ry + 14.0
    }

    private static func drawSarabanMetaLine(canvas: PageCanvas, label: String, value: String) {
        let t = canvas.theme
        let L = t.layout
        let y = canvas.cursorY
        let labelStr = label + "  "
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: t.bodyBoldFont, .foregroundColor: t.inkPrimary]
        let labelW = max(56.0, (labelStr as NSString).size(withAttributes: labelAttrs).width)
        let valW = L.contentW - labelW
        let valPara = NSMutableParagraphStyle()
        valPara.lineSpacing = 2.0
        let valAttr = NSAttributedString(string: t.fmt(value), attributes: [.font: t.bodyFont, .foregroundColor: t.inkPrimary, .paragraphStyle: valPara])
        let h = max(t.bodyFont.pointSize + 6, measureAttributed(valAttr, width: valW))

        canvas.addDraw { _ in
            (labelStr as NSString).draw(at: NSPoint(x: L.marginLeft, y: y), withAttributes: labelAttrs)
            valAttr.draw(with: NSRect(x: L.marginLeft + labelW, y: y, width: valW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        canvas.cursorY += h + 2.0
    }

    // 5. Corporate Executive / Technical Report (เอกชน: รายงานผู้บริหาร)
    private static func drawCorporateReportHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout
        let y0 = canvas.cursorY

        // Crisp 3pt institutional top bar (Zero AI Slop: solid formal navy/accent, no gradients)
        canvas.addDraw { _ in
            t.accent.setFill()
            NSRect(x: L.marginLeft, y: y0, width: L.contentW, height: 3.0).fill()
        }
        canvas.cursorY = y0 + 12.0

        // Top org + doc ID / classification metadata row
        let orgName = options.organization ?? ""
        let rightMeta = [options.documentNumber, options.classification].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        if !orgName.isEmpty || !rightMeta.isEmpty {
            let y = canvas.cursorY
            let leftAttr = NSAttributedString(string: orgName, attributes: [.font: t.metaBoldFont, .foregroundColor: t.accent])
            let rightAttr = NSAttributedString(string: rightMeta, attributes: [.font: t.metaBoldFont, .foregroundColor: t.inkSecondary])
            let rSize = rightAttr.size()
            canvas.addDraw { _ in
                if !orgName.isEmpty { leftAttr.draw(at: NSPoint(x: L.marginLeft, y: y)) }
                if !rightMeta.isEmpty { rightAttr.draw(at: NSPoint(x: pageW - L.marginRight - rSize.width, y: y)) }
            }
            canvas.cursorY += max(leftAttr.size().height, rSize.height) + 4.0
        }

        // Title
        let titlePara = NSMutableParagraphStyle()
        titlePara.lineSpacing = 3.5
        let titleAttr = NSAttributedString(string: parsed.detectedTitle, attributes: [.font: t.h1Font, .foregroundColor: t.inkPrimary, .paragraphStyle: titlePara])
        let th = measureAttributed(titleAttr, width: L.contentW)
        let ty = canvas.cursorY
        canvas.addDraw { _ in titleAttr.draw(with: NSRect(x: L.marginLeft, y: ty, width: L.contentW, height: th), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
        canvas.cursorY += th + 5.0

        // Subtitle + date strip
        let defaultDate = t.isThaiPrimary ? OfficialDocumentParser.formatThaiDate() : OfficialDocumentParser.formatISODate()
        let dateStr = options.documentDate ?? defaultDate
        var subParts: [String] = []
        if let sub = options.subtitle, !sub.isEmpty { subParts.append(sub) }
        subParts.append(t.isThaiPrimary ? "วันที่ \(dateStr)" : "Issued \(dateStr)")
        if let sender = options.sender, !sender.isEmpty { subParts.append(sender) }

        let subAttr = NSAttributedString(string: subParts.joined(separator: "  ·  "), attributes: [.font: t.metaFont, .foregroundColor: t.inkSecondary])
        let sh = measureAttributed(subAttr, width: L.contentW)
        let sy = canvas.cursorY
        canvas.addDraw { _ in subAttr.draw(with: NSRect(x: L.marginLeft, y: sy, width: L.contentW, height: sh), options: [.usesLineFragmentOrigin, .usesFontLeading]) }
        canvas.cursorY += sh + 10.0

        // Hairline divider
        let ry = canvas.cursorY
        canvas.addDraw { _ in
            t.borderColor.setStroke()
            let p = NSBezierPath(); p.lineWidth = 0.75
            p.move(to: NSPoint(x: L.marginLeft, y: ry)); p.line(to: NSPoint(x: pageW - L.marginRight, y: ry)); p.stroke()
        }
        canvas.cursorY = ry + 12.0
    }

    // 6. Corporate Internal Memo / Policy / SOP (เอกชน: บันทึกภายในองค์กร)
    private static func drawCorporateMemoHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout
        let y0 = canvas.cursorY

        let memoBanner = t.isThaiPrimary ? "บันทึกข้อความภายใน (INTERNAL MEMORANDUM)" : "INTERNAL MEMORANDUM"
        canvas.addDraw { _ in
            t.accent.setFill()
            NSRect(x: L.marginLeft, y: y0, width: L.contentW, height: 3.0).fill()
            if let org = options.organization, !org.isEmpty {
                (org as NSString).draw(at: NSPoint(x: L.marginLeft, y: y0 + 10), withAttributes: [.font: t.metaBoldFont, .foregroundColor: t.accent])
            }
            let bAttr = NSAttributedString(string: memoBanner, attributes: [.font: t.h2Font, .foregroundColor: t.inkPrimary])
            bAttr.draw(at: NSPoint(x: L.marginLeft, y: y0 + 25))
        }
        canvas.cursorY = y0 + 52.0

        // Structured 2-column Memo Metadata Box
        let dt = options.documentDate ?? (t.isThaiPrimary ? OfficialDocumentParser.formatThaiDate() : OfficialDocumentParser.formatISODate())
        let fields: [(String, String)] = [
            (t.isThaiPrimary ? "เรียน (TO)" : "TO", options.recipient ?? "—"),
            (t.isThaiPrimary ? "จาก (FROM)" : "FROM", options.sender ?? (options.organization ?? "—")),
            (t.isThaiPrimary ? "วันที่ (DATE)" : "DATE", dt),
            (t.isThaiPrimary ? "เลขที่อ้างอิง (REF)" : "REF NO.", options.documentNumber ?? "—"),
            (t.isThaiPrimary ? "เรื่อง (SUBJECT)" : "SUBJECT", parsed.detectedTitle)
        ]

        let boxY = canvas.cursorY
        var curY = boxY + 8.0
        var rowFrames: [(CGFloat, String, NSAttributedString, CGFloat)] = []
        let labelColW: CGFloat = 110.0
        let valColW = L.contentW - labelColW - 24.0
        for (lbl, val) in fields {
            let vAttr = NSAttributedString(string: val, attributes: [
                .font: lbl.contains("SUBJECT") ? t.bodyBoldFont : t.bodyFont,
                .foregroundColor: t.inkPrimary
            ])
            let h = max(16.0, measureAttributed(vAttr, width: valColW))
            rowFrames.append((curY, lbl, vAttr, h))
            curY += h + 5.0
        }
        let boxH = (curY - boxY) + 4.0

        canvas.addDraw { _ in
            let rect = NSRect(x: L.marginLeft, y: boxY, width: L.contentW, height: boxH)
            t.tableZebraFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            t.borderColor.setStroke()
            let stroke = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            stroke.lineWidth = 0.6
            stroke.stroke()

            for (ry, lbl, vAttr, h) in rowFrames {
                (lbl as NSString).draw(at: NSPoint(x: L.marginLeft + 10, y: ry), withAttributes: [.font: t.metaBoldFont, .foregroundColor: t.inkSecondary])
                vAttr.draw(with: NSRect(x: L.marginLeft + labelColW + 10, y: ry - 1, width: valColW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
        canvas.cursorY = boxY + boxH + 14.0
    }

    // 7. Corporate Business Letter / Proposal (เอกชน: หนังสือธุรกิจ / ข้อเสนอโครงการ)
    private static func drawCorporateLetterHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout
        let y0 = canvas.cursorY

        // Letterhead
        canvas.addDraw { _ in
            t.accent.setFill()
            NSRect(x: L.marginLeft, y: y0, width: L.contentW, height: 3.0).fill()
        }
        canvas.cursorY = y0 + 10.0

        let orgName = options.organization ?? "Organization"
        let orgAttr = NSAttributedString(string: orgName, attributes: [.font: t.h2Font, .foregroundColor: t.accent])
        let orgSubLines = [options.orgAddress, options.orgContact, options.taxId.map { "เลขประจำตัวผู้เสียภาษี \($0)" }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        let orgSubAttr = NSAttributedString(string: orgSubLines, attributes: [.font: t.metaFont, .foregroundColor: t.inkSecondary])
        let oy = canvas.cursorY
        let oh1 = measureAttributed(orgAttr, width: L.contentW)
        let oh2 = orgSubLines.isEmpty ? 0 : measureAttributed(orgSubAttr, width: L.contentW)
        canvas.addDraw { _ in
            orgAttr.draw(with: NSRect(x: L.marginLeft, y: oy, width: L.contentW, height: oh1), options: [.usesLineFragmentOrigin, .usesFontLeading])
            if oh2 > 0 {
                orgSubAttr.draw(with: NSRect(x: L.marginLeft, y: oy + oh1 + 2, width: L.contentW, height: oh2), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        }
        canvas.cursorY = oy + oh1 + (oh2 > 0 ? oh2 + 8 : 6)

        // Divider
        let ry = canvas.cursorY
        canvas.addDraw { _ in
            t.borderColor.setStroke()
            let p = NSBezierPath(); p.lineWidth = 0.7
            p.move(to: NSPoint(x: L.marginLeft, y: ry)); p.line(to: NSPoint(x: pageW - L.marginRight, y: ry)); p.stroke()
        }
        canvas.cursorY = ry + 10.0

        // Ref + Date row
        let dt = options.documentDate ?? (t.isThaiPrimary ? OfficialDocumentParser.formatThaiDate() : OfficialDocumentParser.formatISODate())
        let leftRef = options.documentNumber.map { (t.isThaiPrimary ? "เลขที่ " : "Ref: ") + $0 } ?? ""
        let rightDate = (t.isThaiPrimary ? "วันที่ " : "Date: ") + dt
        let dy = canvas.cursorY
        let dateSz = (rightDate as NSString).size(withAttributes: [.font: t.bodyFont])
        canvas.addDraw { _ in
            if !leftRef.isEmpty {
                (leftRef as NSString).draw(at: NSPoint(x: L.marginLeft, y: dy), withAttributes: [.font: t.bodyFont, .foregroundColor: t.inkPrimary])
            }
            (rightDate as NSString).draw(at: NSPoint(x: pageW - L.marginRight - dateSz.width, y: dy), withAttributes: [.font: t.bodyFont, .foregroundColor: t.inkPrimary])
        }
        canvas.cursorY += dateSz.height + 10.0

        // Subject & Recipient
        let subjLbl = t.isThaiPrimary ? "เรื่อง" : "Subject:"
        let recLbl = t.isThaiPrimary ? "เรียน" : "Attention:"
        drawCorporateMetaLine(canvas: canvas, label: subjLbl, value: parsed.detectedTitle, boldValue: true)
        if let rec = options.recipient, !rec.isEmpty {
            let fullRec = [rec, options.recipientAddress].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            drawCorporateMetaLine(canvas: canvas, label: recLbl, value: fullRec, boldValue: false)
        }
        if let ref = options.reference, !ref.isEmpty {
            drawCorporateMetaLine(canvas: canvas, label: t.isThaiPrimary ? "อ้างถึง" : "Reference:", value: ref, boldValue: false)
        }
        if let att = options.attachments, !att.isEmpty {
            drawCorporateMetaLine(canvas: canvas, label: t.isThaiPrimary ? "สิ่งที่ส่งมาด้วย" : "Attachments:", value: att, boldValue: false)
        }
        canvas.cursorY += 8.0
    }

    private static func drawCorporateMetaLine(canvas: PageCanvas, label: String, value: String, boldValue: Bool) {
        let t = canvas.theme
        let L = t.layout
        let y = canvas.cursorY
        let labelW: CGFloat = 78.0
        let valW = L.contentW - labelW
        let pStyle = NSMutableParagraphStyle(); pStyle.lineSpacing = 2.5
        let valAttr = NSAttributedString(string: value, attributes: [
            .font: boldValue ? t.bodyBoldFont : t.bodyFont,
            .foregroundColor: t.inkPrimary,
            .paragraphStyle: pStyle
        ])
        let h = max(16.0, measureAttributed(valAttr, width: valW))
        canvas.addDraw { _ in
            (label as NSString).draw(at: NSPoint(x: L.marginLeft, y: y), withAttributes: [.font: t.bodyBoldFont, .foregroundColor: t.inkSecondary])
            valAttr.draw(with: NSRect(x: L.marginLeft + labelW, y: y, width: valW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        canvas.cursorY += h + 4.0
    }

    // 8. Corporate Quotation / Invoice / Tax Invoice (เอกชน: ใบเสนอราคา / ใบแจ้งหนี้)
    private static func drawCorporateInvoiceHeader(canvas: PageCanvas, parsed: ParsedOfficialDocument, options: OfficialDocumentOptions) {
        let t = canvas.theme
        let L = t.layout
        let y0 = canvas.cursorY

        canvas.addDraw { _ in
            t.accent.setFill()
            NSRect(x: L.marginLeft, y: y0, width: L.contentW, height: 4.0).fill()
        }
        canvas.cursorY = y0 + 14.0

        // Split header: Left = Company Info | Right = Document Title & Number Box
        let leftW = L.contentW * 0.56
        let rightW = L.contentW * 0.40
        let rightX = L.marginLeft + L.contentW - rightW

        let orgName = options.organization ?? "Company Name"
        let orgDetails = [
            options.orgAddress,
            options.taxId.map { (t.isThaiPrimary ? "เลขประจำตัวผู้เสียภาษี: " : "Tax ID: ") + $0 },
            options.orgContact
        ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")

        let orgNameAttr = NSAttributedString(string: orgName, attributes: [.font: t.h2Font, .foregroundColor: t.inkPrimary])
        let detailPara = NSMutableParagraphStyle(); detailPara.lineSpacing = 2.2
        let orgDetAttr = NSAttributedString(string: orgDetails, attributes: [.font: t.metaFont, .foregroundColor: t.inkSecondary, .paragraphStyle: detailPara])
        let leftH = measureAttributed(orgNameAttr, width: leftW) + 4 + measureAttributed(orgDetAttr, width: leftW)

        let rightPara = NSMutableParagraphStyle(); rightPara.alignment = .right; rightPara.lineSpacing = 2.5
        let docTitleAttr = NSAttributedString(string: parsed.detectedTitle, attributes: [.font: t.h1Font, .foregroundColor: t.accent, .paragraphStyle: rightPara])
        let subTitleAttr = NSAttributedString(string: options.subtitle ?? "", attributes: [.font: t.metaBoldFont, .foregroundColor: t.inkSecondary, .paragraphStyle: rightPara])
        let dt = options.documentDate ?? (t.isThaiPrimary ? OfficialDocumentParser.formatThaiDate() : OfficialDocumentParser.formatISODate())
        let metaLines = [
            options.documentNumber.map { (t.isThaiPrimary ? "เลขที่เอกสาร: " : "No.: ") + $0 },
            (t.isThaiPrimary ? "วันที่: " : "Date: ") + dt,
            options.reference.map { (t.isThaiPrimary ? "อ้างอิง / ยืนราคา: " : "Ref / Valid: ") + $0 }
        ].compactMap { $0 }.joined(separator: "\n")
        let metaBoxAttr = NSAttributedString(string: metaLines, attributes: [.font: t.metaFont, .foregroundColor: t.inkPrimary, .paragraphStyle: rightPara])

        let dtH = measureAttributed(docTitleAttr, width: rightW)
        let stH = (options.subtitle?.isEmpty == false) ? measureAttributed(subTitleAttr, width: rightW) + 2 : 0
        let mbH = measureAttributed(metaBoxAttr, width: rightW)
        let rightH = dtH + stH + mbH + 6
        let headerH = max(leftH, rightH)
        let hy = canvas.cursorY

        canvas.addDraw { _ in
            let h1 = measureAttributed(orgNameAttr, width: leftW)
            orgNameAttr.draw(with: NSRect(x: L.marginLeft, y: hy, width: leftW, height: h1), options: [.usesLineFragmentOrigin, .usesFontLeading])
            orgDetAttr.draw(with: NSRect(x: L.marginLeft, y: hy + h1 + 3, width: leftW, height: leftH - h1), options: [.usesLineFragmentOrigin, .usesFontLeading])

            docTitleAttr.draw(with: NSRect(x: rightX, y: hy - 2, width: rightW, height: dtH), options: [.usesLineFragmentOrigin, .usesFontLeading])
            if stH > 0 {
                subTitleAttr.draw(with: NSRect(x: rightX, y: hy + dtH, width: rightW, height: stH), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            metaBoxAttr.draw(with: NSRect(x: rightX, y: hy + dtH + stH + 4, width: rightW, height: mbH), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        canvas.cursorY = hy + headerH + 10.0

        // Customer / Bill-To Card
        if let rec = options.recipient, !rec.isEmpty {
            let billTitle = t.isThaiPrimary ? "ข้อมูลลูกค้า / ผู้รับเอกสาร (BILL TO)" : "BILL TO"
            let billBody = [rec, options.recipientAddress].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            let bodyPara = NSMutableParagraphStyle(); bodyPara.lineSpacing = 2.5
            let bodyAttr = NSAttributedString(string: billBody, attributes: [.font: t.bodyFont, .foregroundColor: t.inkPrimary, .paragraphStyle: bodyPara])
            let bh = measureAttributed(bodyAttr, width: L.contentW - 22)
            let cardH = 16 + bh + 14
            let cy = canvas.cursorY
            canvas.addDraw { _ in
                let r = NSRect(x: L.marginLeft, y: cy, width: L.contentW, height: cardH)
                t.tableZebraFill.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                t.borderColor.setStroke()
                let s = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4); s.lineWidth = 0.6; s.stroke()
                (billTitle as NSString).draw(at: NSPoint(x: L.marginLeft + 10, y: cy + 7), withAttributes: [.font: t.metaBoldFont, .foregroundColor: t.accent])
                bodyAttr.draw(with: NSRect(x: L.marginLeft + 10, y: cy + 22, width: L.contentW - 22, height: bh), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            canvas.cursorY = cy + cardH + 14.0
        } else {
            let ry = canvas.cursorY
            canvas.addDraw { _ in
                t.borderColor.setStroke()
                let p = NSBezierPath(); p.lineWidth = 0.7
                p.move(to: NSPoint(x: L.marginLeft, y: ry)); p.line(to: NSPoint(x: pageW - L.marginRight, y: ry)); p.stroke()
            }
            canvas.cursorY = ry + 12.0
        }
    }

    // MARK: - Block Rendering

    private static func drawBlock(_ block: DocBlock, canvas: PageCanvas) {
        switch block {
        case .heading(let level, let text):
            drawHeading(level: level, text: text, canvas: canvas)
        case .paragraph(let text, let indented):
            drawParagraph(text: text, indented: indented, canvas: canvas)
        case .bulletItem(let text, let level):
            drawListItem(marker: "•", text: text, level: level, canvas: canvas)
        case .numberedItem(let marker, let text, let level):
            drawListItem(marker: canvas.theme.fmt(marker), text: text, level: level, canvas: canvas)
        case .blockquote(let text):
            drawBlockquote(text: text, canvas: canvas)
        case .codeBlock(_, let code):
            drawCodeBlock(code: code, canvas: canvas)
        case .table(let headers, let alignments, let rows):
            drawVectorTable(headers: headers, alignments: alignments, rows: rows, canvas: canvas)
        case .kpiGrid(let cards):
            drawKPIGrid(cards: cards, canvas: canvas)
        case .totalsBox(let rows, let amountInWords):
            drawTotalsBox(rows: rows, amountInWords: amountInWords, canvas: canvas)
        case .horizontalRule:
            drawHorizontalRule(canvas: canvas)
        case .spacer(let pts):
            canvas.cursorY += pts
        }
    }

    private static func drawHeading(level: Int, text: String, canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        let font: NSFont = (level == 1) ? t.h1Font : (level == 2 ? t.h2Font : (level == 3 ? t.h3Font : t.h4Font))
        let topSpace: CGFloat = (level <= 2) ? (t.isGov ? 10.0 : 14.0) : (t.isGov ? 6.0 : 9.0)
        let bottomSpace: CGFloat = t.isGov ? 4.0 : 6.0

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2.5
        let attr = NSAttributedString(string: t.fmt(text), attributes: [
            .font: font,
            .foregroundColor: (level == 2 && !t.isGov) ? t.accent : t.inkPrimary,
            .paragraphStyle: para
        ])
        let h = measureAttributed(attr, width: L.contentW)

        // Keep heading with at least 76pt of following content (e.g. a table header + first row) to prevent orphan headings!
        canvas.ensureSpace(topSpace + h + bottomSpace + 76.0)
        if canvas.cursorY > L.contentTopY + 4.0 {
            canvas.cursorY += topSpace
        }
        let y = canvas.cursorY
        canvas.addDraw { _ in
            attr.draw(with: NSRect(x: L.marginLeft, y: y, width: L.contentW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            if level == 2 && !t.isGov {
                t.borderColor.setStroke()
                let u = NSBezierPath(); u.lineWidth = 0.5
                u.move(to: NSPoint(x: L.marginLeft, y: y + h + 2))
                u.line(to: NSPoint(x: pageW - L.marginRight, y: y + h + 2))
                u.stroke()
            }
        }
        canvas.cursorY += h + bottomSpace + (level == 2 && !t.isGov ? 3.0 : 0.0)
    }

    private static func drawParagraph(text: String, indented: Bool, canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        let para = NSMutableParagraphStyle()
        para.lineSpacing = t.isGov ? 3.0 : 4.0
        if indented {
            // Official Thai Saraban first-line indent: 2.5 cm (~71pt)
            para.firstLineHeadIndent = 71.0
        }
        let attr = buildInlineAttributed(text, theme: t, baseFont: t.bodyFont, boldFont: t.bodyBoldFont, textColor: t.inkPrimary, paragraphStyle: para)
        drawPaginatedAttributedText(attr, x: L.marginLeft, width: L.contentW, bottomSpacing: t.isGov ? 5.0 : 7.0, canvas: canvas)
    }

    private static func drawListItem(marker: String, text: String, level: Int, canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        let baseIndent: CGFloat = t.isGov ? (level == 0 ? 36.0 : 58.0) : (level == 0 ? 10.0 : 26.0)
        let markerAttrs: [NSAttributedString.Key: Any] = [.font: t.bodyBoldFont, .foregroundColor: t.isGov ? t.inkPrimary : t.accent]
        let markerW = max(16.0, (marker as NSString).size(withAttributes: markerAttrs).width + 6.0)
        let textX = L.marginLeft + baseIndent + markerW
        let textW = L.contentW - baseIndent - markerW

        let para = NSMutableParagraphStyle()
        para.lineSpacing = t.isGov ? 2.5 : 3.5
        let attr = buildInlineAttributed(text, theme: t, baseFont: t.bodyFont, boldFont: t.bodyBoldFont, textColor: t.inkPrimary, paragraphStyle: para)
        let h = measureAttributed(attr, width: textW)

        canvas.ensureSpace(min(h, 40.0))
        let y = canvas.cursorY
        canvas.addDraw { _ in
            (marker as NSString).draw(at: NSPoint(x: L.marginLeft + baseIndent, y: y), withAttributes: markerAttrs)
        }
        drawPaginatedAttributedText(attr, x: textX, width: textW, bottomSpacing: t.isGov ? 3.0 : 4.5, canvas: canvas)
    }

    private static func drawBlockquote(text: String, canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        let padX: CGFloat = 12.0
        let padY: CGFloat = 7.0
        let textW = L.contentW - padX * 2 - 4.0
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3.5
        let attr = buildInlineAttributed(text, theme: t, baseFont: t.bodyFont, boldFont: t.bodyBoldFont, textColor: t.inkSecondary, paragraphStyle: para)
        let h = measureAttributed(attr, width: textW)
        let boxH = h + padY * 2

        if boxH > (L.contentBottomY - L.contentTopY) - 8 {
            drawPaginatedAttributedText(attr, x: L.marginLeft + padX + 3.0, width: textW, bottomSpacing: 8.0, canvas: canvas)
            return
        }

        canvas.ensureSpace(boxH + 6.0)
        let y = canvas.cursorY
        canvas.addDraw { _ in
            let rect = NSRect(x: L.marginLeft, y: y, width: L.contentW, height: boxH)
            t.tableZebraFill.setFill()
            rect.fill()
            t.accent.setFill()
            NSRect(x: L.marginLeft, y: y, width: 3.0, height: boxH).fill()
            attr.draw(with: NSRect(x: L.marginLeft + padX + 3.0, y: y + padY, width: textW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        canvas.cursorY += boxH + 8.0
    }

    private static func drawCodeBlock(code: String, canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        let padX: CGFloat = 10.0
        let padY: CGFloat = 8.0
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2.5
        let attr = NSAttributedString(string: code, attributes: [
            .font: t.monoFont,
            .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.15, blue: 0.22, alpha: 1.0),
            .paragraphStyle: para
        ])
        let innerW = L.contentW - padX * 2
        let h = measureAttributed(attr, width: innerW)
        let boxH = h + padY * 2

        // Longer than a page: paginate the code line by line instead of drawing a box that runs off the page.
        if boxH > (L.contentBottomY - L.contentTopY) - 8 {
            drawPaginatedAttributedText(attr, x: L.marginLeft + padX, width: innerW, bottomSpacing: 9.0, canvas: canvas)
            return
        }

        canvas.ensureSpace(min(boxH + 8.0, canvas.theme.layout.contentBottomY - canvas.theme.layout.contentTopY))
        let y = canvas.cursorY
        canvas.addDraw { _ in
            let rect = NSRect(x: L.marginLeft, y: y, width: L.contentW, height: boxH)
            t.codeFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            t.borderColor.setStroke()
            let stroke = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            stroke.lineWidth = 0.5
            stroke.stroke()
            attr.draw(with: NSRect(x: L.marginLeft + padX, y: y + padY, width: innerW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        canvas.cursorY += boxH + 9.0
    }

    private static func drawHorizontalRule(canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        canvas.ensureSpace(14.0)
        let y = canvas.cursorY + 6.0
        canvas.addDraw { _ in
            t.borderColor.setStroke()
            let p = NSBezierPath(); p.lineWidth = 0.6
            p.move(to: NSPoint(x: L.marginLeft, y: y))
            p.line(to: NSPoint(x: pageW - L.marginRight, y: y))
            p.stroke()
        }
        canvas.cursorY += 13.0
    }

    // MARK: - KPI Summary Grid (Corporate Executive Reports)

    private static func drawKPIGrid(cards: [DocKPICard], canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        let cols = min(4, max(1, cards.count))
        let gap: CGFloat = 8.0
        let cardW = (L.contentW - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let valFont = resolveFont(isGov: false, size: 15.5, bold: true, tabular: true)

        var idx = 0
        while idx < cards.count {
            let slice = Array(cards[idx..<min(cards.count, idx + cols)])
            let padX: CGFloat = 9.0
            let padY: CGFloat = 8.0
            let innerW = cardW - padX * 2

            var maxCardH: CGFloat = 54.0
            for card in slice {
                let lh = measureAttributed(NSAttributedString(string: t.fmt(card.label), attributes: [.font: t.metaFont]), width: innerW)
                let vh = measureAttributed(NSAttributedString(string: t.fmt(card.value), attributes: [.font: valFont]), width: innerW)
                let nh = card.note.map { measureAttributed(NSAttributedString(string: t.fmt($0), attributes: [.font: t.metaFont]), width: innerW) + 2 } ?? 0
                maxCardH = max(maxCardH, padY * 2 + lh + 3 + vh + nh)
            }

            canvas.ensureSpace(maxCardH + 10.0)
            let y = canvas.cursorY

            for (cIdx, card) in slice.enumerated() {
                let x = L.marginLeft + CGFloat(cIdx) * (cardW + gap)
                let lblAttr = NSAttributedString(string: t.fmt(card.label), attributes: [.font: t.metaFont, .foregroundColor: t.inkSecondary])
                let valAttr = NSAttributedString(string: t.fmt(card.value), attributes: [.font: valFont, .foregroundColor: t.inkPrimary])
                let noteAttr = card.note.map { NSAttributedString(string: t.fmt($0), attributes: [.font: t.metaFont, .foregroundColor: t.accent]) }
                let lh = measureAttributed(lblAttr, width: innerW)
                let vh = measureAttributed(valAttr, width: innerW)

                canvas.addDraw { _ in
                    let r = NSRect(x: x, y: y, width: cardW, height: maxCardH)
                    NSColor.white.setFill()
                    NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                    t.borderColor.setStroke()
                    let s = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4); s.lineWidth = 0.6; s.stroke()
                    // Thin top accent line inside card
                    t.accent.setFill()
                    NSRect(x: x + 0.5, y: y + 0.5, width: cardW - 1.0, height: 2.0).fill()

                    lblAttr.draw(with: NSRect(x: x + padX, y: y + padY + 1, width: innerW, height: lh), options: [.usesLineFragmentOrigin, .usesFontLeading])
                    valAttr.draw(with: NSRect(x: x + padX, y: y + padY + lh + 4, width: innerW, height: vh), options: [.usesLineFragmentOrigin, .usesFontLeading])
                    if let na = noteAttr {
                        na.draw(with: NSRect(x: x + padX, y: y + padY + lh + vh + 6, width: innerW, height: maxCardH - padY - lh - vh - 6), options: [.usesLineFragmentOrigin, .usesFontLeading])
                    }
                }
            }
            canvas.cursorY += maxCardH + 10.0
            idx += cols
        }
    }

    // MARK: - Totals Summary Box (Corporate Quotations / Invoices)

    private static func drawTotalsBox(rows: [(label: String, value: String, isGrandTotal: Bool)], amountInWords: String?, canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        let boxW = min(L.contentW * 0.52, 270.0)
        let boxX = pageW - L.marginRight - boxW
        let rowPadY: CGFloat = 5.5
        let rowH: CGFloat = 22.0
        let totalH = CGFloat(rows.count) * rowH + (amountInWords != nil ? 24.0 : 0.0) + 8.0

        canvas.ensureSpace(totalH + 10.0)
        let startY = canvas.cursorY

        // Amount in Thai/English words on the left side aligned with totals box!
        if let words = amountInWords, !words.isEmpty {
            let leftW = boxX - L.marginLeft - 14.0
            if leftW > 100 {
                let wAttr = NSAttributedString(string: t.fmt(words), attributes: [.font: t.bodyBoldFont, .foregroundColor: t.inkPrimary])
                let wh = measureAttributed(wAttr, width: leftW - 16)
                canvas.addDraw { _ in
                    let r = NSRect(x: L.marginLeft, y: startY, width: leftW, height: max(30, wh + 14))
                    t.tableZebraFill.setFill()
                    NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                    t.borderColor.setStroke()
                    let s = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4); s.lineWidth = 0.6; s.stroke()
                    wAttr.draw(with: NSRect(x: L.marginLeft + 8, y: startY + 7, width: leftW - 16, height: wh), options: [.usesLineFragmentOrigin, .usesFontLeading])
                }
            }
        }

        var y = startY
        for row in rows {
            let ry = y
            let lblFont = row.isGrandTotal ? t.tableBodyBoldFont : t.tableBodyFont
            let valFont = row.isGrandTotal ? resolveFont(isGov: false, size: 11.0, bold: true, tabular: true) : t.tableBodyFont
            let textColor = row.isGrandTotal ? NSColor.white : t.inkPrimary
            let valPara = NSMutableParagraphStyle(); valPara.alignment = .right
            let lblAttr = NSAttributedString(string: t.fmt(row.label), attributes: [.font: lblFont, .foregroundColor: textColor])
            let valAttr = NSAttributedString(string: t.fmt(row.value), attributes: [.font: valFont, .foregroundColor: textColor, .paragraphStyle: valPara])

            canvas.addDraw { _ in
                let r = NSRect(x: boxX, y: ry, width: boxW, height: rowH)
                if row.isGrandTotal {
                    t.accent.setFill()
                    r.fill()
                } else {
                    NSColor.white.setFill()
                    r.fill()
                    t.borderColor.setStroke()
                    let b = NSBezierPath(); b.lineWidth = 0.5
                    b.move(to: NSPoint(x: boxX, y: ry + rowH)); b.line(to: NSPoint(x: boxX + boxW, y: ry + rowH)); b.stroke()
                }
                lblAttr.draw(at: NSPoint(x: boxX + 8, y: ry + rowPadY - 1))
                valAttr.draw(with: NSRect(x: boxX + boxW * 0.48, y: ry + rowPadY - 1, width: boxW * 0.52 - 8, height: rowH), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            y += rowH
        }
        canvas.cursorY = max(startY + totalH, y + 10.0)
    }

    // MARK: - Custom Proportional Vector Table Renderer (Zero Overlap + Multi-Page Header Repeat!)

    private static func drawVectorTable(
        headers: [String],
        alignments: [DocColumnAlign],
        rows: [[String]],
        canvas: PageCanvas
    ) {
        let t = canvas.theme
        let L = t.layout
        let colCount = max(1, headers.count)
        let padX: CGFloat = 6.5
        let padY: CGFloat = 5.0

        // Step 1: Compute proportional column widths from actual header + content widths
        var desiredWidths = Array(repeating: CGFloat(0), count: colCount)
        for c in 0..<colCount {
            let hStr = t.fmt(headers[c].replacingOccurrences(of: "**", with: ""))
            let hW = (hStr as NSString).size(withAttributes: [.font: t.tableHeaderFont]).width + padX * 2 + 4
            var maxCellW = hW
            for row in rows.prefix(40) where c < row.count {
                let clean = t.fmt(row[c].replacingOccurrences(of: "**", with: ""))
                let cw = (clean as NSString).size(withAttributes: [.font: t.tableBodyFont]).width + padX * 2 + 4
                // Cap outlier single-line measure so one huge description column doesn't crush all other columns
                maxCellW = max(maxCellW, min(cw, L.contentW * 0.45))
            }
            // Minimum sensible column width so narrow numeric/code columns never clip
            let minColW: CGFloat = colCount <= 4 ? 54.0 : (colCount <= 6 ? 42.0 : 34.0)
            desiredWidths[c] = max(minColW, maxCellW)
        }

        let totalDesired = desiredWidths.reduce(0, +)
        var colWidths: [CGFloat]
        if totalDesired <= L.contentW {
            // Distribute leftover width proportionally so the table spans cleanly full width
            let scale = L.contentW / max(1, totalDesired)
            colWidths = desiredWidths.map { $0 * scale }
        } else {
            // Shrink proportionally while preserving readable minimum widths
            let minW: CGFloat = max(28.0, min(46.0, L.contentW / CGFloat(colCount) * 0.58))
            let shrinkable = desiredWidths.map { max(0, $0 - minW) }
            let sumShrinkable = shrinkable.reduce(0, +)
            let excess = totalDesired - L.contentW
            if sumShrinkable > 1 {
                colWidths = zip(desiredWidths, shrinkable).map { w, sh in
                    max(minW, w - excess * (sh / sumShrinkable))
                }
            } else {
                colWidths = Array(repeating: L.contentW / CGFloat(colCount), count: colCount)
            }
            // Normalize exact sum to L.contentW
            let sumNow = colWidths.reduce(0, +)
            if abs(sumNow - L.contentW) > 0.1 {
                let adj = L.contentW / sumNow
                colWidths = colWidths.map { $0 * adj }
            }
        }

        // Precompute cell attributed strings & row heights
        func buildRowAttrs(_ cells: [String], isHeader: Bool) -> ([NSAttributedString], CGFloat) {
            var attrs: [NSAttributedString] = []
            var maxH: CGFloat = isHeader ? 22.0 : 19.0
            for c in 0..<colCount {
                let raw = c < cells.count ? cells[c] : ""
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 2.0
                switch alignments[min(c, alignments.count - 1)] {
                case .left: para.alignment = .left
                case .center: para.alignment = .center
                case .right: para.alignment = .right
                }
                let isBoldRow = isHeader || (raw.hasPrefix("**") && raw.hasSuffix("**"))
                let font = isHeader ? t.tableHeaderFont : (isBoldRow ? t.tableBodyBoldFont : t.tableBodyFont)
                let color = isHeader ? t.tableHeaderText : t.inkPrimary
                let attr = buildInlineAttributed(raw, theme: t, baseFont: font, boldFont: isHeader ? t.tableHeaderFont : t.tableBodyBoldFont, textColor: color, paragraphStyle: para)
                let innerW = max(12.0, colWidths[c] - padX * 2)
                let h = measureAttributed(attr, width: innerW) + padY * 2
                maxH = max(maxH, h)
                attrs.append(attr)
            }
            return (attrs, maxH)
        }

        let (headerAttrs, headerH) = buildRowAttrs(headers, isHeader: true)

        func emitRow(attrs: [NSAttributedString], rowH: CGFloat, fillColor: NSColor?, isHeader: Bool) {
            let y = canvas.cursorY
            canvas.addDraw { _ in
                if let fill = fillColor {
                    fill.setFill()
                    NSRect(x: L.marginLeft, y: y, width: L.contentW, height: rowH).fill()
                }
                var x = L.marginLeft
                for c in 0..<colCount {
                    let cw = colWidths[c]
                    let cellRect = NSRect(x: x, y: y, width: cw, height: rowH)
                    t.borderColor.setStroke()
                    let border = NSBezierPath(rect: cellRect)
                    border.lineWidth = isHeader ? 0.65 : 0.45
                    border.stroke()

                    let innerRect = NSRect(x: x + padX, y: y + padY, width: max(8, cw - padX * 2), height: rowH - padY * 2)
                    attrs[c].draw(with: innerRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                    x += cw
                }
            }
            canvas.cursorY += rowH
        }

        // Ensure header + at least the first data row fit together on the current page
        let fullPageHeight = L.contentBottomY - L.contentTopY
        let firstRowH: CGFloat = rows.first.map { min(buildRowAttrs($0, isHeader: false).1, fullPageHeight * 0.5) } ?? 20.0
        canvas.ensureSpace(headerH + firstRowH + 8.0)

        // Emit Header
        emitRow(attrs: headerAttrs, rowH: headerH, fillColor: t.tableHeaderFill, isHeader: true)
        var headerVisibleOnPage = true

        // Emit Data Rows with automatic page-break header repetition!
        for (rIdx, row) in rows.enumerated() {
            let (rowAttrs, rowH) = buildRowAttrs(row, isHeader: false)

            // A row taller than an entire page cannot be drawn as one cell box without clipping.
            // Render it losslessly as a labeled block ("Header: value") that paginates line by line.
            if rowH + headerH > fullPageHeight - 8 {
                drawOversizedRowAsBlock(headers: headers, row: row, canvas: canvas)
                headerVisibleOnPage = false
                continue
            }

            if rowH > canvas.remainingHeight {
                canvas.startNewPage()
                headerVisibleOnPage = false
            }
            if !headerVisibleOnPage {
                // Repeat the header row on every continuation page and after a block-rendered row.
                canvas.ensureSpace(headerH + rowH + 4)
                emitRow(attrs: headerAttrs, rowH: headerH, fillColor: t.tableHeaderFill, isHeader: true)
                headerVisibleOnPage = true
            }
            let isTotalRow = (row.first?.contains("**รวม") == true) || (row.first?.contains("**ค่าเฉลี่ย") == true) || (row.first?.lowercased().contains("**total") == true)
            let fill: NSColor? = isTotalRow
                ? t.accentSoft
                : (rIdx % 2 == 1 ? t.tableZebraFill : nil)
            emitRow(attrs: rowAttrs, rowH: rowH, fillColor: fill, isHeader: false)
        }

        canvas.cursorY += 10.0
    }

    private static func drawOversizedRowAsBlock(headers: [String], row: [String], canvas: PageCanvas) {
        let t = canvas.theme
        let L = t.layout
        canvas.ensureSpace(40)
        let topY = canvas.cursorY
        canvas.addDraw { _ in
            t.borderColor.setStroke()
            let p = NSBezierPath(); p.lineWidth = 0.6
            p.move(to: NSPoint(x: L.marginLeft, y: topY))
            p.line(to: NSPoint(x: pageW - L.marginRight, y: topY))
            p.stroke()
        }
        canvas.cursorY += 6
        for (c, header) in headers.enumerated() {
            let value = c < row.count ? row[c].trimmingCharacters(in: .whitespaces) : ""
            guard !value.isEmpty else { continue }
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 2.0
            let label = header.replacingOccurrences(of: "**", with: "")
            let attr = NSMutableAttributedString(string: t.fmt(label) + ": ", attributes: [
                .font: t.tableBodyBoldFont,
                .foregroundColor: t.inkSecondary,
                .paragraphStyle: para
            ])
            attr.append(buildInlineAttributed(value, theme: t, baseFont: t.tableBodyFont, boldFont: t.tableBodyBoldFont, textColor: t.inkPrimary, paragraphStyle: para))
            drawPaginatedAttributedText(attr, x: L.marginLeft + 6, width: L.contentW - 12, bottomSpacing: 3, canvas: canvas)
        }
        let bottomY = canvas.cursorY + 2
        canvas.addDraw { _ in
            t.borderColor.setStroke()
            let p = NSBezierPath(); p.lineWidth = 0.6
            p.move(to: NSPoint(x: L.marginLeft, y: bottomY))
            p.line(to: NSPoint(x: pageW - L.marginRight, y: bottomY))
            p.stroke()
        }
        canvas.cursorY = bottomY + 8
    }

    // MARK: - Paginated Attributed Text (Splits Long Paragraphs Cleanly Across Pages)

    private static func drawPaginatedAttributedText(
        _ attr: NSAttributedString,
        x: CGFloat,
        width: CGFloat,
        bottomSpacing: CGFloat,
        canvas: PageCanvas
    ) {
        let h = measureAttributed(attr, width: width)
        if h <= canvas.remainingHeight {
            let y = canvas.cursorY
            canvas.addDraw { _ in
                attr.draw(with: NSRect(x: x, y: y, width: width, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            canvas.cursorY += h + bottomSpacing
            return
        }

        // Split across pages line-by-line via NSLayoutManager
        let storage = NSTextStorage(attributedString: attr)
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)

        var safety = 0
        var chunkIndex = 0
        while safety < 2_000 {
            safety += 1
            let availH = max(24.0, canvas.remainingHeight)
            let tc = NSTextContainer(size: NSSize(width: width, height: availH))
            tc.lineFragmentPadding = 0
            lm.addTextContainer(tc)
            let gr = lm.glyphRange(for: tc)
            if gr.length == 0 {
                canvas.startNewPage()
                continue
            }
            let drawY = canvas.cursorY
            let charRange = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
            let subMut = NSMutableAttributedString(attributedString: attr.attributedSubstring(from: charRange))
            // Clear firstLineHeadIndent on continuation fragments so wrapped Saraban paragraphs never double-indent or clip on page 2+
            if chunkIndex > 0 {
                subMut.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: subMut.length), options: []) { val, r, _ in
                    if let ps = val as? NSParagraphStyle, ps.firstLineHeadIndent > 0,
                       let mutablePS = ps.mutableCopy() as? NSMutableParagraphStyle {
                        mutablePS.firstLineHeadIndent = 0
                        subMut.addAttribute(.paragraphStyle, value: mutablePS, range: r)
                    }
                }
            }
            let subH = measureAttributed(subMut, width: width)
            let immutableSub = NSAttributedString(attributedString: subMut)
            canvas.addDraw { _ in
                immutableSub.draw(with: NSRect(x: x, y: drawY, width: width, height: subH), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            canvas.cursorY += subH
            chunkIndex += 1

            if NSMaxRange(gr) >= lm.numberOfGlyphs {
                canvas.cursorY += bottomSpacing
                break
            } else {
                canvas.startNewPage()
            }
        }
    }

    // MARK: - Official Signature Block & Thai Gov Owner Footer

    private static func drawSignatureBlockIfNeeded(canvas: PageCanvas, options: OfficialDocumentOptions) {
        let hasPrimarySig = !(options.signatoryName ?? "").isEmpty || !(options.signatoryTitle ?? "").isEmpty || !(options.closingPhrase ?? "").isEmpty
        let hasCounterSig = !(options.countersignName ?? "").isEmpty || !(options.countersignTitle ?? "").isEmpty
        let hasGovOwnerFooter = options.template == .thaiGovExternal && (!(options.organization ?? "").isEmpty || !(options.orgContact ?? "").isEmpty)
        guard hasPrimarySig || hasCounterSig || hasGovOwnerFooter else { return }

        let t = canvas.theme
        let L = t.layout
        let sigH: CGFloat = (hasPrimarySig ? 105.0 : 0.0) + (hasGovOwnerFooter ? 44.0 : 0.0)
        canvas.ensureSpace(sigH + 10.0)
        canvas.cursorY += 14.0

        let centerPara = NSMutableParagraphStyle()
        centerPara.alignment = .center
        centerPara.lineSpacing = 3.0

        if hasPrimarySig && hasCounterSig {
            // Dual Signature Block (Corporate Quotation / Contract / Approval)
            let colW = L.contentW * 0.45
            let leftX = L.marginLeft
            let rightX = pageW - L.marginRight - colW
            let y = canvas.cursorY

            func makeSigAttr(closing: String?, name: String?, title: String?) -> NSAttributedString {
                var lines: [String] = []
                if let c = closing, !c.isEmpty { lines.append(c); lines.append("") }
                lines.append("ลงชื่อ ............................................")
                if let n = name, !n.isEmpty {
                    lines.append(n.hasPrefix("(") ? n : "(\(n))")
                }
                if let ttl = title, !ttl.isEmpty { lines.append(ttl) }
                lines.append(t.isThaiPrimary ? "วันที่ ........ / ........ / ........" : "Date: ........ / ........ / ........")
                return NSAttributedString(string: t.fmt(lines.joined(separator: "\n")), attributes: [
                    .font: t.bodyFont,
                    .foregroundColor: t.inkPrimary,
                    .paragraphStyle: centerPara
                ])
            }

            let leftAttr = makeSigAttr(closing: options.closingPhrase, name: options.signatoryName, title: options.signatoryTitle)
            let rightAttr = makeSigAttr(closing: t.isThaiPrimary ? "ผู้อนุมัติสั่งซื้อ / ผู้รับทราบ" : "Accepted & Approved By", name: options.countersignName, title: options.countersignTitle)
            let h = max(measureAttributed(leftAttr, width: colW), measureAttributed(rightAttr, width: colW))

            canvas.addDraw { _ in
                leftAttr.draw(with: NSRect(x: leftX, y: y, width: colW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
                rightAttr.draw(with: NSRect(x: rightX, y: y, width: colW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            canvas.cursorY += h + 12.0
        } else if hasPrimarySig {
            // Single Official Signature Block (Thai Saraban standard: aligned slightly right of center)
            let colW = L.contentW * 0.54
            let sigX = L.marginLeft + L.contentW * 0.44
            let y = canvas.cursorY

            var lines: [String] = []
            if let closing = options.closingPhrase, !closing.isEmpty {
                lines.append(closing)
                lines.append("")
                lines.append("")
            } else if options.template == .thaiGovExternal {
                lines.append("ขอแสดงความนับถือ")
                lines.append("")
                lines.append("")
            } else if options.template == .thaiGovAnnouncement {
                let dt = options.documentDate ?? OfficialDocumentParser.formatThaiDate(thaiNumerals: t.useThaiDigits)
                lines.append("ประกาศ ณ วันที่ \(dt)")
                lines.append("")
                lines.append("")
            } else {
                lines.append("")
            }
            lines.append("ลงชื่อ ............................................")
            if let name = options.signatoryName, !name.isEmpty {
                lines.append(name.hasPrefix("(") ? name : "(\(name))")
            }
            if let title = options.signatoryTitle, !title.isEmpty {
                lines.append(title)
            }
            let sigAttr = NSAttributedString(string: t.fmt(lines.joined(separator: "\n")), attributes: [
                .font: t.bodyFont,
                .foregroundColor: t.inkPrimary,
                .paragraphStyle: centerPara
            ])
            let h = measureAttributed(sigAttr, width: colW)
            canvas.addDraw { _ in
                sigAttr.draw(with: NSRect(x: sigX, y: y, width: colW, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            canvas.cursorY += h + 14.0
        }

        // Thai Government External Letter bottom-left Owner Contact Block
        if hasGovOwnerFooter {
            let ownerLines = [options.organization, options.orgContact].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            if !ownerLines.isEmpty {
                let pStyle = NSMutableParagraphStyle(); pStyle.lineSpacing = 1.5
                let attr = NSAttributedString(string: t.fmt(ownerLines), attributes: [
                    .font: t.metaFont,
                    .foregroundColor: t.inkSecondary,
                    .paragraphStyle: pStyle
                ])
                let h = measureAttributed(attr, width: L.contentW * 0.65)
                let y = max(canvas.cursorY, L.contentBottomY - h - 8.0)
                canvas.addDraw { _ in
                    attr.draw(with: NSRect(x: L.marginLeft, y: y, width: L.contentW * 0.65, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
                }
                canvas.cursorY = y + h
            }
        }
    }
}
