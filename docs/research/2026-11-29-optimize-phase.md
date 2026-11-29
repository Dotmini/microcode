# Optimize Phase (Full System) — เบาและเร็วกว่า Zed โดยฟีเจอร์ไม่ลดลง

วันที่: 2026-11-29 · ขอบเขต: MicroCode macOS 2.5.43 (build 40) ทั้งระบบ — launch, idle, editor, agent transcript, console/notebook,
memory, binary, background services · เทียบกับ Zed (stable 1.30.2, ติดตั้งในเครื่องนี้เป็น Zed Preview 1.18)

วิธีทำ: วัดแอปที่รันจริงบนเครื่องนี้ (`top`, `footprint`, `vmmap`, `heap`, `sample`, `lsof`, `otool`) + audit โค้ดแบบ read-only 4 ด้าน
(startup/background, SwiftUI invalidation, editor/transcript, memory/binary) + research สถาปัตยกรรมและตัวเลขของ Zed จากแหล่งต้นทาง
ทุกข้อในเอกสารนี้อ้าง file:line ในรายงาน audit; ตัวเลข "คาดว่า" ยังต้องยืนยันด้วย benchmark ใน Phase 0

---

## 1. สรุป

1. **ตอนนี้ MicroCode หนักเพราะ "ของที่ไม่ได้ใช้" ไม่ใช่เพราะฟีเจอร์เยอะ** — แทบทุก port, process ลูก, timer และ framework เริ่มเองตอนเปิดแอป
   และไม่หยุดตอนซ่อนหน้าต่าง ทั้งที่ผู้ใช้ยังไม่ได้เปิดฟีเจอร์นั้นเลย → ทำ lazy ได้โดยไม่ตัดฟีเจอร์
2. **บั๊กใหญ่สุด: idle CPU ~105%** — `FileHandle.readabilityHandler` วนไม่หยุดหลัง EOF (1.5 ล้านครั้ง / 2 วินาที) ✅ แก้แล้ว 53 จุด
3. **แอปที่ติดตั้งเป็น Debug build (-Onone)** — binary 117 MB, `__text` 96 MB; Release = 20 MB (เล็กกว่า 4.8 เท่า) และ SwiftUI เร็วกว่า 2–5 เท่า
4. **AppState เป็นคอขวดของ UI** — 137 `@Published`, 147 view ผูกกับทั้งก้อน, root `NSHostingView.rootView` ถูก set ใหม่ทุก publish →
   console 1 บรรทัด / token 1 ก้อน / เฟรม Android mirror 1 เฟรม = ประเมินทั้งหน้าต่างใหม่; SwiftUI graph กิน ~70 MB
5. **Editor ทำงาน O(ขนาดไฟล์) หลายรอบต่อ 1 keystroke บน main thread** (copy string 2–3 รอบ, bracket scan ทั้งไฟล์, hash ทั้งไฟล์ใน LSP,
   ส่งทั้งไฟล์ไป LSP, rebuild line index, spawn `git diff`) และไฟล์ > 384 KB ถูกตัดเป็น plain text (ไม่มี highlight, LSP, เลขบรรทัด)
6. **Zed ไม่ได้ไร้จุดอ่อน** — ไฟล์ใหญ่ (29 MB ใช้ 1.83 GB, 145 MB ใช้ 13.5 GB), memory โตตามเวลา, agent/ACP leak หลาย GB, idle CPU regression
   บน Apple Silicon และ typing latency ไม่ได้ดีกว่า Sublime → เป็นจุดที่ MicroCode ชนะได้ชัดถ้าทำตามแผน

## 2. Baseline ที่วัดได้จริง (MicroCode ที่รันอยู่, uptime 3.5 วัน)

| ตัวชี้วัด | MicroCode ตอนนี้ | Zed (อ้างอิง) |
|---|---|---|
| Idle CPU | **~105%** (1 core เต็ม จาก EOF spin) | ไม่มีตัวเลขทางการ; มีรายงาน regression 15–260% |
| Physical footprint | 461 MB (peak 543 MB) — resident จริง 146 MB, 347 MB ถูก compress/swap | ~80 MiB ตอนเปิด, 220–840 MB เมื่อเปิดโปรเจกต์ (user reports) |
| Mach ports / threads | 925 / 13 | — |
| Port ที่เปิดค้าง | 5 (macLLM, MCP bridge, Phone Companion ×2, LLM gateway) + Rust backend | — |
| Process ลูกตอน idle | Dart MCP, node MCP, StudioMCP, Python kernels ×2, `zsh -l`, `mcp-server.py`, Rust backend | LSP เท่านั้น |
| Image ที่โหลดใน process | 1,286 (รวม CreateML, WebKit/JSC, CoreImage filters, OpenGL) | — |
| Binary / bundle | 117 MB (Debug) / 137 MB | DMG 88 MB, ติดตั้ง 404 MB (Preview) |
| Typing latency (sqlite3.c, 60 Hz) | ยังไม่วัด | median 28.6 ms, p95 38.2 ms (Peeknext; คู่แข่งวัด) |
| ไฟล์ 1M บรรทัด (29 MB) | เปิดได้แบบ plain text (ไม่มี highlight) | 1.83 GB, p95 typing 165 ms |

