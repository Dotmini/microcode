//
//  InlineEditPatch.swift
//  MicroCode
//
//  Cmd-K inline edit as a minimal patch instead of a whole-file rewrite:
//  - With a selection: the model returns only the replacement for the selected range (with surrounding context).
//  - Without a selection: the model returns exact search/replace edit blocks inside a bounded window.
//  Changes are minimized (common prefix/suffix trimmed), validated against the live buffer, and applied to the
//  mounted editor NSTextView inside one undo group (a single ⌘Z reverts the whole edit).
//

import AppKit

struct InlineEditChange {
    let range: NSRange
    let replacement: String
}

enum InlineEditMode {
    case replaceSelection(original: String, range: NSRange)
    case searchReplace(window: NSRange, cursor: Int)
}

struct InlineEditPlan {
    let mode: InlineEditMode
    let systemPrompt: String
    let prompt: String
}

struct InlineEditError: Error {
    let message: String
}

@MainActor
enum InlineEditEngine {
    static let contextLinesBefore = 60
    static let contextLinesAfter = 40
    /// Files up to this size are sent whole when nothing is selected; larger files get a window around the cursor.
    static let wholeFileCharLimit = 60_000
    static let windowLinesEachSide = 120

    // MARK: Editor view

    /// The mounted editor text view showing `filePath` (key window first).
    static func locateTextView(forFilePath filePath: String) -> IDEInteractiveTextView? {
        let target = URL(fileURLWithPath: filePath).standardizedFileURL.path
        func search(_ view: NSView) -> IDEInteractiveTextView? {
            if let tv = view as? IDEInteractiveTextView, tv.window != nil,
               tv.collaborationFileURL?.standardizedFileURL.path == target {
                return tv
            }
            for sub in view.subviews {
                if let found = search(sub) { return found }
            }
            return nil
        }
        var windows = NSApp.windows.filter(\.isVisible)
        if let key = NSApp.keyWindow, let idx = windows.firstIndex(of: key) {
            windows.remove(at: idx)
            windows.insert(key, at: 0)
        }
        for window in windows {
            if let content = window.contentView, let tv = search(content) { return tv }
        }
        return nil
    }

    // MARK: Lines

    private static func lineStarts(_ ns: NSString) -> [Int] {
        var starts = [0]
        let length = ns.length
        var index = 0
        while index < length {
            let range = ns.range(of: "\n", options: .literal, range: NSRange(location: index, length: length - index))
            if range.location == NSNotFound { break }
            starts.append(range.location + 1)
            index = range.location + 1
        }
        return starts
    }

