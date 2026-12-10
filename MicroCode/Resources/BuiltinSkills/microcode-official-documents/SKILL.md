---
name: microcode-official-documents
description: Standards, templates, and formatting rules for generating official Thai Government documents (แบบรัฐ: บันทึกข้อความ, หนังสือภายนอก, ประกาศ/คำสั่ง, รายงานราชการ ตามระเบียบสำนักนายกรัฐมนตรี ว่าด้วยงานสารบรรณ) and Private Corporate documents (เอกชน: รายงานผู้บริหาร, บันทึกภายใน/SOP, หนังสือธุรกิจ/Proposal, ใบเสนอราคา/ใบแจ้งหนี้) as publication-grade A4 PDF (`export_pdf`) and Microsoft Word DOCX (`export_docx`). Use whenever creating, drafting, or exporting any formal Thai or English document.
license: MIT
metadata:
  owner: MicroCode
  sources: "ระเบียบสำนักนายกรัฐมนตรี ว่าด้วยงานสารบรรณ พ.ศ. 2526 และที่แก้ไขเพิ่มเติม; Corporate Document Typography Standards"
---

# Official Documents — Thai Government (แบบรัฐ) & Private Corporate (เอกชน)

Always generate official documents using MicroCode's native tools:
- `export_pdf` — Publication-grade ISO A4 vector PDF (CoreGraphics vector tables, zero overlapping columns, automatic repeating headers across pages, TH Sarabun New 16pt for Thai government, tabular numerals).
- `export_docx` — Native OOXML Microsoft Word `.docx` (exact A4 page & margin twips, `TH Sarabun New` 16pt with `w:szCs="32"` for Thai Complex Script, real Word bordered tables, opens cleanly in Word/Pages/Google Docs).

Never install external Python/LaTeX/Pandoc packages to build standard PDF or DOCX deliverables when `export_pdf` and `export_docx` cover the requirement.

## 1. Thai Government Templates (`แบบรัฐ` — งานสารบรรณ)

All Thai government templates automatically enforce:
- ISO A4 with Saraban margins: Left 3.0 cm, Right 2.0 cm, Top 2.5 cm, Bottom 2.0 cm.
- `TH Sarabun New` at 16 pt (with clean fallback if uninstalled).
- Centered top page numbers on pages 2+ (`- ๒ -` when `thai_numerals: true`, `- 2 -` otherwise).
- 2.5 cm first-line paragraph indent on standard body paragraphs (`thai_gov_memo`, `thai_gov_external`).
- Optional `thai_numerals: true` to convert Arabic digits to Thai digits (`๐-๙`) across headings, dates, tables, and body text.

Choose the exact template:
- `template: "thai_gov_memo"` — **บันทึกข้อความ (Internal Government Memo)**
  - Required params: `organization` (ส่วนราชการ), `document_number` (ที่), `document_date` (วันที่), `title` (เรื่อง), `recipient` (เรียน), `signatory_name`, `signatory_title`.
  - Optional: `org_contact` (โทร.), `reference` (อ้างถึง), `attachments` (สิ่งที่ส่งมาด้วย), `classification` (เช่น `ด่วนที่สุด`, `ลับ`).
  - Body structure (3 paragraphs per Saraban): 1) เหตุผล/ความเป็นมา → 2) ข้อเท็จจริง/รายละเอียด/ตารางประกอบ → 3) ข้อเสนอเพื่อพิจารณา (`จึงเรียนมาเพื่อโปรดพิจารณาอนุมัติ`).
- `template: "thai_gov_external"` — **หนังสือภายนอก (External Official Letter)**
  - Required params: `document_number` (ที่), `organization` (ส่วนราชการเจ้าของเรื่อง), `org_address` (ที่ตั้ง), `document_date`, `title` (เรื่อง), `recipient` (เรียน), `signatory_name`, `signatory_title`, `org_contact` (โทร./อีเมล ท้ายหน้า).
  - Closing defaults to `ขอแสดงความนับถือ`.
