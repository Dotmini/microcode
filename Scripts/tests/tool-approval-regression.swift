import Foundation

// Regression tests for the upgraded ToolApprovalManager (real MicroCode/Models/ToolApprovalModels.swift).
// Covers: read-only tool risk classification, read-only shell auto-allow, shell injection rejection,
// command-prefix allowlists, and removal of the 60s auto-reject timeout.

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct ToolApprovalRegression {
    @MainActor
    static func main() async {
        let suite = "microcode.tool-approval-regression.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let mgr = ToolApprovalManager(defaults: defaults)
        assertTrue(mgr.mode == .smart, "default mode should be .smart")

        // 1. All read-only inspection / git / search / LSP / diagnostics / delegation / web / ACP-read tools are .safe
        let safeTools = [
            "file_read", "multi_file_read", "attachment_read",
            "list_directory", "list_directory_tree", "repo_map",
            "grep_search", "file_search", "find_symbol", "codebase_search",
            "get_diagnostics", "slop_check",
            "git_status", "git_diff", "git_log", "git_show", "git_branch",
            "lsp_hover", "lsp_definition", "lsp_completions", "lsp_diagnostics", "lsp_status",
            "inspect_image", "extract_pdf", "cell_list", "cell_read",
            "invoke_subagent", "manage_subagents", "define_subagent", "send_message",
            "web_search", "web_fetch",
            "acp.read", "acp.search", "acp.fetch", "acp.think"
        ]
        for tool in safeTools {
            assertTrue(mgr.classifyRisk(toolName: tool, arguments: [:]) == .safe, "\(tool) must be .safe")
            let allowed = await mgr.requestApproval(toolName: tool, arguments: [:], description: "read")
            assertTrue(allowed, "\(tool) must auto-approve in .smart mode")
        }

        // Dynamic ACP readonly attribute classifies as .safe and auto-approves in .smart mode,
        // while mutating ACP tools stay .moderate / .dangerous / .critical.
        assertTrue(mgr.classifyRisk(toolName: "acp.custom", arguments: ["readonly": "true"]) == .safe, "acp.custom with readonly=true must be .safe")
        let acpCustomReadAllowed = await mgr.requestApproval(toolName: "acp.custom", arguments: ["readonly": "true"], description: "read")
        assertTrue(acpCustomReadAllowed, "acp.custom with readonly=true must auto-approve in .smart mode")
        assertTrue(mgr.classifyRisk(toolName: "acp.custom", arguments: ["readonly": "false"]) == .moderate, "acp.custom with readonly=false stays .moderate")
        assertTrue(mgr.classifyRisk(toolName: "acp.edit", arguments: ["path": "Foo.swift"]) == .moderate, "acp.edit stays .moderate")
        assertTrue(mgr.classifyRisk(toolName: "acp.execute", arguments: ["command": "npm run build"]) == .dangerous, "acp.execute mutating cmd stays .dangerous")
        assertTrue(mgr.classifyRisk(toolName: "acp.execute", arguments: ["command": "rm -rf /tmp/x"]) == .critical, "acp.execute rm -rf stays .critical")

        // Preserve phase0 security invariant: skill_engine read remains .moderate, dangerous actions stay .dangerous
        assertTrue(mgr.classifyRisk(toolName: "skill_engine", arguments: ["action": "read"]) == .moderate, "skill_engine read stays .moderate")
        assertTrue(mgr.classifyRisk(toolName: "skill_engine.run_script", arguments: [:]) == .dangerous, "skill_engine.run_script stays .dangerous")

        // 2. Read-only shell commands are .safe and auto-approved in .smart mode
        let safeShells = [
            "ls -la",
            "git status --short",
            "git diff HEAD~1",
            "git log -n 10 --oneline",
            "git branch --show-current",
            "git remote -v",
            "grep -rn \"foo|bar\" Sources/",
            "find Sources -name '*.swift'",
            "sed -n '1,20p' Package.swift",
            "sed -n '1,20p' src/world.swift",
            "awk -F: '{print $1}' /etc/hosts",
            "sort -u Package.swift",
            "rg -n \"foo\" Sources/",
            "xxd -l 32 Package.swift",
            "cat README.md | head -n 20",
            "ls -la 2>/dev/null",
            "swift --version"
        ]
        for cmd in safeShells {
            assertTrue(ToolApprovalManager.isReadOnlyShellCommand(cmd), "must classify read-only: \(cmd)")
            assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": cmd]) == .safe, "shell risk must be .safe: \(cmd)")
            let ok = await mgr.requestApproval(toolName: "shell", arguments: ["command": cmd], description: cmd)
            assertTrue(ok, "read-only shell must auto-allow in .smart mode: \(cmd)")
        }

        // 3. Mutating & shell-injection attempts are NEVER read-only / .safe
        let unsafeShells = [
            "echo hi > out.txt",
            "cat foo >> bar.txt",
            "ls | tee out.txt",
            "ls && rm -rf build",
            "ls; touch hacked",
            "echo $(whoami)",
            "echo \"$(rm -rf /tmp/x)\"",
            "echo `id`",
            "find . -delete",
            "find . -exec rm {} +",
            "sed -i '' 's/a/b/' foo.txt",
            "sed -n --in-place '1p' Package.swift",
            "sed -n -e'1w /tmp/evil' Package.swift",
            "sed -n 's|foo bar|baz|w /tmp/evil' Package.swift",
            "sed -n '1wout.txt' Package.swift",
            "git branch -D main",
            "git branch new-branch",
            "git branch --edit-description",
            "git remote add origin https://evil",
            "git push origin main",
            "git diff --output=/tmp/out.patch",
            "git diff --textconv HEAD",
            "git -c core.pager=touch log",
            "env FOO=1 rm foo.txt",
            "ls & touch /tmp/bg_pwn",
            "ls >/dev/null.evil",
            "sed -n '1w /tmp/evil' Package.swift",
            "awk 'BEGIN { print \"id\" | \"sh\" }'",
            "awk 'BEGIN { system (\"touch /tmp/pwn\") }'",
            "awk -f /tmp/evil.awk Package.swift",
            "sort -o /tmp/overwrite.txt Package.swift",
            "sort --output=/tmp/overwrite.txt Package.swift",
            "sort -uo /tmp/overwrite.txt Package.swift",
            "rg --pre /bin/sh foo Package.swift",
            "xxd in.bin /tmp/out.c",
            "xxd -r hex.txt",
            "echo \"unterminated",
            "swift test"
        ]
        for cmd in unsafeShells {
            assertTrue(!ToolApprovalManager.isReadOnlyShellCommand(cmd), "must NOT be read-only: \(cmd)")
            assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": cmd]) != .safe, "must NOT be .safe risk: \(cmd)")
        }
        assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": "rm -rf /"]) == .critical, "rm -rf must be .critical")
        assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": "rm -fr /tmp/x"]) == .critical, "rm -fr must be .critical")
        assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": "rm -r -f /tmp/x"]) == .critical, "rm -r -f must be .critical")
        assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": "rm -vrf /tmp/x"]) == .critical, "rm -vrf must be .critical")
        assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": "rm -rfv /tmp/x"]) == .critical, "rm -rfv must be .critical")
        assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": "rm --recursive --force /tmp/x"]) == .critical, "rm --recursive --force must be .critical")
        assertTrue(mgr.classifyRisk(toolName: "drop_table", arguments: ["table": "users"]) == .critical, "drop_table tool must always be .critical")

        // 4. Command-prefix allowlists & injection protection
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "swift test --filter Foo") == "swift test *", "suggest swift test *")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "git commit -m hi") == "git commit *", "suggest git commit *")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "python3 -m unittest discover") == "python3 -m unittest *", "suggest python3 -m unittest *")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "python3 -c 'import os'") == nil, "must not suggest python3 * for -c")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "rm -rf build") == nil, "must not suggest rm *")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "sudo ls") == nil, "must not suggest sudo *")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "git push origin main") == nil, "must not suggest git push *")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "swift test && rm -rf /") == nil, "must not suggest chained cmd")
        assertTrue(ToolApprovalManager.suggestedPrefixPattern(for: "swift test & touch /tmp/x") == nil, "must not suggest backgrounded cmd")

        mgr.allowCommandPrefix("swift test *")
        mgr.allowCommandPrefix("git *")
        assertTrue(mgr.isShellCommandAllowlisted("swift test"), "bare prefix matches")
        assertTrue(mgr.isShellCommandAllowlisted("swift test --filter Foo"), "prefix with args matches")
        assertTrue(mgr.isShellCommandAllowlisted("cd backend && swift test --filter Bar"), "read-only cd + allowlisted cmd matches")
        assertTrue(mgr.isShellCommandAllowlisted("git add Package.swift"), "git * matches git add")
        assertTrue(!mgr.isShellCommandAllowlisted("swift test && rm -rf /tmp/x"), "chained non-allowlisted cmd MUST be blocked")
        assertTrue(!mgr.isShellCommandAllowlisted("swift test $(touch /tmp/pwn)"), "command substitution MUST be blocked")
        assertTrue(!mgr.isShellCommandAllowlisted("swift test > /tmp/out.txt"), "file redirection MUST be blocked")
        assertTrue(!mgr.isShellCommandAllowlisted("cargo test"), "unrelated command must not match")

        // Persists allowedCommandPrefixes into UserDefaults
        let mgrReloaded = ToolApprovalManager(defaults: defaults)
        assertTrue(mgrReloaded.allowedCommandPrefixes.contains("swift test *"), "prefixes must persist across launches")

        // Allowlisted shell command auto-approves in .smart mode
        let allowlistedOK = await mgr.requestApproval(toolName: "shell", arguments: ["command": "swift test --filter X"], description: "test")
        assertTrue(allowlistedOK, "allowlisted shell command must auto-approve in .smart mode")

        // Critical commands NEVER bypass via allowlist OR alwaysAllowedTools in .smart mode
        mgr.allowCommandPrefix("rm *")
        mgr.alwaysAllowedTools.insert("shell")
        assertTrue(mgr.classifyRisk(toolName: "shell", arguments: ["command": "rm -rf /tmp/foo"]) == .critical, "rm -rf is critical")
        let criticalTask = Task {
            await mgr.requestApproval(toolName: "shell", arguments: ["command": "rm -rf /tmp/foo"], description: "rm")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        assertTrue(mgr.pendingRequest?.riskLevel == .critical, ".critical command must prompt even if shell is in alwaysAllowedTools")
        mgr.reject()
        let criticalApproved = await criticalTask.value
        assertTrue(!criticalApproved, "rejected critical command must return false")
        mgr.alwaysAllowedTools.remove("shell")

        // Calling alwaysAllow() on a .critical pending request must NOT add tool to alwaysAllowedTools
        let criticalAlwaysTask = Task {
            await mgr.requestApproval(toolName: "shell", arguments: ["command": "rm -rf /tmp/bar"], description: "rm")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        assertTrue(mgr.pendingRequest?.riskLevel == .critical, "expected pending .critical request")
        mgr.alwaysAllow(toolName: "shell")
        _ = await criticalAlwaysTask.value
        assertTrue(!mgr.alwaysAllowedTools.contains("shell"), "alwaysAllow on .critical must NOT permanently allow shell")

        // Calling alwaysAllowCommandPrefix() on a .critical pending request must NOT mutate allowedCommandPrefixes
        let criticalPrefixTask = Task {
            await mgr.requestApproval(toolName: "shell", arguments: ["command": "rm -vrf /tmp/baz"], description: "rm")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        assertTrue(mgr.pendingRequest?.riskLevel == .critical, "expected pending .critical request for rm -vrf")
        mgr.alwaysAllowCommandPrefix("rm-vrf-never-add *")
        _ = await criticalPrefixTask.value
        assertTrue(!mgr.allowedCommandPrefixes.contains("rm-vrf-never-add *"), "alwaysAllowCommandPrefix on .critical must NOT mutate allowedCommandPrefixes")

        let criticalPrefixTask2 = Task {
            await mgr.requestApproval(toolName: "shell", arguments: ["command": "rm --recursive --force /tmp/baz2"], description: "rm")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        assertTrue(mgr.pendingRequest?.riskLevel == .critical, "expected pending .critical request for rm --recursive --force")
        mgr.alwaysAllowCommandPrefix("rm-critical-never-add *")
        _ = await criticalPrefixTask2.value
        assertTrue(!mgr.allowedCommandPrefixes.contains("rm-critical-never-add *"), "alwaysAllowCommandPrefix on .critical must NOT mutate allowedCommandPrefixes")

        // Calling alwaysAllow() on a non-critical shell request must NOT auto-approve a queued .critical shell request behind it
        let queuedNormalTask = Task {
            await mgr.requestApproval(toolName: "shell", arguments: ["command": "make build"], description: "make")
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let queuedCriticalTask = Task {
            await mgr.requestApproval(toolName: "shell", arguments: ["command": "rm -rf /tmp/queued-critical"], description: "rm")
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        assertTrue(mgr.pendingRequest?.riskLevel == .dangerous, "make build should be pending first")
        mgr.alwaysAllow(toolName: "shell")
        let normalApproved = await queuedNormalTask.value
        assertTrue(normalApproved, "non-critical make build should be approved")
        try? await Task.sleep(nanoseconds: 30_000_000)
        assertTrue(mgr.pendingRequest?.riskLevel == .critical, "queued .critical command MUST remain pending after alwaysAllow on non-critical shell")
        mgr.reject()
        let queuedCriticalApproved = await queuedCriticalTask.value
        assertTrue(!queuedCriticalApproved, "queued .critical command must be rejected explicitly")
        mgr.alwaysAllowedTools.remove("shell")

        // 5. Pending request waits cleanly (no auto-reject timer) and approves/rejects/cancels deterministically
        let pendingTask = Task {
            await mgr.requestApproval(toolName: "shell", arguments: ["command": "cargo test --all"], description: "cargo")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        assertTrue(mgr.pendingRequest?.toolName == "shell", "non-allowlisted cargo test must await user approval")
        mgr.alwaysAllowCommandPrefix()
        let approved = await pendingTask.value
        assertTrue(approved, "alwaysAllowCommandPrefix must approve pending request")
        assertTrue(mgr.allowedCommandPrefixes.contains("cargo test *"), "alwaysAllowCommandPrefix must record 'cargo test *'")

        // Safe mode still prompts even for read-only tools
        mgr.mode = .safe
        let safePromptTask = Task {
            await mgr.requestApproval(toolName: "file_read", arguments: ["path": "README.md"], description: "read")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        assertTrue(mgr.pendingRequest?.toolName == "file_read", ".safe mode must still prompt on file_read")
        mgr.reject()
        let safeApproved = await safePromptTask.value
        assertTrue(!safeApproved, "reject() must deny pending request")

        print("TOOL APPROVAL REGRESSION: PASS")
    }
}