    /// 0-based line containing `offset`.
    private static func line(of offset: Int, starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private static func offset(ofLine line: Int, starts: [Int], length: Int) -> Int {
        line >= starts.count ? length : starts[max(0, line)]
    }

    // MARK: Plan

    static func makePlan(
        instruction: String,
        filePath: String,
        language: String,
        text: String,
        selection: NSRange
    ) -> InlineEditPlan {
        let ns = text as NSString
        let starts = lineStarts(ns)
        let fence = "```"
        let displayPath = filePath.isEmpty ? "(unsaved buffer)" : filePath
        let systemPrompt = """
        You are MicroCode's inline edit engine (Cmd-K) inside the MicroCode IDE.
        - Make the smallest correct change that fulfils the instruction; keep the file's style, indentation and line endings.
        - You may call the provided read-only tools (read other files, search the workspace, look up docs/skills) when the edit depends on code outside the excerpt. You cannot write files or run commands; the IDE applies your patch.
        - Your final answer must contain ONLY the requested output format, with no explanation and no markdown fences around the format.
        """

        let safeSelection = NSRange(location: min(selection.location, ns.length),
                                    length: min(selection.length, max(0, ns.length - min(selection.location, ns.length))))
        if safeSelection.length > 0 {
            let original = ns.substring(with: safeSelection)
            let firstLine = line(of: safeSelection.location, starts: starts)
            let lastLine = line(of: max(safeSelection.location, NSMaxRange(safeSelection) - 1), starts: starts)
            let beforeStart = offset(ofLine: firstLine - contextLinesBefore, starts: starts, length: ns.length)
            let afterEnd = offset(ofLine: lastLine + 1 + contextLinesAfter, starts: starts, length: ns.length)
            let before = ns.substring(with: NSRange(location: beforeStart, length: safeSelection.location - beforeStart))
            let after = ns.substring(with: NSRange(location: NSMaxRange(safeSelection), length: max(0, afterEnd - NSMaxRange(safeSelection))))
            let prompt = """
            File: \(displayPath)
            Language: \(language)
            Selected range: lines \(firstLine + 1)-\(lastLine + 1) of \(starts.count)

            Instruction: \(instruction)

            <context_before>
            \(before)</context_before>
            <selection>
            \(original)</selection>
            <context_after>
            \(after)</context_after>

            Rewrite ONLY the selected text. Reply with exactly:
            <replacement>
            ...the new text that replaces the selection...
            </replacement>
            Do not repeat context_before/context_after. Keep the selection's leading indentation and trailing newline.
            """
            return InlineEditPlan(mode: .replaceSelection(original: original, range: safeSelection), systemPrompt: systemPrompt, prompt: prompt)
        }

        let cursor = min(safeSelection.location, ns.length)
        let window: NSRange
        let header: String
        if ns.length <= wholeFileCharLimit {
            window = NSRange(location: 0, length: ns.length)
            header = "Full file (\(starts.count) lines)"
        } else {
            let cursorLine = line(of: cursor, starts: starts)
            let first = max(0, cursorLine - windowLinesEachSide)
            let lastExclusive = min(starts.count, cursorLine + windowLinesEachSide + 1)
            let startOffset = offset(ofLine: first, starts: starts, length: ns.length)
            let endOffset = offset(ofLine: lastExclusive, starts: starts, length: ns.length)
            window = NSRange(location: startOffset, length: endOffset - startOffset)
            header = "Excerpt: lines \(first + 1)-\(lastExclusive) of \(starts.count) (cursor at line \(cursorLine + 1)); edit only inside this excerpt"
        }
        let cursorLine = line(of: cursor, starts: starts) + 1
        let prompt = """
        File: \(displayPath)
        Language: \(language)
        Cursor: line \(cursorLine)

        Instruction: \(instruction)

        \(header):
        \(fence)\(language)
        \(ns.substring(with: window))
        \(fence)

        Reply with one or more edit blocks and nothing else:
        <edit>
        <find>
        exact existing lines copied verbatim from the file (enough lines to be unique)
        </find>
        <replace>
        the new lines
        </replace>
        </edit>
        To insert code, put a nearby anchor line in <find> and repeat it in <replace> together with the new code.
        """
        return InlineEditPlan(mode: .searchReplace(window: window, cursor: cursor), systemPrompt: systemPrompt, prompt: prompt)
    }

    // MARK: Streaming preview

    /// Short live preview of a partially streamed answer (cheap: string scans only, no regex).
    static func streamingPreview(_ raw: String) -> (status: String, preview: String) {
        if let open = raw.range(of: "<replacement>") {
            var body = String(raw[open.upperBound...])
            if let close = body.range(of: "</replacement>") { body = String(body[..<close.lowerBound]) }
            let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
            let tail = lines.suffix(3).joined(separator: "\n")
            return ("Writing replacement… \(max(0, lines.count - 1)) line(s)", tail)
        }
        let edits = raw.components(separatedBy: "<edit>").count - 1
        if edits > 0 {
            return ("Writing patch… \(edits) edit block(s)", "")
        }
        return ("Thinking…", "")
    }

    // MARK: Parse

    private static func stripThoughts(_ text: String) -> String {
        guard text.contains("<think") || text.contains("<thought") else { return text }
        return text.replacingOccurrences(of: #"<(?:thought|think)>[\s\S]*?</(?:thought|think)>"#, with: "", options: .regularExpression)
    }

    /// Removes exactly one leading and one trailing newline (the format puts the content on its own lines).
    private static func unwrapBlock(_ text: String) -> String {
        var s = Substring(text)
        if s.hasPrefix("\r\n") { s = s.dropFirst(2) } else if s.hasPrefix("\n") { s = s.dropFirst() }
        if s.hasSuffix("\r\n") { s = s.dropLast(2) } else if s.hasSuffix("\n") { s = s.dropLast() }
        return String(s)
    }

    private static func unfence(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), trimmed.count >= 6 else { return nil }
        var lines = trimmed.components(separatedBy: "\n")
        guard lines.count >= 2 else { return nil }
        lines.removeFirst()
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Trims the common prefix/suffix so the change touches only the characters that differ.
    private static func minimized(_ change: InlineEditChange, in ns: NSString) -> InlineEditChange? {
        let old = ns.substring(with: change.range) as NSString
        let new = change.replacement as NSString
        if old.isEqual(to: change.replacement) { return nil }
        var prefix = 0
        let maxPrefix = min(old.length, new.length)
        while prefix < maxPrefix && old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        let maxSuffix = min(old.length, new.length) - prefix
        while suffix < maxSuffix && old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        // Never split a UTF-16 surrogate pair.
        while prefix > 0 && prefix < old.length && UTF16.isTrailSurrogate(old.character(at: prefix)) { prefix -= 1 }
        while suffix > 0 && old.length - suffix < old.length && UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) { suffix -= 1 }
        let range = NSRange(location: change.range.location + prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        return InlineEditChange(range: range, replacement: replacement)
    }

    enum LocateResult {
        case found(NSRange)
        case notFound
        case ambiguous(Int)
    }

    /// The single occurrence of `needle` inside `scope` (the text the model actually saw). Zero or several matches
    /// fail instead of guessing: a duplicated anchor must never edit an occurrence the user did not mean.
    private static func locateUnique(_ needle: String, in ns: NSString, scope: NSRange) -> LocateResult {
        guard !needle.isEmpty else { return .notFound }
        func occurrences(in scope: NSRange) -> [NSRange] {
            var found: [NSRange] = []
            var searchStart = scope.location
            let end = NSMaxRange(scope)
            while searchStart < end {
                let r = ns.range(of: needle, options: .literal, range: NSRange(location: searchStart, length: end - searchStart))
                if r.location == NSNotFound { break }
                found.append(r)
                searchStart = r.location + max(1, r.length)
            }
            return found
        }
        let matches = occurrences(in: scope)
        switch matches.count {
        case 0: return .notFound
        case 1: return .found(matches[0])
        default: return .ambiguous(matches.count)
        }
    }

    /// Turns the model's final answer into validated, minimized changes against `currentText`.
    static func changes(from response: String, plan: InlineEditPlan, currentText: String) -> Result<[InlineEditChange], InlineEditError> {
        let ns = currentText as NSString
        let cleaned = stripThoughts(response)
        switch plan.mode {
        case .replaceSelection(let original, let originalRange):
            var replacement: String
            if let open = cleaned.range(of: "<replacement>") {
                let afterOpen = cleaned[open.upperBound...]
                let body = afterOpen.range(of: "</replacement>", options: .backwards).map { afterOpen[..<$0.lowerBound] } ?? afterOpen
                replacement = unwrapBlock(String(body))
            } else if let unfenced = unfence(cleaned) {
                replacement = unfenced
            } else {
                return .failure(InlineEditError(message: "The model did not return a <replacement> block."))
            }
            if !original.contains("```"), let unfenced = unfence(replacement) { replacement = unfenced }
            if original.hasSuffix("\n") && !replacement.isEmpty && !replacement.hasSuffix("\n") { replacement += "\n" }

            // The buffer may have changed while the model was answering: re-find the original selection.
            var range = originalRange
            if NSMaxRange(range) > ns.length || ns.substring(with: range) != original {
                guard case .found(let relocated) = locateUnique(original, in: ns, scope: NSRange(location: 0, length: ns.length)) else {
                    return .failure(InlineEditError(message: "The selected text changed while generating; the edit was not applied."))
                }
                range = relocated
            }
            guard let change = minimized(InlineEditChange(range: range, replacement: replacement), in: ns) else {
                return .failure(InlineEditError(message: "No change: the model returned the selection unchanged."))
            }
            return .success([change])

        case .searchReplace(let window, _):
            let pattern = #"<edit>\s*<find>([\s\S]*?)</find>\s*<replace>([\s\S]*?)</replace>\s*</edit>"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else {
                return .failure(InlineEditError(message: "Internal error: invalid edit pattern."))
            }
            let responseNS = cleaned as NSString
            let blocks = regex.matches(in: cleaned, range: NSRange(location: 0, length: responseNS.length)).map {
                (find: unwrapBlock(responseNS.substring(with: $0.range(at: 1))), replace: unwrapBlock(responseNS.substring(with: $0.range(at: 2))))
            }
            let scope = NSRange(location: min(window.location, ns.length), length: min(window.length, max(0, ns.length - window.location)))
            var raw: [InlineEditChange] = []
            if blocks.isEmpty {
                // A whole-file answer is still accepted when the whole file was sent, then reduced to a minimal diff.
                guard scope.location == 0, scope.length == ns.length, let full = unfence(cleaned) else {
                    return .failure(InlineEditError(message: "The model did not return any <edit> blocks."))
                }
                raw = [InlineEditChange(range: scope, replacement: full)]
            } else {
                for (index, block) in blocks.enumerated() {
                    switch locateUnique(block.find, in: ns, scope: scope) {
                    case .found(let range):
                        raw.append(InlineEditChange(range: range, replacement: block.replace))
                    case .notFound:
                        return .failure(InlineEditError(message: "Edit \(index + 1) does not match the current file text; nothing was applied."))
                    case .ambiguous(let count):
                        return .failure(InlineEditError(message: "Edit \(index + 1) matches \(count) places; select the code to change and try again. Nothing was applied."))
                    }
                }
            }
            let minimizedChanges = raw.compactMap { minimized($0, in: ns) }.sorted { $0.range.location < $1.range.location }
            guard !minimizedChanges.isEmpty else {
                return .failure(InlineEditError(message: "No change: the patch leaves the file unchanged."))
            }
            for (a, b) in zip(minimizedChanges, minimizedChanges.dropFirst()) where NSMaxRange(a.range) > b.range.location {
                return .failure(InlineEditError(message: "The patch contains overlapping edits; nothing was applied."))
            }
            return .success(minimizedChanges)
        }
    }

    // MARK: Apply

    /// Applies all changes to the live editor in one undo group. Returns the range of the first changed text.
    @discardableResult
    static func apply(_ changes: [InlineEditChange], to textView: NSTextView, actionName: String = "AI Inline Edit") -> NSRange? {
        guard let storage = textView.textStorage, !changes.isEmpty else { return nil }
        let ascending = changes.sorted { $0.range.location < $1.range.location }
        guard let last = ascending.last, NSMaxRange(last.range) <= storage.length else { return nil }
        textView.breakUndoCoalescing()
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        for change in ascending.reversed() where textView.shouldChangeText(in: change.range, replacementString: change.replacement) {
            storage.replaceCharacters(in: change.range, with: change.replacement)
            textView.didChangeText()
        }
        undo?.endUndoGrouping()
        undo?.setActionName(actionName)
        textView.breakUndoCoalescing()
        guard let first = ascending.first else { return nil }
        let resultRange = NSRange(location: first.range.location, length: (first.replacement as NSString).length)
        textView.setSelectedRange(resultRange)
        textView.scrollRangeToVisible(resultRange)
        return resultRange
    }

    /// Fallback when no editor view is mounted (e.g. rendered Markdown): applies the changes to a string.
    static func apply(_ changes: [InlineEditChange], to text: String) -> String {
        let result = NSMutableString(string: text)
        for change in changes.sorted(by: { $0.range.location > $1.range.location }) where NSMaxRange(change.range) <= result.length {
            result.replaceCharacters(in: change.range, with: change.replacement)
        }
        return result as String
    }
}
