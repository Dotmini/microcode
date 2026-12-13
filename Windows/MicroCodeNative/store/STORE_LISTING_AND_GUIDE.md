# คู่มือการนำ MicroCode Windows Native ลง Microsoft Store (MSIX)

> **ข้อดีของแพ็กเกจ MSIX บน Microsoft Store:**
> - **ไม่ต้องซื้อ EV Code Signing Certificate** (ประหยัด \$300–\$500/ปี) — เมื่ออัปโหลดไฟล์ `Dotmini_MicroCode_Windows_x64.msix` ขึ้น Microsoft Partner Center **Microsoft จะเซ็นด้วย Store EV Certificate ให้ฟรี** พร้อมปลอด Windows SmartScreen 100%
> - **Auto-update อัตโนมัติผ่าน Microsoft Store** (ตัวแอปตรวจจับ `Updater.IsStorePackaged` อัตโนมัติและปิดตัวดาวน์โหลด `.exe` ตาม Policy 10.2.7)
> - **ลงทะเบียน `microcode://`, `codetuner://`, ไฟล์ `.mic` และคำสั่ง CLI `microcode` ผ่าน `AppxManifest.xml` แบบ Native**

---

## ขั้นตอนที่ 1: เปิดบัญชีและจองชื่อแอปบน Microsoft Partner Center (ทำครั้งเดียว)

