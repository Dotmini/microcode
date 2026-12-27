// Production-grade Thai Government (Saraban / สารบรรณ) & Corporate PDF + DOCX Engine for Windows.
// Parity port of macOS OfficialDocumentPDFRenderer.swift + OfficialDocumentDOCXExporter.swift + MinimalZipWriter.swift (v2.5.50).
//
// Supports all 8 official templates:
//   thai_gov_memo, thai_gov_external, thai_gov_announcement, thai_gov_report,
//   corporate_report, corporate_memo, corporate_letter, corporate_invoice
//
// - DOCX: Native OOXML (.docx) with Saraban "- ๒ -" top page header from page 2 (w:titlePg + \* ThaiArabic),
//         Corporate "Page X of Y" footer, docProps/core+app, TH Sarabun New 16pt (w:szCs="32"), fixed-layout
//         proportional column widths, XML 1.0 control-char sanitization, atomic write via ZipArchive/Deflate.
// - PDF:  ISO A4 vector PDF via Edge headless TrueType/DirectWrite rendering (embeds genuine TH Sarabun New /
//         Leelawadee UI selectable Thai glyphs, repeating table headers, exact Saraban margins, KPI cards & VAT box),
//         with a built-in zero-dependency pure-C# ISO A4 %PDF-1.4 vector fallback when Edge is unavailable.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Security;
using System.Text;
using System.Text.RegularExpressions;
using MicroCode.Core;

namespace MicroCode.Views
{
    public class OfficialDocSpec
    {
        public string Template = "corporate_report";
        public string Title = "";
        public string Subtitle = "";
        public string Organization = "";
        public string Department = "";
        public string DocNumber = "";
        public string DateText = "";
        public string Recipient = "";
        public string Sender = "";
        public string SenderTitle = "";
        public string Reference = "";
        public string Attachment = "";
        public string Classification = "";
        public string Urgency = "";
        public string FooterNote = "";
        public string AccentHex = "#1B365D";
        public bool ThaiNumerals;
        public string Markdown = "";
        public string OutputPath = "";
    }

    public static class OfficialDocumentEngine
    {
        public static readonly HashSet<string> ValidTemplates = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "thai_gov_memo", "thai_gov_external", "thai_gov_announcement", "thai_gov_report",
            "corporate_report", "corporate_memo", "corporate_letter", "corporate_invoice"
        };

        public const int MaxOutputBytes = 4 * 1024 * 1024;

