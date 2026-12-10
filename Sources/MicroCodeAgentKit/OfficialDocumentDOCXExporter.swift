//
//  OfficialDocumentDOCXExporter.swift
//  MicroCodeAgentKit
//
//  Zero-dependency pure Swift OOXML (.docx) generator for Thai Government
//  (Saraban standard: A4 3cm/2cm/2.5cm/2cm margins, TH Sarabun New 16pt with
//  proper Thai Complex Script w:szCs="32", 2.5cm first-line indents) and
//  Private Corporate documents (Reports, Memos, Letters, Quotations/Invoices).
//

import Foundation

public enum OfficialDocumentDOCXExporter {
    public struct ExportResult: Sendable {
        public let path: String
        public let byteCount: Int64
        public let blockCount: Int
    }

    @discardableResult
    public static func export(
        markdown: String,
        options: OfficialDocumentOptions,
        to outputURL: URL
    ) throws -> ExportResult {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OfficialDocumentError.emptyContent
        }
        guard markdown.utf8.count <= OfficialDocumentLimits.maxMarkdownBytes else {
            throw OfficialDocumentError.contentTooLarge(markdown.utf8.count)
        }

        let fallbackTitle = outputURL.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        let parsed = OfficialDocumentParser.parse(markdown: markdown, options: options, fallbackTitle: fallbackTitle)

        let isGov = options.template.isThaiGovernment
        let useThaiDigits = options.thaiNumerals
        let fontName = isGov ? "TH Sarabun New" : "Sarabun"
        let bodyHalfPt = isGov ? 32 : 22   // 16pt for Thai Gov Saraban, 11pt for Corporate
        let accentHex = cleanAccentHex(isGov ? "1A1A1F" : (options.accentHex ?? "1E3A5F"))

        func fmt(_ s: String) -> String {
            useThaiDigits ? OfficialDocumentParser.toThaiDigits(s) : s
        }

        var bodyXML = ""

        // 1. Template-Specific Header XML
        bodyXML += buildHeaderXML(
            parsed: parsed,
            options: options,
            fontName: fontName,
            bodyHalfPt: bodyHalfPt,
            accentHex: accentHex,
            fmt: fmt
        )

        // 2. Document Body Blocks
        for block in parsed.blocks {
            bodyXML += buildBlockXML(
                block: block,
                isGov: isGov,
                fontName: fontName,
                bodyHalfPt: bodyHalfPt,
                accentHex: accentHex,
                fmt: fmt
            )
        }

        // 3. Signature Block
        bodyXML += buildSignatureXML(
            options: options,
            isThaiPrimary: parsed.isThaiPrimary,
            fontName: fontName,
            bodyHalfPt: bodyHalfPt,
            fmt: fmt
        )

        // 4. Page Setup (ISO A4: 11906 x 16838 twips) + running page numbers
        // Thai Saraban margins: Left 3.0cm (1701), Right 2.0cm (1134), Top 2.5cm (1417), Bottom 2.0cm (1134)
        // Saraban page numbers: none on page 1, centered "- 2 -" at the top from page 2 (titlePg + empty first header).
        // Corporate margins: 2.0cm (1134) all around, "Page X of Y" footer on every page.
        let sectPr: String
        if isGov {
            sectPr = """
            <w:sectPr>
              <w:headerReference w:type="default" r:id="rIdHdrDefault"/>
              <w:headerReference w:type="first" r:id="rIdHdrFirst"/>
              <w:pgSz w:w="11906" w:h="16838"/>
              <w:pgMar w:top="1417" w:right="1134" w:bottom="1134" w:left="1701" w:header="708" w:footer="708" w:gutter="0"/>
              <w:titlePg/>
            </w:sectPr>
            """
        } else {
            sectPr = """
            <w:sectPr>
              <w:footerReference w:type="default" r:id="rIdFtrDefault"/>
              <w:pgSz w:w="11906" w:h="16838"/>
              <w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="680" w:footer="680" w:gutter="0"/>
            </w:sectPr>
            """
        }

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:body>
            \(bodyXML)
            \(sectPr)
          </w:body>
        </w:document>
        """

        let stylesXML = buildStylesXML(fontName: fontName, bodyHalfPt: bodyHalfPt, accentHex: accentHex)

        let headerFooterOverrides = isGov
            ? """
              <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>
              <Override PartName="/word/header2.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>
            """
            : """
              <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
            """
        let contentTypesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
          \(headerFooterOverrides)
          <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
          <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
        </Types>
        """
        let rootRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
          <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
        </Relationships>
        """
        let headerFooterRels = isGov
            ? """
              <Relationship Id="rIdHdrDefault" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
              <Relationship Id="rIdHdrFirst" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header2.xml"/>
            """
            : """
              <Relationship Id="rIdFtrDefault" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
            """
        let docRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          \(headerFooterRels)
        </Relationships>
        """