## 3. เป้าหมาย (ต้องชนะ Zed ที่วัดบนเครื่องเดียวกัน ด้วยวิธีเดียวกัน)

| ตัวชี้วัด | เป้า MicroCode |
|---|---|
| Idle CPU หลัง 30 s | ≤ 0.1% เฉลี่ย, ≤ 5 wakeups/s, ไม่วาดเฟรมตอน idle |
| Footprint หน้าต่างว่าง (ทั้ง process tree) | ≤ 100 MB |
| Footprint โปรเจกต์ขนาดกลาง ไม่มี LSP | ≤ 0.75× Zed |
| Warm launch → พิมพ์ได้ | ≤ 300 ms และเร็วกว่า Zed ≥ 20%; cold ≤ 700 ms |
| Typing latency sqlite3.c @60 Hz | median ≤ 20 ms, p95 ≤ 30 ms (@120 Hz median ≤ 12 ms) |
| Scroll | p99 frame ≤ 8.3 ms บน ProMotion, hitch < 1% |
| ไฟล์ 29 MB / 145 MB | ≤ 350 MB / ≤ 1.5 GB และยังพิมพ์ได้ (highlight แบบ viewport) |
| Soak 8 ชม. / เปิด-ปิด agent 50 รอบ | โต ≤ 5% / กลับมาภายใน ±10% |
| ขนาดแอป | ≤ 250 MB ติดตั้ง, DMG ≤ 80 MB (runtime/โมเดลดาวน์โหลดเมื่อใช้) |

### กฎเหล็ก "ห้ามแย่กว่าเดิม"
- ทุก PR ต้องผ่าน **perf budget** (ตัวเลขข้างบน) และ **feature checklist** เดิมทุกข้อ — ภาพอ้างอิง 74 หน้าจอใน
  `docs/windows-port/screenshots/` ใช้เป็นรายการตรวจ UI ได้
- ของที่เปลี่ยนเป็น lazy ต้อง **เริ่มทันทีเมื่อผู้ใช้ใช้ฟีเจอร์** และต้องมี saved flag สำหรับคนที่พึ่งพาแบบเปิดตลอด (เช่น macLLM, LLM gateway)
- ห้ามลบข้อมูลที่ผู้ใช้เห็น (ตอนนี้ IdleStateCompactor ตัด console/gitDiff ทิ้ง — ต้องเลิก)
- วัดก่อน-หลังทุกครั้งด้วย harness เดียวกัน (Phase 0) — ไม่เดา

## 4. ต้นเหตุ จัดกลุ่ม