        public static string ToThaiDigits(string s)
        {
            if (string.IsNullOrEmpty(s)) return s ?? "";
            var sb = new StringBuilder(s.Length);
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c >= '0' && c <= '9') sb.Append((char)('\u0E50' + (c - '0')));
                else sb.Append(c);
            }
            return sb.ToString();
        }

        public static string SanitizeXml(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            var sb = new StringBuilder(s.Length);
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c == '\t' || c == '\n' || c == '\r' || (c >= 0x20 && c <= 0xD7FF) || (c >= 0xE000 && c <= 0xFFFD))
                    sb.Append(c);
            }
            return sb.ToString();
        }

        static string XmlEsc(string s)
        {
            return SecurityElement.Escape(SanitizeXml(s)) ?? "";
        }

        static string HtmlEsc(string s)
        {
            return XmlEsc(s).Replace("\n", "<br/>");
        }

        public static bool IsThaiGov(string template)
        {
            return (template ?? "").StartsWith("thai_gov_", StringComparison.OrdinalIgnoreCase);
        }

        public static OfficialDocSpec ParseSpec(Dictionary<string, object> args, string ws, string defaultExt)
        {
            var spec = new OfficialDocSpec();
            string rawMd = DJ.Str(args, "markdown") ?? DJ.Str(args, "content") ?? DJ.Str(args, "body") ?? "";
            string srcPath = DJ.Str(args, "source_path") ?? DJ.Str(args, "input_path");
            if (string.IsNullOrEmpty(rawMd) && !string.IsNullOrEmpty(srcPath))
            {
                string fullSrc = ResolveInsideWorkspace(ws, srcPath);
                if (File.Exists(fullSrc)) rawMd = File.ReadAllText(fullSrc, Encoding.UTF8);
            }
            spec.Markdown = rawMd;
            spec.Title = DJ.Str(args, "title") ?? DJ.Str(args, "subject") ?? "";
            spec.Subtitle = DJ.Str(args, "subtitle") ?? "";
            spec.Organization = DJ.Str(args, "organization") ?? DJ.Str(args, "agency") ?? DJ.Str(args, "company") ?? "";
            spec.Department = DJ.Str(args, "department") ?? DJ.Str(args, "division") ?? "";
            spec.DocNumber = DJ.Str(args, "doc_number") ?? DJ.Str(args, "document_number") ?? DJ.Str(args, "invoice_number") ?? "";
            spec.DateText = DJ.Str(args, "date") ?? DJ.Str(args, "doc_date") ?? "";
            spec.Recipient = DJ.Str(args, "recipient") ?? DJ.Str(args, "to") ?? DJ.Str(args, "client") ?? "";
            spec.Sender = DJ.Str(args, "sender") ?? DJ.Str(args, "author") ?? DJ.Str(args, "signer") ?? "";
            spec.SenderTitle = DJ.Str(args, "sender_title") ?? DJ.Str(args, "signer_title") ?? DJ.Str(args, "position") ?? "";
            spec.Reference = DJ.Str(args, "reference") ?? "";
            spec.Attachment = DJ.Str(args, "attachment") ?? "";
            spec.Classification = DJ.Str(args, "classification") ?? "";
            spec.Urgency = DJ.Str(args, "urgency") ?? "";
            spec.FooterNote = DJ.Str(args, "footer") ?? DJ.Str(args, "footer_note") ?? "";
            string accent = DJ.Str(args, "accent_color") ?? DJ.Str(args, "accent");
            if (!string.IsNullOrEmpty(accent) && Regex.IsMatch(accent.Trim(), "^#[0-9A-Fa-f]{6}$")) spec.AccentHex = accent.Trim();

            string tpl = (DJ.Str(args, "template") ?? "").Trim().ToLowerInvariant();
            if (!ValidTemplates.Contains(tpl)) tpl = DetectTemplate(spec);
            spec.Template = tpl;

            object tnObj;
            if (args != null && args.TryGetValue("thai_numerals", out tnObj) && tnObj is bool) spec.ThaiNumerals = (bool)tnObj;
            else spec.ThaiNumerals = IsThaiGov(spec.Template);

            string outRel = DJ.Str(args, "output_path") ?? DJ.Str(args, "path") ?? DJ.Str(args, "file_path");
            if (string.IsNullOrWhiteSpace(outRel))
            {
                string slug = Regex.Replace(string.IsNullOrWhiteSpace(spec.Title) ? spec.Template : spec.Title, @"[^\p{L}\p{N}_-]+", "_").Trim('_');
                if (slug.Length == 0) slug = "document";
                if (slug.Length > 48) slug = slug.Substring(0, 48);
                outRel = slug + defaultExt;
            }
            if (!outRel.EndsWith(defaultExt, StringComparison.OrdinalIgnoreCase)) outRel += defaultExt;
            spec.OutputPath = ResolveInsideWorkspace(ws, outRel);
            return spec;
        }

        static string DetectTemplate(OfficialDocSpec s)
        {
            string hay = (s.Title + " " + s.Organization + " " + s.Markdown).ToLowerInvariant();
            if (hay.Contains("บันทึกข้อความ")) return "thai_gov_memo";
            if (hay.Contains("ประกาศ") && (hay.Contains("พ.ศ.") || hay.Contains("กระทรวง") || hay.Contains("กรม") || hay.Contains("สำนักงาน"))) return "thai_gov_announcement";
            if (hay.Contains("หนังสือภายนอก") || hay.Contains("ที่ ") && hay.Contains("เรียน ") && hay.Contains("พ.ศ.")) return "thai_gov_external";
            if (hay.Contains("ส่วนราชการ") || hay.Contains("สารบรรณ") || hay.Contains("ราชการ")) return "thai_gov_report";
            if (hay.Contains("invoice") || hay.Contains("ใบแจ้งหนี้") || hay.Contains("ใบกำกับภาษี") || hay.Contains("ใบเสนอราคา")) return "corporate_invoice";
            if (hay.Contains("memorandum") || hay.Contains("internal memo")) return "corporate_memo";
            if (hay.Contains("dear ") && (hay.Contains("sincerely") || hay.Contains("regards"))) return "corporate_letter";
            return "corporate_report";
        }

        static string ResolveInsideWorkspace(string ws, string path)
        {
            string root = Path.GetFullPath(string.IsNullOrWhiteSpace(ws) ? Environment.CurrentDirectory : ws)
                .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string norm = (path ?? "").Replace('/', Path.DirectorySeparatorChar);
            string full = Path.IsPathRooted(norm) ? Path.GetFullPath(norm) : Path.GetFullPath(Path.Combine(root, norm));
            string rootWithSep = root + Path.DirectorySeparatorChar;
            if (!string.Equals(full, root, StringComparison.OrdinalIgnoreCase) &&
                !full.StartsWith(rootWithSep, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Document output path must stay inside workspace: " + path);
            return full;
        }

        static string N(OfficialDocSpec s, string text) { return s.ThaiNumerals ? ToThaiDigits(text) : (text ?? ""); }

        // ── Markdown block parser (shared by DOCX and PDF) ────────────────────
        class DocBlock
        {
            public string Kind; // h1, h2, h3, para, bullet, numbered, table, kpi, totals, code, quote, hr
            public string Text;
            public List<string> Items = new List<string>();
            public List<string[]> Rows = new List<string[]>();
        }

        static List<DocBlock> ParseMarkdown(string md)
        {
            var blocks = new List<DocBlock>();
            var lines = (md ?? "").Replace("\r\n", "\n").Replace("\r", "\n").Split('\n');
            int i = 0;
            while (i < lines.Length)
            {
                string raw = lines[i];
                string trim = raw.Trim();
                if (trim.Length == 0) { i++; continue; }

                // :::kpi or :::totals fenced custom blocks
                if (trim.StartsWith(":::kpi", StringComparison.OrdinalIgnoreCase) || trim.StartsWith(":::totals", StringComparison.OrdinalIgnoreCase))
                {
                    bool isKpi = trim.StartsWith(":::kpi", StringComparison.OrdinalIgnoreCase);
                    var blk = new DocBlock { Kind = isKpi ? "kpi" : "totals" };
                    i++;
                    while (i < lines.Length && !lines[i].Trim().StartsWith(":::"))
                    {
                        string l = lines[i].Trim();
                        if (l.Length > 0) blk.Items.Add(l);
                        i++;
                    }
                    if (i < lines.Length) i++;
                    blocks.Add(blk);
                    continue;
                }

                // Fenced code block
                if (trim.StartsWith("```"))
                {
                    var sb = new StringBuilder();
                    i++;
                    while (i < lines.Length && !lines[i].Trim().StartsWith("```"))
                    {
                        sb.AppendLine(lines[i]);
                        i++;
                    }
                    if (i < lines.Length) i++;
                    blocks.Add(new DocBlock { Kind = "code", Text = sb.ToString().TrimEnd() });
                    continue;
                }

                // Horizontal rule
                if (trim == "---" || trim == "***" || trim == "___") { blocks.Add(new DocBlock { Kind = "hr" }); i++; continue; }

                // Headings
                if (trim.StartsWith("### ")) { blocks.Add(new DocBlock { Kind = "h3", Text = trim.Substring(4).Trim() }); i++; continue; }
                if (trim.StartsWith("## ")) { blocks.Add(new DocBlock { Kind = "h2", Text = trim.Substring(3).Trim() }); i++; continue; }
                if (trim.StartsWith("# ")) { blocks.Add(new DocBlock { Kind = "h1", Text = trim.Substring(2).Trim() }); i++; continue; }

                // Blockquote
                if (trim.StartsWith(">"))
                {
                    var sb = new StringBuilder();
                    while (i < lines.Length && lines[i].Trim().StartsWith(">"))
                    {
                        sb.AppendLine(lines[i].Trim().TrimStart('>').Trim());
                        i++;
                    }
                    blocks.Add(new DocBlock { Kind = "quote", Text = sb.ToString().Trim() });
                    continue;
                }

                // GFM Table
                if (trim.Contains("|") && i + 1 < lines.Length && Regex.IsMatch(lines[i + 1].Trim(), @"^\|?[\s:\-]+\|[\s:\-\|]+$"))
                {
                    var blk = new DocBlock { Kind = "table" };
                    blk.Rows.Add(SplitTableRow(trim));
                    i += 2; // skip header + separator
                    while (i < lines.Length && lines[i].Trim().Contains("|"))
                    {
                        blk.Rows.Add(SplitTableRow(lines[i].Trim()));
                        i++;
                    }
                    blocks.Add(blk);
                    continue;
                }

                // Bullet list
                if (trim.StartsWith("- ") || trim.StartsWith("* "))
                {
                    var blk = new DocBlock { Kind = "bullet" };
                    while (i < lines.Length && (lines[i].Trim().StartsWith("- ") || lines[i].Trim().StartsWith("* ")))
                    {
                        blk.Items.Add(lines[i].Trim().Substring(2).Trim());
                        i++;
                    }
                    blocks.Add(blk);
                    continue;
                }

                // Numbered list
                if (Regex.IsMatch(trim, @"^\d+[\.\)]\s+"))
                {
                    var blk = new DocBlock { Kind = "numbered" };
                    while (i < lines.Length && Regex.IsMatch(lines[i].Trim(), @"^\d+[\.\)]\s+"))
                    {
                        blk.Items.Add(Regex.Replace(lines[i].Trim(), @"^\d+[\.\)]\s+", ""));
                        i++;
                    }
                    blocks.Add(blk);
                    continue;
                }

                // Paragraph
                var psb = new StringBuilder();
                while (i < lines.Length)
                {
                    string l = lines[i].Trim();
                    if (l.Length == 0 || l.StartsWith("#") || l.StartsWith("```") || l.StartsWith(":::") || l.StartsWith("- ") || l.StartsWith("* ") || l.StartsWith(">") || l == "---")
                        break;
                    if (psb.Length > 0) psb.Append(" ");
                    psb.Append(l);
                    i++;
                }
                if (psb.Length > 0) blocks.Add(new DocBlock { Kind = "para", Text = psb.ToString() });
            }
            return blocks;
        }

        static string[] SplitTableRow(string line)
        {
            string s = line.Trim();
            if (s.StartsWith("|")) s = s.Substring(1);
            if (s.EndsWith("|")) s = s.Substring(0, s.Length - 1);
            return s.Split('|').Select(c => c.Trim()).ToArray();
        }

        static string StripInlineMd(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            s = Regex.Replace(s, @"\*\*(.+?)\*\*", "$1");
            s = Regex.Replace(s, @"__(.+?)__", "$1");
            s = Regex.Replace(s, @"\*(.+?)\*", "$1");
            s = Regex.Replace(s, @"`(.+?)`", "$1");
            return s;
        }

        // ── Native OOXML .docx Exporter ───────────────────────────────────────

        public static string ExportDocx(Dictionary<string, object> args, string ws)
        {
            var spec = ParseSpec(args, ws, ".docx");
            bool gov = IsThaiGov(spec.Template);
            string font = gov ? "TH Sarabun New" : "Segoe UI";
            int bodyHalfPts = gov ? 32 : 21; // 16pt Saraban / 10.5pt Corporate
            int h1HalfPts = gov ? 36 : 32;
            int h2HalfPts = gov ? 34 : 26;
            string accent = spec.AccentHex.TrimStart('#');

            // Margins in twips (1 cm = 567 twips): Saraban L=3cm(1701) R=2cm(1134) T=2.5cm(1417) B=2cm(1134)
            int mLeft = gov ? 1701 : 1134;
            int mRight = 1134;
            int mTop = gov ? 1417 : 1134;
            int mBottom = gov ? 1134 : 1280;
            int contentWidthTwips = 11906 - mLeft - mRight; // A4 width = 11906 twips

            var docBody = new StringBuilder();

            // Official Header Block
            if (gov)
            {
                if (!string.IsNullOrEmpty(spec.Urgency))
                    docBody.Append(DocxPara(N(spec, spec.Urgency), font, 32, true, "C00000", "right", 0, 80));
                if (spec.Template == "thai_gov_memo")
                {
                    docBody.Append(DocxPara("บันทึกข้อความ", font, 58, true, "000000", "center", 0, 120));
                    if (!string.IsNullOrEmpty(spec.Organization) || !string.IsNullOrEmpty(spec.Department))
                        docBody.Append(DocxLabelPara("ส่วนราชการ  ", N(spec, (spec.Organization + " " + spec.Department).Trim()), font, bodyHalfPts));
                    if (!string.IsNullOrEmpty(spec.DocNumber) || !string.IsNullOrEmpty(spec.DateText))
                        docBody.Append(DocxLabelPara("ที่  ", N(spec, spec.DocNumber) + "          วันที่  " + N(spec, spec.DateText), font, bodyHalfPts));
                    if (!string.IsNullOrEmpty(spec.Title))
                        docBody.Append(DocxLabelPara("เรื่อง  ", N(spec, spec.Title), font, bodyHalfPts));
                    if (!string.IsNullOrEmpty(spec.Recipient))
                        docBody.Append(DocxLabelPara("เรียน  ", N(spec, spec.Recipient), font, bodyHalfPts));
                }
                else
                {
                    if (spec.Template == "thai_gov_announcement")
                        docBody.Append(DocxPara("ประกาศ " + N(spec, spec.Organization), font, 40, true, "000000", "center", 0, 80));
                    else if (!string.IsNullOrEmpty(spec.Organization))
                        docBody.Append(DocxPara(N(spec, spec.Organization), font, 36, true, "000000", "center", 0, 60));
                    if (!string.IsNullOrEmpty(spec.Title))
                        docBody.Append(DocxPara((spec.Template == "thai_gov_announcement" ? "เรื่อง " : "") + N(spec, spec.Title), font, 36, true, "000000", "center", 0, 120));
                    if (!string.IsNullOrEmpty(spec.DocNumber)) docBody.Append(DocxLabelPara("ที่  ", N(spec, spec.DocNumber), font, bodyHalfPts));
                    if (!string.IsNullOrEmpty(spec.DateText)) docBody.Append(DocxLabelPara("วันที่  ", N(spec, spec.DateText), font, bodyHalfPts));
                    if (!string.IsNullOrEmpty(spec.Recipient)) docBody.Append(DocxLabelPara("เรียน  ", N(spec, spec.Recipient), font, bodyHalfPts));
                    if (!string.IsNullOrEmpty(spec.Reference)) docBody.Append(DocxLabelPara("อ้างถึง  ", N(spec, spec.Reference), font, bodyHalfPts));
                    if (!string.IsNullOrEmpty(spec.Attachment)) docBody.Append(DocxLabelPara("สิ่งที่ส่งมาด้วย  ", N(spec, spec.Attachment), font, bodyHalfPts));
                }
                docBody.Append(DocxRule(accent));
            }
            else
            {
                if (!string.IsNullOrEmpty(spec.Organization))
                    docBody.Append(DocxPara(spec.Organization.ToUpperInvariant(), font, 20, true, accent, "left", 0, 40));
                if (!string.IsNullOrEmpty(spec.Title))
                    docBody.Append(DocxPara(spec.Title, font, 40, true, "111827", "left", 0, 60));
                if (!string.IsNullOrEmpty(spec.Subtitle))
                    docBody.Append(DocxPara(spec.Subtitle, font, 22, false, "4B5563", "left", 0, 100));
                var metaBits = new List<string>();
                if (!string.IsNullOrEmpty(spec.DocNumber)) metaBits.Add("Ref: " + spec.DocNumber);
                if (!string.IsNullOrEmpty(spec.DateText)) metaBits.Add("Date: " + spec.DateText);
                if (!string.IsNullOrEmpty(spec.Recipient)) metaBits.Add("To: " + spec.Recipient);
                if (!string.IsNullOrEmpty(spec.Sender)) metaBits.Add("From: " + spec.Sender);
                if (metaBits.Count > 0)
                    docBody.Append(DocxPara(string.Join("   |   ", metaBits), font, 19, false, "6B7280", "left", 0, 120));
                docBody.Append(DocxRule(accent));
            }

            // Content blocks
            var blocks = ParseMarkdown(spec.Markdown);
            foreach (var b in blocks)
            {
                switch (b.Kind)
                {
                    case "h1": docBody.Append(DocxPara(N(spec, StripInlineMd(b.Text)), font, h1HalfPts, true, gov ? "000000" : accent, "left", 200, 80)); break;
                    case "h2": docBody.Append(DocxPara(N(spec, StripInlineMd(b.Text)), font, h2HalfPts, true, gov ? "000000" : accent, "left", 160, 60)); break;
                    case "h3": docBody.Append(DocxPara(N(spec, StripInlineMd(b.Text)), font, bodyHalfPts, true, "1F2937", "left", 120, 40)); break;
                    case "para":
                        docBody.Append(DocxPara(N(spec, StripInlineMd(b.Text)), font, bodyHalfPts, false, "111827", gov ? "both" : "left", 40, 100, gov ? 1417 : 0));
                        break;
                    case "bullet":
                        foreach (var it in b.Items)
                            docBody.Append(DocxPara("•  " + N(spec, StripInlineMd(it)), font, bodyHalfPts, false, "111827", "left", 20, 60, 0, 360));
                        break;
                    case "numbered":
                        for (int idx = 0; idx < b.Items.Count; idx++)
                            docBody.Append(DocxPara(N(spec, (idx + 1) + ". ") + N(spec, StripInlineMd(b.Items[idx])), font, bodyHalfPts, false, "111827", "left", 20, 60, 0, 360));
                        break;
                    case "quote":
                        docBody.Append(DocxPara(N(spec, StripInlineMd(b.Text)), font, bodyHalfPts, false, "374151", "left", 80, 100, 0, 480));
                        break;
                    case "code":
                        docBody.Append(DocxPara(b.Text, "Consolas", 18, false, "111827", "left", 80, 100, 0, 240));
                        break;
                    case "hr":
                        docBody.Append(DocxRule("D1D5DB"));
                        break;
                    case "table":
                        docBody.Append(DocxTable(b.Rows, font, gov ? 30 : 19, accent, contentWidthTwips, spec));
                        break;
                    case "kpi":
                    {
                        var rows = new List<string[]>();
                        var hdr = new List<string>();
                        var vals = new List<string>();
                        foreach (var item in b.Items)
                        {
                            var parts = item.Split(new[] { '|' }, 2);
                            hdr.Add(parts[0].Trim());
                            vals.Add(parts.Length > 1 ? parts[1].Trim() : "");
                        }
                        if (hdr.Count > 0) { rows.Add(hdr.ToArray()); rows.Add(vals.ToArray()); docBody.Append(DocxTable(rows, font, gov ? 30 : 20, accent, contentWidthTwips, spec)); }
                        break;
                    }
                    case "totals":
                    {
                        var rows = new List<string[]>();
                        rows.Add(new[] { "Item", "Amount" });
                        foreach (var item in b.Items)
                        {
                            var parts = item.Split(new[] { '|' }, 2);
                            rows.Add(new[] { parts[0].Trim(), parts.Length > 1 ? parts[1].Trim() : "" });
                        }
                        docBody.Append(DocxTable(rows, font, gov ? 30 : 20, accent, contentWidthTwips, spec));
                        break;
                    }
                }
            }

            // Signature block
            if (!string.IsNullOrEmpty(spec.Sender))
            {
                docBody.Append(DocxPara("", font, bodyHalfPts, false, "000000", "right", 240, 60));
                docBody.Append(DocxPara("(ลงชื่อ) ...................................................", font, bodyHalfPts, false, "111827", "right", 80, 40));
                docBody.Append(DocxPara("(" + N(spec, spec.Sender) + ")", font, bodyHalfPts, false, "111827", "right", 20, 40));
                if (!string.IsNullOrEmpty(spec.SenderTitle))
                    docBody.Append(DocxPara(N(spec, spec.SenderTitle), font, bodyHalfPts, false, "4B5563", "right", 20, 80));
            }

            // Section properties (A4 + Saraban header from page 2 via titlePg)
            string sectPr =
                "<w:sectPr>" +
                (gov ? "<w:headerReference w:type=\"default\" r:id=\"rId2\"/><w:titlePg/>" : "<w:footerReference w:type=\"default\" r:id=\"rId3\"/>") +
                "<w:pgSz w:w=\"11906\" w:h=\"16838\"/>" +
                "<w:pgMar w:top=\"" + mTop + "\" w:right=\"" + mRight + "\" w:bottom=\"" + mBottom + "\" w:left=\"" + mLeft + "\" w:header=\"709\" w:footer=\"709\" w:gutter=\"0\"/>" +
                "</w:sectPr>";

            string documentXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">" +
                "<w:body>" + docBody.ToString() + sectPr + "</w:body></w:document>";

            string headerXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<w:hdr xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">" +
                "<w:p><w:pPr><w:jc w:val=\"center\"/></w:pPr>" +
                "<w:r><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/><w:sz w:val=\"32\"/><w:szCs w:val=\"32\"/></w:rPr><w:t xml:space=\"preserve\">- </w:t></w:r>" +
                "<w:fldSimple w:instr=\"" + (spec.ThaiNumerals ? "PAGE \\* ThaiArabic" : "PAGE") + "\"/>" +
                "<w:r><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/><w:sz w:val=\"32\"/><w:szCs w:val=\"32\"/></w:rPr><w:t xml:space=\"preserve\"> -</w:t></w:r>" +
                "</w:p></w:hdr>";

            string footerXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<w:ftr xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">" +
                "<w:p><w:pPr><w:jc w:val=\"right\"/></w:pPr>" +
                "<w:r><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/><w:color w:val=\"6B7280\"/><w:sz w:val=\"18\"/><w:szCs w:val=\"18\"/></w:rPr><w:t xml:space=\"preserve\">" +
                XmlEsc(string.IsNullOrEmpty(spec.FooterNote) ? "Page " : spec.FooterNote + "   |   Page ") + "</w:t></w:r>" +
                "<w:fldSimple w:instr=\"PAGE\"/>" +
                "<w:r><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/><w:color w:val=\"6B7280\"/><w:sz w:val=\"18\"/><w:szCs w:val=\"18\"/></w:rPr><w:t xml:space=\"preserve\"> of </w:t></w:r>" +
                "<w:fldSimple w:instr=\"NUMPAGES\"/>" +
                "</w:p></w:ftr>";

            string stylesXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">" +
                "<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/><w:sz w:val=\"" + bodyHalfPts + "\"/><w:szCs w:val=\"" + bodyHalfPts + "\"/></w:rPr></w:rPrDefault></w:docDefaults>" +
                "</w:styles>";

            string contentTypesXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">" +
                "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>" +
                "<Default Extension=\"xml\" ContentType=\"application/xml\"/>" +
                "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>" +
                "<Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>" +
                "<Override PartName=\"/word/header1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml\"/>" +
                "<Override PartName=\"/word/footer1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml\"/>" +
                "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>" +
                "<Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>" +
                "</Types>";

            string rootRelsXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
                "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>" +
                "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/>" +
                "<Relationship Id=\"rId3\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties\" Target=\"docProps/app.xml\"/>" +
                "</Relationships>";

            string docRelsXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" +
                "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>" +
                "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/header\" Target=\"header1.xml\"/>" +
                "<Relationship Id=\"rId3\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer\" Target=\"footer1.xml\"/>" +
                "</Relationships>";

            string nowIso = DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ", CultureInfo.InvariantCulture);
            string coreXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">" +
                "<dc:title>" + XmlEsc(spec.Title) + "</dc:title>" +
                "<dc:creator>" + XmlEsc(string.IsNullOrEmpty(spec.Sender) ? "MicroCode" : spec.Sender) + "</dc:creator>" +
                "<dcterms:created xsi:type=\"dcterms:W3CDTF\">" + nowIso + "</dcterms:created>" +
                "<dcterms:modified xsi:type=\"dcterms:W3CDTF\">" + nowIso + "</dcterms:modified>" +
                "</cp:coreProperties>";

            string appXml =
                "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>" +
                "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>MicroCode Official Document Engine</Application></Properties>";

            Directory.CreateDirectory(Path.GetDirectoryName(spec.OutputPath));
            string tmp = spec.OutputPath + ".tmp." + Guid.NewGuid().ToString("N").Substring(0, 8);
            using (var fs = new FileStream(tmp, FileMode.Create, FileAccess.Write))
            using (var zip = new ZipArchive(fs, ZipArchiveMode.Create, false))
            {
                WriteZipEntry(zip, "[Content_Types].xml", contentTypesXml);
                WriteZipEntry(zip, "_rels/.rels", rootRelsXml);
                WriteZipEntry(zip, "docProps/core.xml", coreXml);
                WriteZipEntry(zip, "docProps/app.xml", appXml);
                WriteZipEntry(zip, "word/_rels/document.xml.rels", docRelsXml);
                WriteZipEntry(zip, "word/styles.xml", stylesXml);
                WriteZipEntry(zip, "word/header1.xml", headerXml);
                WriteZipEntry(zip, "word/footer1.xml", footerXml);
                WriteZipEntry(zip, "word/document.xml", documentXml);
            }
            AtomicMove(tmp, spec.OutputPath);
            long bytes = new FileInfo(spec.OutputPath).Length;
            return "Exported DOCX (" + spec.Template + ", " + bytes + " bytes) -> " + spec.OutputPath;
        }

        static void WriteZipEntry(ZipArchive zip, string entryName, string content)
        {
            var e = zip.CreateEntry(entryName, CompressionLevel.Optimal);
            using (var s = e.Open())
            {
                byte[] b = new UTF8Encoding(false).GetBytes(content);
                s.Write(b, 0, b.Length);
            }
        }

        static string DocxPara(string text, string font, int halfPts, bool bold, string colorHex, string align, int before, int after, int firstLineIndent = 0, int leftIndent = 0)
        {
            var ind = (firstLineIndent > 0 || leftIndent > 0)
                ? "<w:ind" + (leftIndent > 0 ? " w:left=\"" + leftIndent + "\"" : "") + (firstLineIndent > 0 ? " w:firstLine=\"" + firstLineIndent + "\"" : "") + "/>"
                : "";
            return "<w:p><w:pPr><w:jc w:val=\"" + align + "\"/><w:spacing w:before=\"" + before + "\" w:after=\"" + after + "\"/>" + ind + "</w:pPr>" +
                   "<w:r><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/>" +
                   (bold ? "<w:b/><w:bCs/>" : "") +
                   "<w:color w:val=\"" + colorHex + "\"/><w:sz w:val=\"" + halfPts + "\"/><w:szCs w:val=\"" + halfPts + "\"/></w:rPr>" +
                   "<w:t xml:space=\"preserve\">" + XmlEsc(text) + "</w:t></w:r></w:p>";
        }

        static string DocxLabelPara(string label, string value, string font, int halfPts)
        {
            return "<w:p><w:pPr><w:spacing w:before=\"20\" w:after=\"60\"/></w:pPr>" +
                   "<w:r><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/><w:b/><w:bCs/><w:sz w:val=\"" + halfPts + "\"/><w:szCs w:val=\"" + halfPts + "\"/></w:rPr><w:t xml:space=\"preserve\">" + XmlEsc(label) + "</w:t></w:r>" +
                   "<w:r><w:rPr><w:rFonts w:ascii=\"" + font + "\" w:hAnsi=\"" + font + "\" w:cs=\"" + font + "\"/><w:sz w:val=\"" + halfPts + "\"/><w:szCs w:val=\"" + halfPts + "\"/></w:rPr><w:t xml:space=\"preserve\">" + XmlEsc(value) + "</w:t></w:r></w:p>";
        }

        static string DocxRule(string colorHex)
        {
            return "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"8\" w:space=\"1\" w:color=\"" + colorHex + "\"/></w:pBdr><w:spacing w:before=\"60\" w:after=\"120\"/></w:pPr></w:p>";
        }

        static string DocxTable(List<string[]> rows, string font, int halfPts, string accent, int totalWidthTwips, OfficialDocSpec spec)
        {
            if (rows == null || rows.Count == 0) return "";
            int cols = rows.Max(r => r.Length);
            if (cols <= 0) return "";
            // Proportional column widths based on average text length
            double[] weights = new double[cols];
            for (int c = 0; c < cols; c++)
            {
                double maxLen = 6;
                foreach (var r in rows) if (c < r.Length) maxLen = Math.Max(maxLen, Math.Min(42, r[c].Length));
                weights[c] = maxLen;
            }
            double wSum = weights.Sum();
            int[] colTwips = weights.Select(w => Math.Max(900, (int)Math.Round(totalWidthTwips * (w / wSum)))).ToArray();

            var sb = new StringBuilder();
            sb.Append("<w:tbl><w:tblPr><w:tblW w:w=\"").Append(totalWidthTwips).Append("\" w:type=\"dxa\"/><w:tblLayout w:type=\"fixed\"/>");
            sb.Append("<w:tblBorders><w:top w:val=\"single\" w:sz=\"4\" w:color=\"CBD5E1\"/><w:bottom w:val=\"single\" w:sz=\"6\" w:color=\"").Append(accent).Append("\"/><w:insideH w:val=\"single\" w:sz=\"4\" w:color=\"E2E8F0\"/><w:left w:val=\"none\"/><w:right w:val=\"none\"/><w:insideV w:val=\"single\" w:sz=\"4\" w:color=\"E2E8F0\"/></w:tblBorders></w:tblPr><w:tblGrid>");
            for (int c = 0; c < cols; c++) sb.Append("<w:gridCol w:w=\"").Append(colTwips[c]).Append("\"/>");
            sb.Append("</w:tblGrid>");
            for (int rIdx = 0; rIdx < rows.Count; rIdx++)
            {
                bool isHdr = rIdx == 0;
                sb.Append("<w:tr>");
                if (isHdr) sb.Append("<w:trPr><w:tblHeader/></w:trPr>");
                for (int c = 0; c < cols; c++)
                {
                    string cell = c < rows[rIdx].Length ? N(spec, StripInlineMd(rows[rIdx][c])) : "";
                    sb.Append("<w:tc><w:tcPr><w:tcW w:w=\"").Append(colTwips[c]).Append("\" w:type=\"dxa\"/>");
                    if (isHdr) sb.Append("<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"").Append(accent).Append("\"/>");
                    else if (rIdx % 2 == 0) sb.Append("<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F8FAFC\"/>");
                    sb.Append("<w:tcMar><w:top w:w=\"80\" w:type=\"dxa\"/><w:bottom w:w=\"80\" w:type=\"dxa\"/><w:left w:w=\"110\" w:type=\"dxa\"/><w:right w:w=\"110\" w:type=\"dxa\"/></w:tcMar></w:tcPr>");
                    sb.Append(DocxPara(cell, font, halfPts, isHdr, isHdr ? "FFFFFF" : "111827", "left", 0, 0));
                    sb.Append("</w:tc>");
                }
                sb.Append("</w:tr>");
            }
            sb.Append("</w:tbl><w:p/>");
            return sb.ToString();
        }

        // ── ISO A4 Vector PDF Exporter (Edge DirectWrite TrueType + Pure-C# %PDF-1.4 Fallback) ──

        public static string ExportPdf(Dictionary<string, object> args, string ws)
        {
            var spec = ParseSpec(args, ws, ".pdf");
            Directory.CreateDirectory(Path.GetDirectoryName(spec.OutputPath));
            string tmpPdf = spec.OutputPath + ".tmp." + Guid.NewGuid().ToString("N").Substring(0, 8) + ".pdf";

            bool renderedByEdge = false;
            string edge = FindEdgeExecutable();
            if (!string.IsNullOrEmpty(edge))
            {
                string tmpHtml = Path.Combine(Path.GetTempPath(), "mc-doc-" + Guid.NewGuid().ToString("N").Substring(0, 10) + ".html");
                try
                {
                    File.WriteAllText(tmpHtml, BuildOfficialHtml(spec), new UTF8Encoding(false));
                    string uri = new Uri(tmpHtml).AbsoluteUri;
                    var psi = new ProcessStartInfo(edge, "--headless=new --disable-gpu --no-sandbox --no-pdf-header-footer --print-to-pdf=\"" + tmpPdf + "\" \"" + uri + "\"")
                    {
                        UseShellExecute = false,
                        RedirectStandardOutput = true,
                        RedirectStandardError = true,
                        CreateNoWindow = true
                    };
                    using (var p = Process.Start(psi))
                    {
                        if (p != null)
                        {
                            var outTask = p.StandardOutput.ReadToEndAsync();
                            var errTask = p.StandardError.ReadToEndAsync();
                            if (!p.WaitForExit(20000))
                            {
                                try { p.Kill(); } catch { }
                                try { p.StandardOutput.Close(); } catch { }
                                try { p.StandardError.Close(); } catch { }
                            }
                            else if (!System.Threading.Tasks.Task.WhenAll(outTask, errTask).Wait(1000))
                            {
                                try { p.StandardOutput.Close(); } catch { }
                                try { p.StandardError.Close(); } catch { }
                            }
                            if (File.Exists(tmpPdf) && new FileInfo(tmpPdf).Length > 512) renderedByEdge = true;
                        }
                    }
                }
                catch { }
                finally { try { if (File.Exists(tmpHtml)) File.Delete(tmpHtml); } catch { } }
            }

            if (!renderedByEdge)
            {
                WritePureVectorPdf(spec, tmpPdf);
            }

            AtomicMove(tmpPdf, spec.OutputPath);
            long bytes = new FileInfo(spec.OutputPath).Length;
            return "Exported PDF (" + spec.Template + ", " + (renderedByEdge ? "DirectWrite Vector" : "Pure-PDF Vector") + ", " + bytes + " bytes) -> " + spec.OutputPath;
        }

        static string FindEdgeExecutable()
        {
            string[] cands =
            {
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), "Microsoft", "Edge", "Application", "msedge.exe"),
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Microsoft", "Edge", "Application", "msedge.exe")
            };
            foreach (var c in cands) if (File.Exists(c)) return c;
            return null;
        }

        public static string BuildOfficialHtml(OfficialDocSpec spec)
        {
            bool gov = IsThaiGov(spec.Template);
            string marginCss = gov ? "2.5cm 2.0cm 2.0cm 3.0cm" : "2.0cm 2.0cm 2.2cm 2.0cm";
            string fontCss = gov ? "'TH Sarabun New', 'Sarabun', 'Leelawadee UI', sans-serif" : "'Segoe UI', 'TH Sarabun New', 'Leelawadee UI', sans-serif";
            string fontSize = gov ? "16pt" : "10.5pt";

            var sb = new StringBuilder();
            sb.Append("<!doctype html><html lang=\"th\"><head><meta charset=\"utf-8\"/><title>").Append(HtmlEsc(spec.Title)).Append("</title><style>");
            sb.Append("@page { size: A4; margin: ").Append(marginCss).Append("; }");
            sb.Append("body { font-family: ").Append(fontCss).Append("; font-size: ").Append(fontSize).Append("; line-height: ").Append(gov ? "1.35" : "1.5").Append("; color: #111827; margin: 0; }");
            sb.Append("h1 { font-size: ").Append(gov ? "20pt" : "18pt").Append("; color: ").Append(gov ? "#000" : spec.AccentHex).Append("; margin: 14pt 0 6pt; }");
            sb.Append("h2 { font-size: ").Append(gov ? "18pt" : "13pt").Append("; color: ").Append(gov ? "#000" : spec.AccentHex).Append("; margin: 12pt 0 5pt; border-bottom: 1pt solid #E5E7EB; padding-bottom: 2pt; }");
            sb.Append("h3 { font-size: ").Append(gov ? "16pt" : "11pt").Append("; margin: 10pt 0 4pt; }");
            sb.Append("p { margin: 0 0 8pt; ").Append(gov ? "text-indent: 2.5cm; text-align: justify;" : "").Append(" }");
            sb.Append(".no-indent { text-indent: 0 !important; }");
            sb.Append(".rule { border: 0; border-top: 1.5pt solid ").Append(spec.AccentHex).Append("; margin: 8pt 0 12pt; }");
            sb.Append("table { width: 100%; border-collapse: collapse; margin: 10pt 0 14pt; font-variant-numeric: tabular-nums; table-layout: fixed; word-wrap: break-word; }");
            sb.Append("thead { display: table-header-group; } tr { break-inside: avoid; }");
            sb.Append("th { background: ").Append(spec.AccentHex).Append("; color: #FFF; font-weight: 600; text-align: left; padding: 6pt 8pt; border: 0.5pt solid ").Append(spec.AccentHex).Append("; }");
            sb.Append("td { padding: 5pt 8pt; border: 0.5pt solid #CBD5E1; vertical-align: top; }");
            sb.Append("tbody tr:nth-child(even) td { background: #F8FAFC; }");
            sb.Append(".kpi-grid { display: flex; gap: 10pt; margin: 10pt 0 14pt; break-inside: avoid; }");
            sb.Append(".kpi-card { flex: 1; border: 1pt solid #CBD5E1; border-top: 2.5pt solid ").Append(spec.AccentHex).Append("; border-radius: 4pt; padding: 8pt 10pt; background: #F8FAFC; }");
            sb.Append(".kpi-lbl { font-size: 9pt; color: #4B5563; } .kpi-val { font-size: 15pt; font-weight: 700; color: #111827; font-variant-numeric: tabular-nums; }");
            sb.Append(".totals { width: 52%; margin-left: auto; border: 1pt solid #CBD5E1; border-radius: 4pt; padding: 8pt 12pt; background: #F8FAFC; break-inside: avoid; }");
            sb.Append(".tot-row { display: flex; justify-content: space-between; padding: 3pt 0; font-variant-numeric: tabular-nums; }");
            sb.Append(".tot-row:last-child { font-weight: 700; border-top: 1pt solid ").Append(spec.AccentHex).Append("; margin-top: 4pt; padding-top: 6pt; }");
            sb.Append(".sig { margin-top: 28pt; text-align: right; break-inside: avoid; }");
            sb.Append("pre { background: #F3F4F6; border: 0.5pt solid #D1D5DB; padding: 8pt; font-family: Consolas, monospace; font-size: 9pt; white-space: pre-wrap; }");
            sb.Append("blockquote { border-left: 3pt solid ").Append(spec.AccentHex).Append("; margin: 8pt 0; padding: 4pt 10pt; color: #374151; background: #F8FAFC; }");
            sb.Append("</style></head><body>");

            if (gov)
            {
                if (!string.IsNullOrEmpty(spec.Urgency)) sb.Append("<div style='text-align:right;color:#C00000;font-weight:700;'>").Append(HtmlEsc(N(spec, spec.Urgency))).Append("</div>");
                if (spec.Template == "thai_gov_memo")
                    sb.Append("<div style='text-align:center;font-size:29pt;font-weight:700;margin-bottom:6pt;'>บันทึกข้อความ</div>");
                else if (spec.Template == "thai_gov_announcement")
                    sb.Append("<div style='text-align:center;font-size:20pt;font-weight:700;'>ประกาศ ").Append(HtmlEsc(N(spec, spec.Organization))).Append("</div>");
                if (!string.IsNullOrEmpty(spec.Organization) && spec.Template != "thai_gov_announcement")
                    sb.Append("<p class='no-indent'><strong>ส่วนราชการ</strong> ").Append(HtmlEsc(N(spec, (spec.Organization + " " + spec.Department).Trim()))).Append("</p>");
                if (!string.IsNullOrEmpty(spec.DocNumber) || !string.IsNullOrEmpty(spec.DateText))
                    sb.Append("<p class='no-indent'><strong>ที่</strong> ").Append(HtmlEsc(N(spec, spec.DocNumber))).Append(" &nbsp;&nbsp;&nbsp;&nbsp;<strong>วันที่</strong> ").Append(HtmlEsc(N(spec, spec.DateText))).Append("</p>");
                if (!string.IsNullOrEmpty(spec.Title))
                    sb.Append("<p class='no-indent'><strong>เรื่อง</strong> ").Append(HtmlEsc(N(spec, spec.Title))).Append("</p>");
                if (!string.IsNullOrEmpty(spec.Recipient))
                    sb.Append("<p class='no-indent'><strong>เรียน</strong> ").Append(HtmlEsc(N(spec, spec.Recipient))).Append("</p>");
            }
            else
            {
                if (!string.IsNullOrEmpty(spec.Organization))
                    sb.Append("<div style='font-size:9.5pt;font-weight:700;color:").Append(spec.AccentHex).Append(";letter-spacing:0.04em;'>").Append(HtmlEsc(spec.Organization.ToUpperInvariant())).Append("</div>");
                if (!string.IsNullOrEmpty(spec.Title))
                    sb.Append("<h1 style='margin-top:4pt;'>").Append(HtmlEsc(spec.Title)).Append("</h1>");
                if (!string.IsNullOrEmpty(spec.Subtitle))
                    sb.Append("<p class='no-indent' style='color:#4B5563;'>").Append(HtmlEsc(spec.Subtitle)).Append("</p>");
                var meta = new List<string>();
                if (!string.IsNullOrEmpty(spec.DocNumber)) meta.Add("Ref: " + spec.DocNumber);
                if (!string.IsNullOrEmpty(spec.DateText)) meta.Add("Date: " + spec.DateText);
                if (!string.IsNullOrEmpty(spec.Recipient)) meta.Add("To: " + spec.Recipient);
                if (!string.IsNullOrEmpty(spec.Sender)) meta.Add("From: " + spec.Sender);
                if (meta.Count > 0) sb.Append("<p class='no-indent' style='font-size:9.5pt;color:#6B7280;'>").Append(HtmlEsc(string.Join("  |  ", meta))).Append("</p>");
            }
            sb.Append("<hr class='rule'/>");

            foreach (var b in ParseMarkdown(spec.Markdown))
            {
                switch (b.Kind)
                {
                    case "h1": sb.Append("<h1>").Append(HtmlEsc(N(spec, StripInlineMd(b.Text)))).Append("</h1>"); break;
                    case "h2": sb.Append("<h2>").Append(HtmlEsc(N(spec, StripInlineMd(b.Text)))).Append("</h2>"); break;
                    case "h3": sb.Append("<h3>").Append(HtmlEsc(N(spec, StripInlineMd(b.Text)))).Append("</h3>"); break;
                    case "para": sb.Append("<p>").Append(HtmlEsc(N(spec, StripInlineMd(b.Text)))).Append("</p>"); break;
                    case "bullet":
                        sb.Append("<ul>");
                        foreach (var it in b.Items) sb.Append("<li>").Append(HtmlEsc(N(spec, StripInlineMd(it)))).Append("</li>");
                        sb.Append("</ul>");
                        break;
                    case "numbered":
                        sb.Append("<ol>");
                        foreach (var it in b.Items) sb.Append("<li>").Append(HtmlEsc(N(spec, StripInlineMd(it)))).Append("</li>");
                        sb.Append("</ol>");
                        break;
                    case "quote": sb.Append("<blockquote>").Append(HtmlEsc(N(spec, StripInlineMd(b.Text)))).Append("</blockquote>"); break;
                    case "code": sb.Append("<pre>").Append(HtmlEsc(b.Text)).Append("</pre>"); break;
                    case "hr": sb.Append("<hr/>"); break;
                    case "table":
                        sb.Append("<table><thead><tr>");
                        foreach (var h in b.Rows[0]) sb.Append("<th>").Append(HtmlEsc(N(spec, StripInlineMd(h)))).Append("</th>");
                        sb.Append("</tr></thead><tbody>");
                        for (int r = 1; r < b.Rows.Count; r++)
                        {
                            sb.Append("<tr>");
                            for (int c = 0; c < b.Rows[0].Length; c++)
                                sb.Append("<td>").Append(HtmlEsc(N(spec, StripInlineMd(c < b.Rows[r].Length ? b.Rows[r][c] : "")))).Append("</td>");
                            sb.Append("</tr>");
                        }
                        sb.Append("</tbody></table>");
                        break;
                    case "kpi":
                        sb.Append("<div class='kpi-grid'>");
                        foreach (var it in b.Items)
                        {
                            var parts = it.Split(new[] { '|' }, 2);
                            sb.Append("<div class='kpi-card'><div class='kpi-lbl'>").Append(HtmlEsc(N(spec, parts[0].Trim()))).Append("</div><div class='kpi-val'>").Append(HtmlEsc(N(spec, parts.Length > 1 ? parts[1].Trim() : ""))).Append("</div></div>");
                        }
                        sb.Append("</div>");
                        break;
                    case "totals":
                        sb.Append("<div class='totals'>");
                        foreach (var it in b.Items)
                        {
                            var parts = it.Split(new[] { '|' }, 2);
                            sb.Append("<div class='tot-row'><span>").Append(HtmlEsc(N(spec, parts[0].Trim()))).Append("</span><span>").Append(HtmlEsc(N(spec, parts.Length > 1 ? parts[1].Trim() : ""))).Append("</span></div>");
                        }
                        sb.Append("</div>");
                        break;
                }
            }

            if (!string.IsNullOrEmpty(spec.Sender))
            {
                sb.Append("<div class='sig'><div>(ลงชื่อ) ...................................................</div><div>(").Append(HtmlEsc(N(spec, spec.Sender))).Append(")</div>");
                if (!string.IsNullOrEmpty(spec.SenderTitle)) sb.Append("<div style='color:#4B5563;'>").Append(HtmlEsc(N(spec, spec.SenderTitle))).Append("</div>");
                sb.Append("</div>");
            }
            sb.Append("</body></html>");
            return sb.ToString();
        }

        /// <summary>Zero-dependency pure-C# ISO A4 %PDF-1.4 writer (fallback when Edge is absent).</summary>
        public static void WritePureVectorPdf(OfficialDocSpec spec, string outPath)
        {
            var lines = new List<string>();
            if (!string.IsNullOrEmpty(spec.Organization)) lines.Add(spec.Organization);
            if (!string.IsNullOrEmpty(spec.Title)) lines.Add(spec.Title);
            if (!string.IsNullOrEmpty(spec.DocNumber)) lines.Add("Ref: " + spec.DocNumber + (string.IsNullOrEmpty(spec.DateText) ? "" : " | Date: " + spec.DateText));
            lines.Add(new string('-', 72));
            foreach (var b in ParseMarkdown(spec.Markdown))
            {
                if (!string.IsNullOrEmpty(b.Text))
                    foreach (var l in WrapLines(StripInlineMd(b.Text), 84)) lines.Add(l);
                foreach (var it in b.Items)
                    foreach (var l in WrapLines("- " + StripInlineMd(it), 82)) lines.Add(l);
                foreach (var r in b.Rows)
                    lines.Add(string.Join(" | ", r.Select(StripInlineMd)));
                lines.Add("");
            }

            var pages = new List<string>();
            const int perPage = 44;
            for (int i = 0; i < Math.Max(1, lines.Count); i += perPage)
            {
                var cs = new StringBuilder();
                cs.AppendLine("BT /F1 11 Tf 56 785 Td 16 TL");
                int end = Math.Min(lines.Count, i + perPage);
                for (int k = i; k < end; k++)
                {
                    string safe = PdfAsciiEscape(lines[k]);
                    cs.Append("(").Append(safe).AppendLine(") Tj T*");
                }
                cs.AppendLine("ET");
                pages.Add(cs.ToString());
            }

            var objs = new List<string>();
            // 1: Catalog, 2: Pages, 3: Font, 4: Info, then per-page Page + Stream
            int firstPageObj = 5;
            var kids = new StringBuilder();
            for (int p = 0; p < pages.Count; p++) kids.Append(firstPageObj + p * 2).Append(" 0 R ");
            objs.Add("<< /Type /Catalog /Pages 2 0 R >>");
            objs.Add("<< /Type /Pages /Kids [ " + kids.ToString().Trim() + " ] /Count " + pages.Count + " >>");
            objs.Add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>");
            objs.Add("<< /Title (" + PdfAsciiEscape(spec.Title) + ") /Author (" + PdfAsciiEscape(string.IsNullOrEmpty(spec.Sender) ? "MicroCode" : spec.Sender) + ") /Creator (MicroCode Official Document Engine) >>");
            for (int p = 0; p < pages.Count; p++)
            {
                int streamObj = firstPageObj + p * 2 + 1;
                objs.Add("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595.28 841.89] /Resources << /Font << /F1 3 0 R >> >> /Contents " + streamObj + " 0 R >>");
                objs.Add("<< /Length " + Encoding.ASCII.GetByteCount(pages[p]) + " >>\nstream\n" + pages[p] + "endstream");
            }

            var pdf = new StringBuilder();
            pdf.AppendLine("%PDF-1.4");
            var offsets = new List<int> { 0 };
            for (int idx = 0; idx < objs.Count; idx++)
            {
                offsets.Add(Encoding.ASCII.GetByteCount(pdf.ToString()));
                pdf.Append(idx + 1).AppendLine(" 0 obj");
                pdf.AppendLine(objs[idx]);
                pdf.AppendLine("endobj");
            }
            int xrefPos = Encoding.ASCII.GetByteCount(pdf.ToString());
            pdf.AppendLine("xref");
            pdf.Append("0 ").AppendLine((objs.Count + 1).ToString(CultureInfo.InvariantCulture));
            pdf.AppendLine("0000000000 65535 f ");
            for (int idx = 1; idx < offsets.Count; idx++)
                pdf.Append(offsets[idx].ToString("D10", CultureInfo.InvariantCulture)).AppendLine(" 00000 n ");
            pdf.AppendLine("trailer");
            pdf.Append("<< /Size ").Append(objs.Count + 1).AppendLine(" /Root 1 0 R /Info 4 0 R >>");
            pdf.AppendLine("startxref");
            pdf.AppendLine(xrefPos.ToString(CultureInfo.InvariantCulture));
            pdf.AppendLine("%%EOF");

            File.WriteAllBytes(outPath, Encoding.ASCII.GetBytes(pdf.ToString()));
        }

        static string PdfAsciiEscape(string s)
        {
            var sb = new StringBuilder();
            foreach (char c in s ?? "")
            {
                if (c == '(' || c == ')' || c == '\\') { sb.Append('\\').Append(c); }
                else if (c >= 32 && c <= 126) sb.Append(c);
                else if (c == '\t') sb.Append("    ");
                else sb.Append('?');
            }
            return sb.ToString();
        }

        static IEnumerable<string> WrapLines(string text, int maxCols)
        {
            if (string.IsNullOrEmpty(text)) { yield return ""; yield break; }
            int i = 0;
            while (i < text.Length)
            {
                int len = Math.Min(maxCols, text.Length - i);
                if (i + len < text.Length)
                {
                    int sp = text.LastIndexOf(' ', i + len, len);
                    if (sp > i + 10) len = sp - i;
                }
                yield return text.Substring(i, len).Trim();
                i += len;
                while (i < text.Length && text[i] == ' ') i++;
            }
        }

        static void AtomicMove(string tmp, string dest)
        {
            if (File.Exists(dest)) File.Replace(tmp, dest, null, true);
            else File.Move(tmp, dest);
        }
    }
}