        // Package everything in memory with the dependency-free ZIP writer (no subprocess, no temp files).
        let now = Date()
        var zip = MinimalZipWriter(modificationDate: now)
        try zip.addFile(path: "[Content_Types].xml", string: contentTypesXML)
        try zip.addFile(path: "_rels/.rels", string: rootRelsXML)
        try zip.addFile(path: "docProps/core.xml", string: buildCorePropertiesXML(title: parsed.detectedTitle, options: options, date: now))
        try zip.addFile(path: "docProps/app.xml", string: buildAppPropertiesXML(options: options))
        try zip.addFile(path: "word/document.xml", string: documentXML)
        try zip.addFile(path: "word/styles.xml", string: stylesXML)
        try zip.addFile(path: "word/_rels/document.xml.rels", string: docRelsXML)
        if isGov {
            try zip.addFile(path: "word/header1.xml", string: buildSarabanPageHeaderXML(options: options, fontName: fontName, bodyHalfPt: bodyHalfPt, includePageNumber: true))
            try zip.addFile(path: "word/header2.xml", string: buildSarabanPageHeaderXML(options: options, fontName: fontName, bodyHalfPt: bodyHalfPt, includePageNumber: false))
        } else {
            try zip.addFile(path: "word/footer1.xml", string: buildCorporateFooterXML(options: options, isThaiPrimary: parsed.isThaiPrimary, fontName: fontName, accentHex: accentHex))
        }
        let archive = zip.finalize()

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try archive.write(to: outputURL, options: .atomic)
        } catch {
            throw OfficialDocumentError.writeFailed(error.localizedDescription)
        }

        return ExportResult(path: outputURL.path, byteCount: Int64(archive.count), blockCount: parsed.blocks.count)
    }

    // MARK: - Package Parts (properties, page header/footer)

    private static func buildCorePropertiesXML(title: String, options: OfficialDocumentOptions, date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let stamp = iso.string(from: date)
        let creator = options.signatoryName ?? options.organization ?? "MicroCode"
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <dc:title>\(esc(title))</dc:title>
          <dc:subject>\(esc(options.subtitle ?? options.template.rawValue))</dc:subject>
          <dc:creator>\(esc(creator))</dc:creator>
          <cp:keywords>\(esc(options.template.rawValue))</cp:keywords>
          <cp:lastModifiedBy>MicroCode</cp:lastModifiedBy>
          <dcterms:created xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:created>
          <dcterms:modified xsi:type="dcterms:W3CDTF">\(stamp)</dcterms:modified>
        </cp:coreProperties>
        """
    }

    private static func buildAppPropertiesXML(options: OfficialDocumentOptions) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">
          <Application>MicroCode</Application>
          <Company>\(esc(options.organization ?? ""))</Company>
        </Properties>
        """
    }

    private static func buildSarabanPageHeaderXML(options: OfficialDocumentOptions, fontName: String, bodyHalfPt: Int, includePageNumber: Bool) -> String {
        var paragraphs = ""
        if let cls = options.classification?.trimmingCharacters(in: .whitespacesAndNewlines), !cls.isEmpty {
            paragraphs += paragraphXML(runs: runXML(cls, font: fontName, halfPt: bodyHalfPt, bold: true, colorHex: "B91C1C"), align: "right", spaceAfter: 0)
        }
        if includePageNumber {
            let rPr = "<w:rPr><w:rFonts w:ascii=\"\(esc(fontName))\" w:hAnsi=\"\(esc(fontName))\" w:cs=\"\(esc(fontName))\"/><w:sz w:val=\"\(bodyHalfPt)\"/><w:szCs w:val=\"\(bodyHalfPt)\"/></w:rPr>"
            let numberFormat = options.thaiNumerals ? " \\* ThaiArabic" : ""
            paragraphs += """
            <w:p><w:pPr><w:jc w:val="center"/><w:spacing w:before="0" w:after="0"/></w:pPr>
              <w:r>\(rPr)<w:t xml:space="preserve">- </w:t></w:r>
              <w:fldSimple w:instr=" PAGE\(numberFormat) "><w:r>\(rPr)<w:t>2</w:t></w:r></w:fldSimple>
              <w:r>\(rPr)<w:t xml:space="preserve"> -</w:t></w:r>
            </w:p>
            """
        }
        if paragraphs.isEmpty {
            paragraphs = "<w:p/>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        \(paragraphs)
        </w:hdr>
        """
    }

    private static func buildCorporateFooterXML(options: OfficialDocumentOptions, isThaiPrimary: Bool, fontName: String, accentHex: String) -> String {
        let halfPt = 16
        let rPr = "<w:rPr><w:rFonts w:ascii=\"\(esc(fontName))\" w:hAnsi=\"\(esc(fontName))\" w:cs=\"\(esc(fontName))\"/><w:color w:val=\"556070\"/><w:sz w:val=\"\(halfPt)\"/><w:szCs w:val=\"\(halfPt)\"/></w:rPr>"
        let left = [options.organization, options.classification].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        let pageWord = isThaiPrimary ? "หน้า " : "Page "
        let ofWord = isThaiPrimary ? " จาก " : " of "
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:p>
            <w:pPr>
              <w:pBdr><w:top w:val="single" w:sz="4" w:space="6" w:color="CBD5E1"/></w:pBdr>
              <w:tabs><w:tab w:val="right" w:pos="9638"/></w:tabs>
              <w:spacing w:before="0" w:after="0"/>
            </w:pPr>
            <w:r>\(rPr)<w:t xml:space="preserve">\(esc(left))</w:t></w:r>
            <w:r>\(rPr)<w:tab/><w:t xml:space="preserve">\(pageWord)</w:t></w:r>
            <w:fldSimple w:instr=" PAGE "><w:r>\(rPr)<w:t>1</w:t></w:r></w:fldSimple>
            <w:r>\(rPr)<w:t xml:space="preserve">\(ofWord)</w:t></w:r>
            <w:fldSimple w:instr=" NUMPAGES "><w:r>\(rPr)<w:t>1</w:t></w:r></w:fldSimple>
          </w:p>
        </w:ftr>
        """
    }

    // MARK: - XML Helpers

    /// Removes code points that are illegal in XML 1.0 (C0 controls except TAB/LF/CR, U+FFFE, U+FFFF).
    /// A single stray control byte from pasted data would otherwise make Word reject the whole document.
    static func sanitizeXMLText(_ s: String) -> String {
        var scalars = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            let v = u.value
            if v == 0x9 || v == 0xA || v == 0xD || (v >= 0x20 && v != 0xFFFE && v != 0xFFFF) {
                scalars.append(u)
            }
        }
        return String(scalars)
    }

    private static func esc(_ s: String) -> String {
        sanitizeXMLText(s).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func cleanAccentHex(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 6, UInt64(s, radix: 16) != nil { return s.uppercased() }
        return "1E3A5F"
    }

    private static func runXML(
        _ text: String,
        font: String,
        halfPt: Int,
        bold: Bool = false,
        colorHex: String? = nil,
        shadingHex: String? = nil
    ) -> String {
        var rPr = """
        <w:rFonts w:ascii="\(esc(font))" w:hAnsi="\(esc(font))" w:cs="\(esc(font))"/>
        <w:sz w:val="\(halfPt)"/><w:szCs w:val="\(halfPt)"/>
        """
        if bold { rPr += "<w:b/><w:bCs/>" }
        if let c = colorHex { rPr += "<w:color w:val=\"\(c)\"/>" }
        if let sh = shadingHex { rPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(sh)\"/>" }

        let lines = text.components(separatedBy: "\n")
        var inner = ""
        for (i, line) in lines.enumerated() {
            if i > 0 { inner += "<w:br/>" }
            inner += "<w:t xml:space=\"preserve\">\(esc(line))</w:t>"
        }
        return "<w:r><w:rPr>\(rPr)</w:rPr>\(inner)</w:r>"
    }

    private static func inlineRunsXML(
        _ raw: String,
        font: String,
        halfPt: Int,
        baseBold: Bool = false,
        colorHex: String? = nil,
        fmt: (String) -> String
    ) -> String {
        let text = fmt(raw)
        var out = ""
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx...].hasPrefix("**"),
               let closeRange = text.range(of: "**", range: text.index(idx, offsetBy: 2)..<text.endIndex) {
                let inner = String(text[text.index(idx, offsetBy: 2)..<closeRange.lowerBound])
                out += runXML(inner, font: font, halfPt: halfPt, bold: true, colorHex: colorHex)
                idx = closeRange.upperBound
                continue
            }
            if text[idx] == "`",
               let closeIdx = text[text.index(after: idx)...].firstIndex(of: "`") {
                let inner = String(text[text.index(after: idx)..<closeIdx])
                out += runXML(inner, font: "Menlo", halfPt: max(16, halfPt - 4), bold: false, colorHex: "1F3357", shadingHex: "F1F5F9")
                idx = text.index(after: closeIdx)
                continue
            }
            var next = text.index(after: idx)
            while next < text.endIndex && !text[next...].hasPrefix("**") && text[next] != "`" {
                next = text.index(after: next)
            }
            let plain = String(text[idx..<next])
            out += runXML(plain, font: font, halfPt: halfPt, bold: baseBold, colorHex: colorHex)
            idx = next
        }
        return out
    }

    private static func paragraphXML(
        runs: String,
        align: String = "left",
        spaceBefore: Int = 0,
        spaceAfter: Int = 120,
        firstLineIndent: Int = 0,
        leftIndent: Int = 0,
        hanging: Int = 0,
        bottomBorderHex: String? = nil,
        leftBorderHex: String? = nil,
        shadingHex: String? = nil,
        keepNext: Bool = false
    ) -> String {
        var pPr = "<w:jc w:val=\"\(align)\"/>"
        pPr += "<w:spacing w:before=\"\(spaceBefore)\" w:after=\"\(spaceAfter)\" w:line=\"276\" w:lineRule=\"auto\"/>"
        if firstLineIndent > 0 || leftIndent > 0 || hanging > 0 {
            var attrs = ""
            if leftIndent > 0 { attrs += " w:left=\"\(leftIndent)\"" }
            if firstLineIndent > 0 { attrs += " w:firstLine=\"\(firstLineIndent)\"" }
            if hanging > 0 { attrs += " w:hanging=\"\(hanging)\"" }
            pPr += "<w:ind\(attrs)/>"
        }
        if bottomBorderHex != nil || leftBorderHex != nil {
            pPr += "<w:pBdr>"
            if let b = bottomBorderHex {
                pPr += "<w:bottom w:val=\"single\" w:sz=\"8\" w:space=\"4\" w:color=\"\(b)\"/>"
            }
            if let l = leftBorderHex {
                pPr += "<w:left w:val=\"single\" w:sz=\"18\" w:space=\"8\" w:color=\"\(l)\"/>"
            }
            pPr += "</w:pBdr>"
        }
        if let sh = shadingHex {
            pPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(sh)\"/>"
        }
        if keepNext { pPr += "<w:keepNext/>" }
        return "<w:p><w:pPr>\(pPr)</w:pPr>\(runs)</w:p>\n"
    }

    private static func buildStylesXML(fontName: String, bodyHalfPt: Int, accentHex: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:docDefaults>
            <w:rPrDefault>
              <w:rPr>
                <w:rFonts w:ascii="\(esc(fontName))" w:hAnsi="\(esc(fontName))" w:cs="\(esc(fontName))"/>
                <w:sz w:val="\(bodyHalfPt)"/>
                <w:szCs w:val="\(bodyHalfPt)"/>
                <w:color w:val="121721"/>
              </w:rPr>
            </w:rPrDefault>
          </w:docDefaults>
          <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
            <w:name w:val="Normal"/>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading1">
            <w:name w:val="heading 1"/>
            <w:rPr><w:b/><w:bCs/><w:color w:val="\(accentHex)"/><w:sz w:val="\(bodyHalfPt + 10)"/><w:szCs w:val="\(bodyHalfPt + 10)"/></w:rPr>
          </w:style>
        </w:styles>
        """
    }

    // MARK: - Header XML

    private static func buildHeaderXML(
        parsed: ParsedOfficialDocument,
        options: OfficialDocumentOptions,
        fontName: String,
        bodyHalfPt: Int,
        accentHex: String,
        fmt: (String) -> String
    ) -> String {
        let defaultDate = parsed.isThaiPrimary
            ? OfficialDocumentParser.formatThaiDate(thaiNumerals: options.thaiNumerals)
            : OfficialDocumentParser.formatISODate()
        let dateStr = fmt(options.documentDate ?? defaultDate)
        var xml = ""

        switch options.template {
        case .thaiGovMemo:
            xml += paragraphXML(runs: runXML("บันทึกข้อความ", font: fontName, halfPt: 58, bold: true), align: "center", spaceAfter: 160)
            let org = fmt([options.organization, options.orgContact].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  "))
            xml += paragraphXML(
                runs: runXML("ส่วนราชการ  ", font: fontName, halfPt: 40, bold: true) + runXML(org.isEmpty ? "—" : org, font: fontName, halfPt: bodyHalfPt),
                spaceAfter: 60
            )
            xml += paragraphXML(
                runs: runXML("ที่  ", font: fontName, halfPt: 40, bold: true)
                    + runXML(fmt(options.documentNumber ?? "—") + "          ", font: fontName, halfPt: bodyHalfPt)
                    + runXML("วันที่  ", font: fontName, halfPt: 40, bold: true)
                    + runXML(dateStr, font: fontName, halfPt: bodyHalfPt),
                spaceAfter: 60
            )
            xml += paragraphXML(
                runs: runXML("เรื่อง  ", font: fontName, halfPt: 40, bold: true) + runXML(fmt(parsed.detectedTitle), font: fontName, halfPt: bodyHalfPt),
                spaceAfter: 120,
                bottomBorderHex: "1A1A1F"
            )
            if let rec = options.recipient, !rec.isEmpty {
                xml += paragraphXML(runs: runXML("เรียน  ", font: fontName, halfPt: bodyHalfPt, bold: true) + runXML(fmt(rec), font: fontName, halfPt: bodyHalfPt), spaceBefore: 80, spaceAfter: 60)
            }
            if let ref = options.reference, !ref.isEmpty {
                xml += paragraphXML(runs: runXML("อ้างถึง  ", font: fontName, halfPt: bodyHalfPt, bold: true) + runXML(fmt(ref), font: fontName, halfPt: bodyHalfPt), spaceAfter: 60)
            }
            if let att = options.attachments, !att.isEmpty {
                xml += paragraphXML(runs: runXML("สิ่งที่ส่งมาด้วย  ", font: fontName, halfPt: bodyHalfPt, bold: true) + runXML(fmt(att), font: fontName, halfPt: bodyHalfPt), spaceAfter: 100)
            }

        case .thaiGovExternal:
            xml += paragraphXML(runs: runXML("[ตราครุฑ]", font: fontName, halfPt: 24, colorHex: "777777"), align: "center", spaceAfter: 120)
            let rightOrg = fmt([options.organization, options.orgAddress].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
            xml += borderlessTwoColTable(
                leftRuns: runXML(fmt("ที่  \(options.documentNumber ?? "—")"), font: fontName, halfPt: bodyHalfPt),
                rightRuns: runXML(rightOrg, font: fontName, halfPt: bodyHalfPt),
                leftWidth: 4600, rightWidth: 4471
            )
            xml += paragraphXML(runs: runXML(dateStr, font: fontName, halfPt: bodyHalfPt), align: "center", spaceBefore: 80, spaceAfter: 140)
            xml += paragraphXML(runs: runXML("เรื่อง  ", font: fontName, halfPt: bodyHalfPt, bold: true) + runXML(fmt(parsed.detectedTitle), font: fontName, halfPt: bodyHalfPt), spaceAfter: 60)
            if let rec = options.recipient, !rec.isEmpty {
                xml += paragraphXML(runs: runXML("เรียน  ", font: fontName, halfPt: bodyHalfPt, bold: true) + runXML(fmt(rec), font: fontName, halfPt: bodyHalfPt), spaceAfter: 60)
            }
            if let ref = options.reference, !ref.isEmpty {
                xml += paragraphXML(runs: runXML("อ้างถึง  ", font: fontName, halfPt: bodyHalfPt, bold: true) + runXML(fmt(ref), font: fontName, halfPt: bodyHalfPt), spaceAfter: 60)
            }
            if let att = options.attachments, !att.isEmpty {
                xml += paragraphXML(runs: runXML("สิ่งที่ส่งมาด้วย  ", font: fontName, halfPt: bodyHalfPt, bold: true) + runXML(fmt(att), font: fontName, halfPt: bodyHalfPt), spaceAfter: 120)
            }

        case .thaiGovAnnouncement:
            xml += paragraphXML(runs: runXML("[ตราครุฑ]", font: fontName, halfPt: 24, colorHex: "777777"), align: "center", spaceAfter: 100)
            if let org = options.organization, !org.isEmpty {
                xml += paragraphXML(runs: runXML(fmt(org), font: fontName, halfPt: 36, bold: true), align: "center", spaceAfter: 40)
            }
            if let no = options.documentNumber, !no.isEmpty {
                xml += paragraphXML(runs: runXML(fmt("ที่ \(no)"), font: fontName, halfPt: bodyHalfPt, bold: true), align: "center", spaceAfter: 40)
            }
            let subj = parsed.detectedTitle.hasPrefix("เรื่อง") ? parsed.detectedTitle : "เรื่อง \(parsed.detectedTitle)"
            xml += paragraphXML(runs: runXML(fmt(subj), font: fontName, halfPt: bodyHalfPt, bold: true), align: "center", spaceAfter: 140, bottomBorderHex: "1A1A1F")

        case .thaiGovReport:
            if let org = options.organization, !org.isEmpty {
                xml += paragraphXML(runs: runXML(fmt(org), font: fontName, halfPt: 28, bold: true, colorHex: "4B5563"), spaceAfter: 40)
            }
            xml += paragraphXML(runs: runXML(fmt(parsed.detectedTitle), font: fontName, halfPt: 40, bold: true), spaceAfter: 60)
            let meta = [options.subtitle, options.documentNumber.map { "ที่ \($0)" }, "วันที่ \(dateStr)"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
            xml += paragraphXML(runs: runXML(fmt(meta), font: fontName, halfPt: 28, colorHex: "4B5563"), spaceAfter: 160, bottomBorderHex: "1A1A1F")

        case .corporateReport, .corporateLetter, .corporateMemo, .corporateInvoice:
            if let org = options.organization, !org.isEmpty {
                xml += paragraphXML(runs: runXML(org, font: fontName, halfPt: 22, bold: true, colorHex: accentHex), spaceAfter: 40)
            }
            let orgSub = [options.orgAddress, options.taxId.map { "เลขประจำตัวผู้เสียภาษี \($0)" }, options.orgContact].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
            if !orgSub.isEmpty {
                xml += paragraphXML(runs: runXML(orgSub, font: fontName, halfPt: 18, colorHex: "556070"), spaceAfter: 80)
            }
            xml += paragraphXML(runs: runXML(parsed.detectedTitle, font: fontName, halfPt: 36, bold: true, colorHex: accentHex), spaceAfter: 60)
            let meta = [
                options.subtitle,
                options.documentNumber.map { (parsed.isThaiPrimary ? "เลขที่ " : "Ref: ") + $0 },
                (parsed.isThaiPrimary ? "วันที่ " : "Date: ") + dateStr,
                options.classification
            ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
            xml += paragraphXML(runs: runXML(meta, font: fontName, halfPt: 18, colorHex: "556070"), spaceAfter: 140, bottomBorderHex: accentHex)
            if let rec = options.recipient, !rec.isEmpty {
                let lbl = options.template == .corporateInvoice ? "ลูกค้า / Bill To: " : (parsed.isThaiPrimary ? "เรียน: " : "To: ")
                let recFull = [rec, options.recipientAddress].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
                xml += paragraphXML(runs: runXML(lbl, font: fontName, halfPt: bodyHalfPt, bold: true, colorHex: accentHex) + runXML(recFull, font: fontName, halfPt: bodyHalfPt), spaceAfter: 100)
            }
        }
        return xml
    }

    // MARK: - Body Block XML

    private static func buildBlockXML(
        block: DocBlock,
        isGov: Bool,
        fontName: String,
        bodyHalfPt: Int,
        accentHex: String,
        fmt: (String) -> String
    ) -> String {
        switch block {
        case .heading(let level, let text):
            let sz = (level == 1) ? bodyHalfPt + 8 : (level == 2 ? bodyHalfPt + 5 : (level == 3 ? bodyHalfPt + 2 : bodyHalfPt))
            let color = (level <= 2 && !isGov) ? accentHex : "121721"
            return paragraphXML(
                runs: runXML(fmt(text), font: fontName, halfPt: sz, bold: true, colorHex: color),
                spaceBefore: level <= 2 ? 220 : 140,
                spaceAfter: 80,
                bottomBorderHex: (level == 2 && !isGov) ? "CBD5E1" : nil,
                keepNext: true
            )

        case .paragraph(let text, let indented):
            return paragraphXML(
                runs: inlineRunsXML(text, font: fontName, halfPt: bodyHalfPt, fmt: fmt),
                spaceAfter: isGov ? 100 : 140,
                firstLineIndent: indented ? 1417 : 0 // 2.5 cm = 1417 twips per Thai Saraban
            )

        case .bulletItem(let text, let level):
            let left = (isGov ? 720 : 420) + level * 360
            return paragraphXML(
                runs: runXML("•  ", font: fontName, halfPt: bodyHalfPt, bold: true, colorHex: isGov ? "121721" : accentHex)
                    + inlineRunsXML(text, font: fontName, halfPt: bodyHalfPt, fmt: fmt),
                spaceAfter: 80,
                leftIndent: left,
                hanging: 240
            )

        case .numberedItem(let marker, let text, let level):
            let left = (isGov ? 720 : 420) + level * 360
            return paragraphXML(
                runs: runXML(fmt(marker) + " ", font: fontName, halfPt: bodyHalfPt, bold: true, colorHex: isGov ? "121721" : accentHex)
                    + inlineRunsXML(text, font: fontName, halfPt: bodyHalfPt, fmt: fmt),
                spaceAfter: 80,
                leftIndent: left,
                hanging: 320
            )

        case .blockquote(let text):
            return paragraphXML(
                runs: inlineRunsXML(text, font: fontName, halfPt: bodyHalfPt, colorHex: "334155", fmt: fmt),
                spaceBefore: 80,
                spaceAfter: 120,
                leftIndent: 280,
                leftBorderHex: accentHex,
                shadingHex: "F8FAFC"
            )

        case .codeBlock(_, let code):
            return paragraphXML(
                runs: runXML(code, font: "Menlo", halfPt: 17, colorHex: "1E293B"),
                spaceBefore: 80,
                spaceAfter: 140,
                leftIndent: 180,
                shadingHex: "F1F5F9"
            )

        case .table(let headers, let alignments, let rows):
            return buildTableXML(
                headers: headers,
                alignments: alignments,
                rows: rows,
                isGov: isGov,
                fontName: fontName,
                bodyHalfPt: max(18, bodyHalfPt - 2),
                accentHex: accentHex,
                fmt: fmt
            )

        case .kpiGrid(let cards):
            let headers = cards.map(\.label)
            let vals = cards.map { c in c.note.map { "**\(c.value)**\n\($0)" } ?? "**\(c.value)**" }
            let aligns = Array(repeating: DocColumnAlign.center, count: cards.count)
            return buildTableXML(
                headers: headers,
                alignments: aligns,
                rows: [vals],
                isGov: false,
                fontName: fontName,
                bodyHalfPt: bodyHalfPt,
                accentHex: accentHex,
                fmt: fmt
            )

        case .totalsBox(let rows, let amountInWords):
            var xml = buildTableXML(
                headers: ["รายการสรุปยอด", "จำนวนเงิน"],
                alignments: [.left, .right],
                rows: rows.map { r in
                    r.isGrandTotal ? ["**\(r.label)**", "**\(r.value)**"] : [r.label, r.value]
                },
                isGov: false,
                fontName: fontName,
                bodyHalfPt: bodyHalfPt,
                accentHex: accentHex,
                fmt: fmt
            )
            if let words = amountInWords, !words.isEmpty {
                xml += paragraphXML(runs: runXML(fmt(words), font: fontName, halfPt: bodyHalfPt, bold: true), spaceAfter: 120)
            }
            return xml

        case .horizontalRule:
            return paragraphXML(runs: "", spaceBefore: 60, spaceAfter: 100, bottomBorderHex: "CBD5E1")

        case .spacer:
            return paragraphXML(runs: "", spaceAfter: 120)
        }
    }

    private static func buildTableXML(
        headers: [String],
        alignments: [DocColumnAlign],
        rows: [[String]],
        isGov: Bool,
        fontName: String,
        bodyHalfPt: Int,
        accentHex: String,
        fmt: (String) -> String
    ) -> String {
        let colCount = max(1, headers.count)
        let totalW = isGov ? 9071 : 9638 // A4 usable width in twips
        let colWidths = proportionalColumnWidths(headers: headers, rows: rows, totalWidth: totalW)
        let borderColor = isGov ? "475569" : "CBD5E1"
        let headerFill = isGov ? "ECEFF3" : accentHex
        let headerText = isGov ? "121721" : "FFFFFF"

        var gridCols = ""
        for w in colWidths { gridCols += "<w:gridCol w:w=\"\(w)\"/>" }

        func alignStr(_ a: DocColumnAlign) -> String {
            switch a { case .left: return "left"; case .center: return "center"; case .right: return "right" }
        }

        func makeRow(_ cells: [String], isHeader: Bool, isZebra: Bool) -> String {
            var trPr = "<w:cantSplit/>"
            if isHeader { trPr += "<w:tblHeader/>" }
            var cellsXML = ""
            for c in 0..<colCount {
                let raw = c < cells.count ? cells[c] : ""
                let al = alignStr(alignments[min(c, alignments.count - 1)])
                let fill = isHeader ? headerFill : (isZebra ? "F8FAFC" : "FFFFFF")
                let runs = inlineRunsXML(
                    raw,
                    font: fontName,
                    halfPt: bodyHalfPt,
                    baseBold: isHeader,
                    colorHex: isHeader ? headerText : "121721",
                    fmt: fmt
                )
                cellsXML += """
                <w:tc>
                  <w:tcPr>
                    <w:tcW w:w="\(colWidths[c])" w:type="dxa"/>
                    <w:shd w:val="clear" w:color="auto" w:fill="\(fill)"/>
                    <w:tcMar>
                      <w:top w:w="80" w:type="dxa"/><w:bottom w:w="80" w:type="dxa"/>
                      <w:left w:w="110" w:type="dxa"/><w:right w:w="110" w:type="dxa"/>
                    </w:tcMar>
                  </w:tcPr>
                  <w:p><w:pPr><w:jc w:val="\(al)"/><w:spacing w:before="0" w:after="0"/></w:pPr>\(runs)</w:p>
                </w:tc>
                """
            }
            return "<w:tr><w:trPr>\(trPr)</w:trPr>\(cellsXML)</w:tr>"
        }

        var rowsXML = makeRow(headers, isHeader: true, isZebra: false)
        for (idx, row) in rows.enumerated() {
            rowsXML += makeRow(row, isHeader: false, isZebra: idx % 2 == 1)
        }

        return """
        <w:tbl>
          <w:tblPr>
            <w:tblW w:w="\(totalW)" w:type="dxa"/>
            <w:tblLayout w:type="fixed"/>
            <w:tblBorders>
              <w:top w:val="single" w:sz="6" w:space="0" w:color="\(borderColor)"/>
              <w:left w:val="single" w:sz="4" w:space="0" w:color="\(borderColor)"/>
              <w:bottom w:val="single" w:sz="6" w:space="0" w:color="\(borderColor)"/>
              <w:right w:val="single" w:sz="4" w:space="0" w:color="\(borderColor)"/>
              <w:insideH w:val="single" w:sz="4" w:space="0" w:color="\(borderColor)"/>
              <w:insideV w:val="single" w:sz="4" w:space="0" w:color="\(borderColor)"/>
            </w:tblBorders>
          </w:tblPr>
          <w:tblGrid>\(gridCols)</w:tblGrid>
          \(rowsXML)
        </w:tbl>
        <w:p><w:pPr><w:spacing w:after="120"/></w:pPr></w:p>
        """
    }

    /// Distributes the usable width by measured content (header + up to 40 rows, outliers capped) so long
    /// description columns get room while numeric columns stay compact. Always sums exactly to `totalWidth`.
    static func proportionalColumnWidths(headers: [String], rows: [[String]], totalWidth: Int) -> [Int] {
        let colCount = max(1, headers.count)
        func visualLength(_ s: String) -> Double {
            let clean = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            // Thai combining marks (above/below vowels, tone marks) take no horizontal space.
            let spacing = clean.unicodeScalars.filter { u in
                let v = u.value
                let isThaiCombining = v == 0x0E31 || (0x0E34...0x0E3A).contains(v) || (0x0E47...0x0E4E).contains(v)
                return !isThaiCombining
            }.count
            return Double(spacing)
        }
        var weights = [Double](repeating: 4, count: colCount)
        for c in 0..<colCount {
            var w = visualLength(headers[c])
            for row in rows.prefix(40) where c < row.count {
                w = max(w, min(visualLength(row[c]), 42))
            }
            weights[c] = max(4, w)
        }
        let sum = weights.reduce(0, +)
        let minWidth = min(900, totalWidth / colCount)
        var widths = weights.map { max(minWidth, Int((Double(totalWidth) * $0 / sum).rounded())) }
        // Normalize so the grid sums exactly to the table width (Word warns on mismatched grids).
        var diff = totalWidth - widths.reduce(0, +)
        var idx = 0
        while diff != 0 && idx < 10_000 {
            let target = widths.indices.max(by: { widths[$0] < widths[$1] }) ?? 0
            let step = diff > 0 ? 1 : -1
            if widths[target] + step >= 300 {
                widths[target] += step
                diff -= step
            } else {
                break
            }
            idx += 1
        }
        return widths
    }

    private static func borderlessTwoColTable(leftRuns: String, rightRuns: String, leftWidth: Int, rightWidth: Int, alignCenter: Bool = false) -> String {
        let jc = alignCenter ? "center" : "left"
        return """
        <w:tbl>
          <w:tblPr>
            <w:tblW w:w="\(leftWidth + rightWidth)" w:type="dxa"/>
            <w:tblBorders>
              <w:top w:val="none"/><w:left w:val="none"/><w:bottom w:val="none"/>
              <w:right w:val="none"/><w:insideH w:val="none"/><w:insideV w:val="none"/>
            </w:tblBorders>
          </w:tblPr>
          <w:tblGrid><w:gridCol w:w="\(leftWidth)"/><w:gridCol w:w="\(rightWidth)"/></w:tblGrid>
          <w:tr>
            <w:tc><w:tcPr><w:tcW w:w="\(leftWidth)" w:type="dxa"/></w:tcPr><w:p><w:pPr><w:jc w:val="\(jc)"/></w:pPr>\(leftRuns)</w:p></w:tc>
            <w:tc><w:tcPr><w:tcW w:w="\(rightWidth)" w:type="dxa"/></w:tcPr><w:p><w:pPr><w:jc w:val="\(jc)"/></w:pPr>\(rightRuns)</w:p></w:tc>
          </w:tr>
        </w:tbl>
        """
    }

    private static func buildSignatureXML(
        options: OfficialDocumentOptions,
        isThaiPrimary: Bool,
        fontName: String,
        bodyHalfPt: Int,
        fmt: (String) -> String
    ) -> String {
        let hasPrimary = !(options.signatoryName ?? "").isEmpty || !(options.signatoryTitle ?? "").isEmpty || !(options.closingPhrase ?? "").isEmpty
        let hasCounter = !(options.countersignName ?? "").isEmpty || !(options.countersignTitle ?? "").isEmpty
        guard hasPrimary || hasCounter else { return "" }

        func sigBlockText(closing: String?, name: String?, title: String?, withDate: Bool) -> String {
            var lines: [String] = []
            if let c = closing, !c.isEmpty { lines.append(c); lines.append("") }
            lines.append("ลงชื่อ ............................................")
            if let n = name, !n.isEmpty { lines.append(n.hasPrefix("(") ? n : "(\(n))") }
            if let t = title, !t.isEmpty { lines.append(t) }
            if withDate { lines.append(isThaiPrimary ? "วันที่ ........ / ........ / ........" : "Date: ........ / ........ / ........") }
            return fmt(lines.joined(separator: "\n"))
        }

        if hasPrimary && hasCounter {
            let leftText = sigBlockText(closing: options.closingPhrase, name: options.signatoryName, title: options.signatoryTitle, withDate: true)
            let rightText = sigBlockText(closing: isThaiPrimary ? "ผู้อนุมัติสั่งซื้อ / ผู้รับทราบ" : "Accepted By", name: options.countersignName, title: options.countersignTitle, withDate: true)
            return paragraphXML(runs: "", spaceBefore: 180, spaceAfter: 0) + borderlessTwoColTable(
                leftRuns: runXML(leftText, font: fontName, halfPt: bodyHalfPt),
                rightRuns: runXML(rightText, font: fontName, halfPt: bodyHalfPt),
                leftWidth: 4600,
                rightWidth: 4600,
                alignCenter: true
            )
        } else {
            let closing = options.closingPhrase ?? (options.template == .thaiGovExternal ? "ขอแสดงความนับถือ" : nil)
            let text = sigBlockText(closing: closing, name: options.signatoryName, title: options.signatoryTitle, withDate: false)
            return paragraphXML(runs: "", spaceBefore: 200, spaceAfter: 0) + borderlessTwoColTable(
                leftRuns: runXML("", font: fontName, halfPt: bodyHalfPt),
                rightRuns: runXML(text, font: fontName, halfPt: bodyHalfPt),
                leftWidth: 4100,
                rightWidth: 4971,
                alignCenter: true
            )
        }
    }
}