| กลุ่ม | ต้นเหตุหลัก | ผลกระทบ |
|---|---|---|
| A. Build | ติดตั้ง Debug (-Onone); release ใช้ `-no-whole-module-optimization`; ไม่มี `-Osize`; ลิงก์ `-framework Virtualization` โดยไม่ใช้ | binary 117 MB, SwiftUI ช้า 2–5× |
| B. Idle spin & timers | EOF spin ✅; timer 2 s Phone, 1.5 s macLLM, 1.5 s hot-reload watcher, 6 s PNS heartbeat (สร้าง `URLSession` ใหม่ทุกรอบไม่ invalidate → น่าจะเป็นต้นเหตุ Mach ports 925), 120 s telemetry; ไม่มีตัวหยุดเมื่อซ่อนหน้าต่าง; ปิดหน้าต่างแค่ `orderOut` | CPU/พลังงาน/ports รั่ว |
| C. Eager startup | MCP servers ภายนอกถูก spawn เพื่อ probe ทุกครั้ง (fail cache อยู่ใน memory); `mcp-server.py` warm; macLLM (Metal + GPU benchmark + HTTP server); Phone Companion + Bonjour เปิดเป็นค่าเริ่มต้น; Rust backend; `zsh -l` ของ terminal ที่ยังไม่เปิด; catalog refresh 3 รอบ; `--version` ทุก runtime ทุกครั้ง; Keychain/loadChats/ACP 200 stat บน main | launch ช้า, memory ข้าม process หลายร้อย MB |
| D. Frameworks | CreateML (+MPS/Espresso/CoreML/Vision), WebKit/JSC (chat HTML block, dead `PDFGenerator`), CoreImage filters + OpenGL software renderer (QR ของ Phone Companion), SceneKit, Speech, AVKit โหลดตั้งแต่ dyld | dirty `__DATA`, launch time |
| E. SwiftUI invalidation | AppState 137 `@Published`; root rootView ถูก set ทุก publish; transcript `.equatable()` ใช้ไม่ได้เพราะ `@EnvironmentObject AppState`; console/Android frame/collab mouse/compactor publish ถี่ | CPU ตอนใช้งาน, graph ~70 MB |
| F. Editor | O(n) ต่อ keystroke ×6+ (ดูตาราง per-keystroke ในรายงาน); LSP ส่งทั้งไฟล์; gutter spawn `git diff`/`git blame`; lexer เดิน `Character` (grapheme) | latency ไฟล์ใหญ่, จำกัดที่ 384 KB |
| G. Transcript | cache key เป็นข้อความเต็ม → O(n²) memory ตอน stream; parse ทั้งข้อความทุก flush; root `AIAgentView` observe 15 stores; row ไม่ถูก recycle | chat ยาวช้า/กิน RAM |
| H. Console/notebook | `consoleOutput +=` ต่อ chunk + `Text(ทั้งก้อน)`; kernel stream buffer O(n²); notebook cell เป็น `VStack` ไม่ lazy | build/run log ทำ UI กระตุก |
| I. Memory hygiene | buffer ไม่มีขีดจำกัด 11 ตัว; compression คืนหน่วยความจำไม่ได้จริง (`bytesNoCopy` เต็มขนาด) และ republish `openFiles` ทุก 8 s / ทุกครั้งสลับแอป; idle pass decompress แท็บที่บีบแล้ว | memory โตตามเวลา |

## 5. แผนเป็น Phase

แต่ละข้อ = สิ่งที่เปลี่ยน · ผลที่คาด · ความเสี่ยง · ฟีเจอร์ยังอยู่ครบเพราะอะไร

### Phase 0 — เครื่องวัด (ต้องมาก่อนทุกอย่าง)
- Harness สคริปต์เดียว: launch→first frame→first key (os_signpost + external pixel probe), `footprint` ทั้ง process tree, idle CPU/wakeups
  (`powermetrics`), typing latency (Typometer-style), scroll hitch, เปิดไฟล์ 1M/5M บรรทัด, soak 8 ชม., agent 50 รอบ — รันกับ MicroCode และ Zed Preview
  บนเครื่องนี้ สลับ A B A B ≥ 10 รอบ
- ขยาย `PerfPublishRateMonitor` ให้วัด AgentService, CollaborationService, DeviceRuntimeService, ProjectManager, PreviewDock, LSPManager
- ทำ dev build ที่มี symbol (หา hot loop ได้ทันที) + perf budget ใน CI

### Phase 1 — Quick wins ความเสี่ยงต่ำ (คาดว่าได้ผลมากสุดต่อแรงที่ใช้)
1. ✅ EOF readabilityHandler 53 จุด (−1 core idle)
2. ✅ Traffic-light mouse monitor ติดตั้งเฉพาะตอนเปิด auto-hide (ไม่สร้าง Task ทุกครั้งที่ขยับเมาส์)
3. ✅ Release build (`./build_dev.sh --release`, `-O`): binary 117 → 43 MB, `__text` 96 → 30 MB, bundle 142 → 72 MB;
   เอา `-framework Virtualization` ออก (binary ไม่ได้ import symbol ใดจาก framework นี้เลย). WMO ยังปิดไว้ตามเหตุผลเดิมใน
   build script (กัน swap เต็มบนดิสก์ที่เหลือน้อย). ไฟล์ซ้ำใน bundle วัดจริงแค่ 0.55 MB และทั้งสองชุดถูกใช้ (CLI อ่าน `bin/`,
   FFI อ่าน `lib/`) → คงไว้
