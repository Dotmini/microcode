@echo off
rem Builds out-dev\MicroCode.exe, compiles each test program against it and runs its checks (no SDK needed).
rem   PreviewTests        File Preview, Markdown links, PDF, LaTeX
rem   AgentPlatformTests  Consensus Engine + PNS 24/7 (sandbox, real git worktrees, the pnsd daemon)
rem   NotebookTests       Cell Mode: @param, DAG, .ipynb/.py/.mcnb/.mic (LZFSE), warm Python kernel, polyglot cells, cell_* agent tools
rem   McpTests            MCP client: config discovery + trust, stdio (Python) and Streamable HTTP servers, mcp_orchestrator, agent loop
rem   HarnessTests        agent harness: multi-platform rules, hooks + workspace trust, patch / git / web_fetch / find_symbol tools
rem   StudioTests         API Studio (cURL, environments, route scan, .env, real loopback requests) + first-launch onboarding
rem   CollabTests         Team Collaboration: a real host + peer on loopback (join, merge, realtime CRUD, presence, chat, portal, relay)
rem   PhoneCompanionTests Mobile Connect 2.0 (QR encoder, PIN/approval auth, HTTP routes, CloudAI sync, Dotmini Cloud LocalBridge)
rem   CollabOTTests       ot1 real-time OT protocol (UTF-16 transforms, fuzz convergence, WebSocket + HTTP relay, deep-links)
rem   StudioModesTests    Science, RemoteX/SSH, Scenario, Embedded/Serial, OpenVSX, Database/SQLite, Container, CI/CD, CloudGPU
rem   ClaimCheckTests     P1 claim-vs-evidence check on the final answer (mirror of the macOS AgentClaimCheck)
rem   HarnessParityTests  ConPTY + ANSI stripper, LSP JSON-RPC stdio, SubAgentHarness, ACP, Memory, RepoMap, ARX, Evidence, ComputerUse
rem   ReleaseTests        version stamping, update feed + SHA-256 checksums, crash reports with redaction, UI Automation names
rem   SubscriptionTests   Web Subscription (Code Assist, Codex, Claude OAuth), Enterprise gateway, live model lists, Credential Manager
rem   AgentLoopTests      agent loop parity: retry/Retry-After, failover, continuation, compaction, stall guard, plan-mode gate, parallel tools, turn_context
rem   TranscriptTests     Inline Edit patch engine (Ctrl+K), diff hunks, stream throttle, autoscroll, concurrent chats, PROBLEMS / ANALYSIS
rem   AcpTests            ACP host (JSON-RPC sessions, fs/terminal, permissions, cancel), --acp-server, sub-agent depth/concurrency/swarm
rem   ShellTests          keymap file, Runtime Manager versions, New File rules, commit quoting, SubAgent Monitor adapter, model discovery
setlocal
set FW=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319
set WPF=%FW%\WPF
set ROOT=%~dp0..
call "%ROOT%\build.cmd" out-dev >nul
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
set REFS=/r:"%ROOT%\out-dev\MicroCode.exe" /r:"%WPF%\PresentationFramework.dll" /r:"%WPF%\PresentationCore.dll" /r:"%WPF%\WindowsBase.dll" /r:"%FW%\System.Xaml.dll" /r:System.dll /r:System.Core.dll /r:System.Net.Http.dll /r:System.Web.Extensions.dll /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll
set FAILED=0
call :suite V2550ParityTests
if errorlevel 1 set FAILED=1
call :suite PreviewTests
if errorlevel 1 set FAILED=1
call :suite AgentPlatformTests
if errorlevel 1 set FAILED=1
call :suite NotebookTests
if errorlevel 1 set FAILED=1
call :suite StudioTests
if errorlevel 1 set FAILED=1
call :suite HarnessTests
if errorlevel 1 set FAILED=1
call :suite McpTests
if errorlevel 1 set FAILED=1
call :suite CollabTests
if errorlevel 1 set FAILED=1
call :suite PhoneCompanionTests
if errorlevel 1 set FAILED=1
call :suite CollabOTTests
if errorlevel 1 set FAILED=1
call :suite StudioModesTests
if errorlevel 1 set FAILED=1
call :suite HarnessParityTests
if errorlevel 1 set FAILED=1
call :suite ClaimCheckTests
if errorlevel 1 set FAILED=1
call :suite ReleaseTests
if errorlevel 1 set FAILED=1
call :suite SubscriptionTests
if errorlevel 1 set FAILED=1
call :suite AgentLoopTests
if errorlevel 1 set FAILED=1
call :suite TranscriptTests
if errorlevel 1 set FAILED=1
call :suite AcpTests
if errorlevel 1 set FAILED=1
call :suite ShellTests
if errorlevel 1 set FAILED=1
exit /b %FAILED%

rem compile tests\<name>.cs against out-dev\MicroCode.exe and run it; errorlevel 1 when it fails to build or a check fails
:suite
"%FW%\csc.exe" /nologo /target:exe /platform:x64 /define:ACP_SUBAGENT_API /utf8output /codepage:65001 /out:"%ROOT%\out-dev\%1.exe" %REFS% "%ROOT%\tests\%1.cs"
if errorlevel 1 goto :suitebuild
echo.
echo == %1
"%ROOT%\out-dev\%1.exe"
if errorlevel 1 exit /b 1
exit /b 0
:suitebuild
echo TEST BUILD FAILED: %1
exit /b 1