- `template: "thai_gov_announcement"` — **ประกาศ / คำสั่งราชการ**
  - Params: `organization` (เช่น `ประกาศกรม...` หรือ `คำสั่งสำนักงาน...`), `document_number`, `title` (เรื่อง), `document_date`, `signatory_name`, `signatory_title`.
  - Use numbered clauses (`ข้อ ๑`, `ข้อ ๒` หรือ `1.`, `2.`) in the Markdown body.
- `template: "thai_gov_report"` — **รายงานราชการ / รายงานผลการตรวจสอบหน่วยงานรัฐ**
  - Formal Thai government report header, double divider rule, vector tables, signature block.

## 2. Private Corporate Templates (`เอกชน` — องค์กรธุรกิจ)

All private corporate templates use Zero-AI-Slop institutional design: formal navy (`#1E3A5F`, customizable via `accent_color`), crisp vector borders, tabular numbers, localized Thai/English footers (`หน้า 1 จาก 5` / `Page 1 of 5`), and zero emojis or decorative gradients.

Choose the exact template:
- `template: "corporate_report"` — **รายงานผู้บริหาร / รายงานวิเคราะห์ / Technical Spec**
  - Supports executive KPI card strip using fenced `:::kpi` block:
    ```markdown
    :::kpi
    MTTR เฉลี่ย | 57.0 นาที | เป้า P1 ≤ 45 นาที
    SLA Uptime | 99.926% | เป้าหมาย 99.95%
    งบใช้จริง | 13.52 ล้านบาท | 98.69% ของแผน
    :::
    ```
  - Always use right-aligned Markdown columns (`---:`) for numbers, percentages, and currency.
- `template: "corporate_memo"` — **บันทึกภายในองค์กร / Policy / SOP**
  - Boxed TO / FROM / DATE / REF / SUBJECT header (`recipient`, `sender`, `document_date`, `document_number`, `title`).
- `template: "corporate_letter"` — **หนังสือธุรกิจ / ข้อเสนอโครงการ (Proposal) / หนังสือสัญญา**
  - Letterhead (`organization`, `org_address`, `tax_id`, `org_contact`), Ref/Date, Subject/Attention, optional dual signature block (`signatory_name`/`signatory_title` + `countersign_name`/`countersign_title`).
- `template: "corporate_invoice"` — **ใบเสนอราคา (Quotation) / ใบแจ้งหนี้ (Invoice) / ใบกำกับภาษี / ใบเสร็จ**
  - Company letterhead left + bold document type & metadata right (`title: "ใบเสนอราคา"`, `subtitle: "QUOTATION"`, `document_number`, `document_date`, `reference: "ยืนราคา 30 วัน"`), Bill-To customer box (`recipient`, `recipient_address`), itemized Markdown table, and structured totals box using fenced `:::totals`:
    ```markdown
    :::totals
    รวมเป็นเงิน (Subtotal) | 120,000.00
    ส่วนลด (Discount) | 0.00
    ภาษีมูลค่าเพิ่ม 7% (VAT) | 8,400.00
    **ยอดรวมสุทธิ (Grand Total)** | **128,400.00 บาท**
    WORDS: ตัวอักษร: (หนึ่งแสนสองหมื่นแปดพันสี่ร้อยบาทถ้วน)
    :::
    ```
  - Include payment terms / bank details and dual signature block (`signatory_*` + `countersign_*`).

## 3. Quality & Verification Rules
1. Compute all financial totals, VAT 7%, averages, and percentages programmatically or verify every single calculation — never invent numbers.
2. When writing formal documents in Thai, do not insert decorative emojis or casual particles (`ครับ`/`ค่ะ`) inside the document body.
3. For Thai government letters/memos, use proper official terminology (`เรียน`, `อ้างถึง`, `สิ่งที่ส่งมาด้วย`, `จึงเรียนมาเพื่อโปรดพิจารณา`, `ขอแสดงความนับถือ`).
4. Do not duplicate header fields (like `บันทึกข้อความ`, `ส่วนราชการ`, `ที่`, `วันที่`, `เรื่อง`, `เรียน`) inside the Markdown body when they are already passed via tool parameters — pass them in parameters and put the clean document body in `markdown`.