4. ✅ PNS: `URLSession` ตัวเดียวต่อ process; GUI poll daemon เฉพาะเมื่อ daemon เคย online / มี LaunchAgent / มี PID file /
   เปิด dashboard อยู่; homeostasis metrics publish เฉพาะเมื่อค่าเปลี่ยน
5. ✅ วัด idle ด้วย `sample` 10 s: งานที่ตื่นจริงมีแค่ macLLM telemetry (1.5 s) กับ Phone push monitor (2 s).
   macLLM telemetry → เดินเฉพาะตอนการ์ด macLLM แสดงอยู่ + publish เฉพาะเมื่อ stats เปลี่ยน. Phone monitor คงไว้
   (ต้องส่ง push ตอนผู้ใช้ไม่อยู่หน้าจอ — ปิดไปคือฟีเจอร์แย่ลง); ย้ายเป็น event-driven ใน Phase 2
6. ✅ IdleStateCompactor: full pass หนึ่งครั้งหลังเปิดแอป 3.2 s (คงไว้ — build ที่ถอดออกวัด footprint 1–5 นาทีแรกได้ 128–144 MB; คืนค่าแล้วเหลือ 60–65 MB),
   จากนั้นเฉพาะหลัง idle 180 s หรือ memory pressure (เดิม 8 s + ทุกครั้งสลับแอป — ทิ้ง cache ที่ผู้ใช้ต้องใช้ทันที);
   เลิกตัด console/gitDiff; เขียน `openFiles` ครั้งเดียวและเฉพาะเมื่อมีแท็บเปลี่ยน; `decompressActiveFile` ไม่ publish ถ้าไม่ได้บีบอัด;
   LZFSE เก็บเฉพาะเมื่อเล็กลง ≥ 10% และ copy ขนาดพอดี (เดิม `bytesNoCopy` ถือ buffer เท่าต้นฉบับ); decompress รอบเดียวด้วยความยาวจริง
7. ✅ QR ทั้ง 4 จุดใช้ `QRCodeRenderer` (CIContext ตัวเดียว, Metal, สร้างเมื่อวาด QR ครั้งแรก, cache ตามข้อความ);
   Phone / LLM gateway สร้าง QR เฉพาะตอนหน้าที่แสดง QR เปิดอยู่. หมายเหตุ: OpenGL ยังถูกโหลดตอน dyld เพราะ SceneKit
   (ลิงก์ตรง) depend on OpenGL — เอาออกได้เมื่อแยก SceneKit เป็น bundle โหลดเมื่อใช้ (Phase 2)
8. ✅ ลบ `PDFGenerator` และ `WebEngine.warmUp()` (ไม่มีผู้เรียก)

### Phase 2 — Lazy ทุกอย่างที่ผู้ใช้ยังไม่ได้ใช้

ทำแล้ว (รอบที่ 1):
- ✅ **rpath ของเครื่อง build**: binary มี `LC_RPATH` ชี้ Xcode toolchain บนดิสก์ USB ก่อน `Contents/Frameworks` → dyld ไปค้นบนดิสก์นั้น
  ทุกครั้งที่เปิด (ดิสก์หลับ = รอปลุก, เครื่องผู้ใช้ไม่มี path นี้). `build_dev.sh` ลบ rpath ที่ไม่ใช่ `/usr/lib/swift`/`@loader_path`/`@executable_path` ออก
- ✅ **macLLM**: port ยังเปิดเหมือนเดิม (ฟีเจอร์ที่ค้นหา macLLM ผ่าน port ยังเจอ) แต่ Metal device + shader compile + GPU benchmark
  ไม่ทำตอนเปิดแอปอีกต่อไป → ทำเมื่อ inference/benchmark ครั้งแรก หรือเปิดการ์ด macLLM (รัน background); KV buffer 16 MB จองเมื่อมี sequence แรก;
  stats อ่านชื่อชิปจาก `sysctl` โดยไม่แตะ Metal. วัด: โหลด kernel แล้ว IOAccelerator +33 MB, footprint 60 → 93 MB = ต้นทุนที่ทุกคนเคยจ่ายตอนเปิดแอป
- ✅ **Phone Companion**: เปิดค่าเริ่มต้น แต่ listener + Bonjour เริ่มตอนเปิดแอปเฉพาะเมื่อผู้ใช้เคยใช้ (เคยเปลี่ยนค่าใดๆ ของฟีเจอร์,
  อนุมัติเครื่อง หรือเคยมีอุปกรณ์ต่อ); คนที่ยังไม่เคยใช้ เปิดหน้า Mobile Connect = เริ่มทันที