1. ไปที่ [https://partner.microsoft.com/dashboard/windows](https://partner.microsoft.com/dashboard/windows)
2. สมัคร **Microsoft Store Developer Account** (แบบ **Company** ในนาม `Dotmini Company Limited` หรือแบบ Individual — ฟรี / ค่าธรรมเนียมครั้งเดียวตามประเภทบัญชี)
3. กด **Apps and games → + New product → MSIX or PWA app**
4. จองชื่อแอป: **`MicroCode`** (หรือ `MicroCode IDE` หากชื่อซ้ำ)
5. เข้าเมนู **Product management → Product Identity** แล้วจดค่า 2 ตัวนี้ไว้ให้ตรงตัวอักษรทุกตัว:
   - **`Package/Identity/Name`** (เช่น `DotminiCompanyLimited.MicroCode` หรือ `12345Dotmini.MicroCode`)
   - **`Package/Identity/Publisher`** (เช่น `CN=XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX`)
   - **`Store ID / Product ID`** (เช่น `9NXXXXXXXXXX` — ใช้ตอนเปิด auto-publish ผ่าน GitHub Actions)

---

## ขั้นตอนที่ 2: ใส่ค่า Product Identity ใน GitHub Repository (ทำครั้งเดียว)

ไปที่ GitHub Repo `Dotmini/microcode` → **Settings → Secrets and variables → Actions**:

### แท็บ Variables (จำเป็นสำหรับให้ MSIX ตรงกับ Partner Center):
| Variable Name | ค่าที่ใส่ (จาก Partner Center → Product Identity) |
|:---|:---|
| `MS_STORE_PACKAGE_NAME` | ค่า `Package/Identity/Name` |
| `MS_STORE_PUBLISHER` | ค่า `Package/Identity/Publisher` (`CN=...`) |

### แท็บ Secrets (ทางเลือก — สำหรับกดปุ่ม 1-Click Auto-Publish จาก GitHub Actions):
หากต้องการให้ GitHub Actions ส่งไฟล์ขึ้น Microsoft Store อัตโนมัติโดยไม่ต้องอัปมือผ่านเบราว์เซอร์ ให้สร้าง Azure AD App Registration ที่เชื่อมต่อกับ Partner Center (User Management → Azure AD applications → Role: Manager) แล้วเพิ่ม 5 Secrets นี้:
- `MS_STORE_TENANT_ID`
- `MS_STORE_CLIENT_ID`
- `MS_STORE_CLIENT_SECRET`
- `MS_STORE_SELLER_ID`
- `MS_STORE_PRODUCT_ID`

---

## ขั้นตอนที่ 3: สร้างไฟล์ `.msix` พร้อมส่ง Microsoft Store

คุณได้ไฟล์ **`Dotmini_MicroCode_Windows_x64.msix`** อัตโนมัติได้ 2 ทาง:
1. **อัตโนมัติทุกครั้งที่ Push / ออก Tag Release** (`CI/CD` workflow): ดาวน์โหลดได้จาก GitHub Actions Artifact **`windows-x64`** หรือหน้า GitHub Releases
2. **กดสั่งรันตรงจากแท็บ Actions → `🪟 Publish Microsoft Store (MSIX)` → Run workflow**:
   - ใส่ Version (เช่น `2.5.52`)
   - หากตั้ง Secrets ครบแล้ว และติ๊ก `publish_to_store = true` → ระบบจะสร้าง `.msix` และอัปโหลดเข้า Partner Center ให้อัตโนมัติทันที!
   - หากยังไม่ตั้ง Secrets → ระบบจะสร้างไฟล์ `.msix` (ที่ใส่ `PackageName` + `Publisher` ตรงเป๊ะแล้ว) ให้ดาวน์โหลดไปลากวางในหน้า Partner Center ได้เลย

---

## ขั้นตอนที่ 4: ข้อมูลกรอกหน้า Store Listing (คัดลอกวางได้เลย)

### ข้อมูลทั่วไป (Properties)
- **Category**: Developer tools → Utilities & tools (หรือ Development)
- **Privacy Policy URL**: `https://microcode.dotmini.net/policy.html`
- **Website**: `https://microcode.dotmini.net`
- **Support Contact**: `https://github.com/Dotmini/microcode/issues`
- **Age Rating (IARC)**: All Ages / 3+ (Developer Tool — ไม่มีความรุนแรง/การพนัน)

### Notes for Certification (สำคัญมาก — Microsoft Reviewer ต้องอ่านตอนตรวจ `runFullTrust`)
คัดลอกข้อความนี้วางลงช่อง **Notes for certification** ใน Partner Center:
```text
MicroCode is a native desktop IDE and software development workstation (similar to Visual Studio Code).
It declares the `runFullTrust` capability because developers use it to:
1. Open, edit, and save local source code workspaces selected by the user.
2. Run local developer toolchains (Git, Python, Node.js, Rust, .NET, compilers, and language servers) inside an integrated ConPTY terminal and Notebook Cell kernel.
3. Connect to localhost development preview servers and optional MCP/ACP developer tools.

No privileged administrator elevation (`asInvoker`) is requested.
In-app self-update is automatically disabled when running under MSIX/Store package identity (Policy 10.2.7); updates are managed solely by Microsoft Store.

Users can test the core IDE, Editor, Terminal, Git, and local Notebook features without signing in. Optional cloud sign-in (Dotmini ID / Google OAuth) uses the system default browser with a localhost loopback callback.
```

### คำอธิบายภาษาอังกฤษ (Store Listing — `en-US`)
- **Short Description**:
  > Native Windows AI IDE & Developer Workstation — blazing-fast WPF + Rust core, autonomous coding agent, interactive notebooks, Git, LSP, and live preview.
- **Description**:
  > MicroCode is a native, high-performance AI IDE and developer workstation engineered with .NET 8 ReadyToRun + a Rust native indexing engine (`microcode_core.dll`).
  >
  > Key Features:
  > • Native Speed & Low Memory: Hardware-accelerated WPF interface paired with a Rust core for instant workspace search, syntax highlighting, and code indexing.
  > • Autonomous AI Coding Agent: Plan, edit, diff, verify, and run builds across your codebase with full tool approval controls, Scope Lock, and checkpoint revert.
  > • Multi-Provider AI & MCP/ACP Support: Connect Dotmini Cloud, Direct API Keys (Claude, GPT, Gemini, DeepSeek, GLM, Qwen), Local LLMs (Ollama / LM Studio), or external ACP coding agents.
  > • Interactive Cell Mode Notebooks (`.mic`): Run Python and multi-language cells with live outputs, charts, and an integrated Notebook AI Agent.
  > • Integrated ConPTY Terminal, Git Diff & Branching, Language Server Protocol (LSP), API Studio, and Live Web/Device Preview.
  >
  > Built by Dotmini Company Limited.

### คำอธิบายภาษาไทย (Store Listing — `th-TH`)
- **Short Description**:
  > Native AI IDE สำหรับ Windows — เร็วแรงด้วย .NET 8 + Rust Core พร้อม AI Agent อัตโนมัติ, Cell Mode Notebook, Terminal, Git และ Live Preview
- **Description**:
  > MicroCode คือ Native AI IDE และ Developer Workstation สำหรับนักพัฒนาบน Windows ออกแบบด้วย .NET 8 ReadyToRun ผสานแกนประมวลผลภาษา Rust (`microcode_core.dll`) เพื่อความลื่นไหลและกินแรมต่ำ
  >
  > ฟีเจอร์หลัก:
  > • ความเร็วระดับ Native: ค้นหาโค้ดและทำดัชนีโปรเจกต์ขนาดใหญ่ได้ทันทีด้วยแกน Rust
  > • AI Coding Agent อัตโนมัติ: วางแผน แก้โค้ด แสดง Diff รันคำสั่งทดสอบ และย้อนกลับ checkpoint ได้ทุกขั้นตอน พร้อมระบบอนุมัติคำสั่งปลอดภัย
  > • รองรับหลายผู้ให้บริการ AI & MCP/ACP: เชื่อมต่อ Dotmini Cloud, API Key ส่วนตัว, Local LLM (Ollama / LM Studio) หรือ ACP Agent ได้ครบ
  > • Interactive Notebook (`.mic`): เขียนและรัน Python / Data Science Cell พร้อมกราฟและ Notebook Agent
  > • ครบจบในตัวเดียว: ConPTY Terminal, Git UI, LSP Diagnostics, API Studio และ Live Preview

### ภาพหน้าจอที่แนะนำ (Screenshots — ขั้นต่ำ 1 รูป, แนะนำ 4 รูป ขนาด 1920×1080 PNG)
1. หน้าจอหลัก Agent Mode + Editor + Live Preview
2. หน้าจอ Code Editor + Diff Review + Terminal
3. หน้าจอ Interactive Notebook (Cell Mode)
4. หน้าจอ Settings → AI & Agent / Dotmini Cloud

---

## โบนัส: ช่องทาง WinGet (`winget install Dotmini.MicroCode`)
หากต้องการให้ผู้ใช้ Windows ติดตั้งผ่านคำสั่ง `winget install Dotmini.MicroCode` ได้ด้วย (ฟรี 100% ผ่าน Microsoft Community Repository):
- เมื่อออก GitHub Release ใหม่ (`v2.5.52`) สามารถรัน `wingetcreate update Dotmini.MicroCode --urls https://github.com/Dotmini/microcode/releases/download/v2.5.52/Dotmini_MicroCode_Windows_x64_Setup.exe --version 2.5.52 --submit` เพื่อเปิด PR เข้า `microsoft/winget-pkgs` ได้ทันที