- ✅ **External MCP**: probe ที่ล้มเหลวถูกจำข้ามการเปิดแอป 24 ชม. (key = hash ของ config) — แก้ config = ลองใหม่ทันที; restart/connect ลองใหม่ได้เสมอ

ตัดสินใจไม่ทำ (ฟีเจอร์จะแย่ลง):
- `mcp-server.py` warm ใน `setWorkspace` (15 MB, CPU 0%): turn แรกไม่รอ Python boot → ถ้าเลิก warm, turn แรกจะไม่มี MCP tools
- 9router gateway (127.0.0.1:20128): provider ในแอปและเครื่องมือภายนอกเรียก port ตรง ไม่มีจุดให้รอ start → ความเสี่ยงสูง ได้แค่ 1 listener
- MCP bridge 18888: เป็นจุดเชื่อมของ client ภายนอก ต้องเปิดตลอด
- Terminal PTY / Rust backend: วัดแล้วไม่ได้เริ่มตอนเปิดแอปใน build นี้

เหลือ (รอบที่ 2):
- Catalog refresh รวมเป็น 1 in-flight + TTL; runtime detection cache ลงดิสก์ (mtime)
- Launch I/O ออกจาก main (Keychain, `loadChats`, ACP stat) — ต้อง profile launch ก่อน
- Framework แยกเป็น bundle โหลดเมื่อใช้: SceneKit (→ เอา OpenGL ออก), CreateML/Charts, Speech, AVKit, ScreenCaptureKit, WebKit users

ผล A/B (สคริปต์เดียวกัน, รันต่อกัน, ไม่ได้ใช้งาน, วัดทุกช่วงถึง 5 นาที):

| | Phase 1 | Phase 2 รอบ 1 |
|---|---|---|
| Footprint 30 s → 300 s | 89 → 86 MB (peak 118) | 60 → 59 MB (peak 90) |
| Malloc Small (dirty) | 48 MB | 42 MB |
| IOAccelerator | 1.4 MB | 80 KB |
| Idle CPU | 0.0–1.1% | 0.1–0.6% (ครั้งเดียว 2.2% ที่ ~165 s) |
| เปิดแอป → หน้าต่างแรก (ครั้งแรกหลังติดตั้ง) | 4.9–5.2 s | 2.6 s |
| เปิดแอป → หน้าต่างแรก (warm) | 1.1 s, 0.58 s | 0.63 s, 0.52 s |

หมายเหตุ: footprint ขึ้นกับสถานะ workspace/หน้าต่าง — มีครั้งหนึ่งที่ Phase 2 ขึ้นไป 123 MB หลังนาทีที่ 3 แต่ A/B ภายใต้เงื่อนไขเดียวกันไม่เกิดซ้ำ;
Phase 0 harness ต้องคุมสถานะนี้ให้เหมือนกันทุกรอบ

### Phase 3 — UI invalidation
- `NativeSidebarSplitContainer.updateNSView` set `rootView` เฉพาะเมื่อ input เปลี่ยน
- `AppCommands`/scene ไม่ observe AppState ทั้งก้อน
- แยก store: Console (ring buffer + NSTextView append), Completion, EditorDocuments, Git, Appearance, Presentation — คง computed facade เดิมไว้
- Android mirror frame → CALayer ตรง; collab presence throttle ก่อน publish
- Transcript: เอา AppState ออกจาก row/markdown view (ส่ง appearance เป็นค่า) → `.equatable()` ใช้ได้จริง; เทียบ `version` แทนข้อความเต็ม
- แยก composer ออกจาก `AIAgentView` root
- `Process.waitUntilExit` บน main ~12 จุด → async

### Phase 4 — Editor engine
- Document model เดียว (NSTextStorage + version + delta stream) แทนการ copy `.string` ทุก keystroke
- LSP incremental `didChange` + version แทน hash, ออกจาก `@MainActor`, แก้ cache ไม่มีขีดจำกัด
- Bracket depth / document symbols / line offsets แบบ incremental ใน `CompactLine` (ใช้ร่วมกับ gutter)
- Semantic tokens แบบ range/viewport
- Gutter: diff ในหน่วยความจำกับ HEAD blob (แสดง unsaved ได้ถูกต้องขึ้น) แทน spawn `git diff`
- Lexer fast path (UTF-16/bytes, ไม่ allocate `text` ต่อ token) — คาด 3–10×
- ยกเลิก cutoff 384 KB เมื่อทุกข้อบนเสร็จ → ไฟล์ใหญ่ยังมี highlight (viewport), LSP, เลขบรรทัด = **ดีกว่าเดิม**

### Phase 5 — Transcript, console, notebook
- Streaming: parse เฉพาะ tail, cache key เป็น (hash, length) + LRU ตามไบต์
- Transcript virtualized (row recycle, cache ความสูง, page out ประวัติเก่า)
- Kernel stream buffer append-only + cap; notebook cell list lazy; output view cache flag ต่อ version

### Phase 6 — ไฟล์ใหญ่ระดับที่ Zed ล้ม
- Rope + tree-sitter ใน `microcode_core` (Rust, ผ่าน UniFFI) ป้อน view เฉพาะ viewport — เป้า 145 MB ≤ 1.5 GB และยังพิมพ์ได้
- ตัดสินใจหลัง Phase 4 ด้วยตัวเลขจริง (ถ้า Phase 4 ผ่านเป้า 29 MB แล้ว Phase 6 ทำเฉพาะช่วงไฟล์ยักษ์)

### Phase 7 — Benchmark เทียบ Zed และเผยแพร่
- รัน protocol เต็มชุด (A plain / B +LSP เดียวกัน / C +agent) ทั้ง 60 Hz และ 120 Hz, รายงาน median/p95/p99 + raw data

## 6. ทำแล้วในรอบนี้

| อะไร | ไฟล์ | สถานะ |
|---|---|---|
| ปุ่มหน้าต่าง 3 ปุ่มแสดงตลอด (auto-hide เป็น opt-in, key ใหม่ `.v2` เพื่อรีเซ็ตค่าเดิม) | `MicroCodeApp.swift` | ติดตั้งแล้ว |
| EOF readabilityHandler 53 จุดใน 26 ไฟล์ | หลายไฟล์ | ติดตั้งแล้ว: idle CPU 104–124% → 0.1–0.4% |
| Mouse monitor เฉพาะตอน auto-hide | `MicroCodeApp.swift` | ติดตั้งแล้ว |
| Phase 1 ข้อ 3–8 (Release, PNS, macLLM telemetry, compactor, QR, dead code) | ดู Phase 1 | ติดตั้งแล้ว (ผลด้านล่าง) |

ผลหลัง Phase 1 (เครื่องเดียวกัน, workspace เดียวกัน, ไม่ได้ใช้งาน; Debug = build ที่มี EOF fix อย่างเดียว):

| ตัวชี้วัด | ก่อนเริ่ม (Debug เดิม) | Debug + EOF fix | Release + Phase 1 |
|---|---|---|---|
| Idle CPU | 104–124% | 0.0–0.8% | 0.0–0.3% (มีช่วงสั้น ~25 s ที่ 2–4% ราวนาทีที่ 3) |
| งานของ MicroCode ใน `sample` 10 s ตอน idle | EOF spin | macLLM telemetry + Phone monitor | ไม่มี (main thread รอ event อย่างเดียว) |
| Footprint | 460 MB (uptime 3.5 วัน) | 83 MB @1.5 นาที, 73 MB @7 ชม. | 60–65 MB @15 s–4.5 นาที (peak 91 MB) |
| Malloc Small (dirty) | — | — | 43 MB |
| Process ลูก | 7 | 2 | 1 |
| Binary / bundle | 117 / 142 MB | 117 / 142 MB | 43 / 72 MB |
| เปิดแอป → หน้าต่างแรก | — | — | 4.9–5.2 s (ครั้งแรกหลังติดตั้ง; ยังไม่ได้วัด warm/A-B) |
| Port ที่เปิดค้าง | 5 | 5 | 5 (Phase 2) |

## 7. ความเสี่ยง / สิ่งที่ยังไม่ยืนยัน
- ต้นเหตุ Mach ports 925 (PNS URLSession) และต้นทุน Metal ของ macLLM มาจากการอ่านโค้ด — ยืนยันด้วย `lsmp`/Instruments ใน Phase 0
- Release WMO อาจเผย race ที่ซ่อนอยู่ภายใต้ `-strict-concurrency=minimal` → smoke test 45 s + เทสต์ทั้งหมดก่อนติดตั้ง
- การแยก AppState เป็นงานใหญ่ → ทำทีละ cluster คง API เดิมผ่าน computed property
- ตัวเลขของ Zed ส่วนใหญ่เป็น claim หรือคู่แข่งวัด → เป้าสุดท้ายต้องมาจากการวัด Zed บนเครื่องนี้เอง
