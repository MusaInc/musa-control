import SwiftUI

/// Immersive live code editor that automatically opens files the agent reads or
/// edits, scrolls smoothly to active lines, animates selection/deletion/typing
/// with a glowing cursor, highlights modified sections, and fades them back to
/// normal syntax-highlighted code.
struct LiveCodeEditorView: View {
    @Environment(AppModel.self) private var app
    let engine: LiveActivityEngine
    let action: LiveAction?

    @State private var displayedLines: [String] = []
    @State private var highlightCache: [String: AttributedString] = [:]
    @State private var activeFilePath: String = ""
    @State private var activeProjectId: String? = nil
    @State private var cursorLine: Int? = nil          // 0-based index in displayedLines
    @State private var cursorCol: Int = 0
    @State private var selectedRange: ClosedRange<Int>? = nil
    @State private var modifiedLines: Set<Int> = []    // 1-based line numbers
    @State private var highlightFadeOpacity: Double = 1.0
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var isReconstructed = false
    @State private var cursorVisible = true
    @State private var animationTask: Task<Void, Never>? = nil
    @State private var addedCount = 0
    @State private var removedCount = 0

    private var targetKey: String {
        "\(action?.id ?? "none"):\(engine.playbackTick)"
    }

    var body: some View {
        VStack(spacing: 0) {
            if !engine.openFiles.isEmpty {
                fileTabsBar
            }
            editorBreadcrumb
            if case .editFile = action?.payload, action?.origin == .reconstructed {
                Text("Reconstructed from recorded edits").font(Theme.caption)
                    .foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
            }
            codeCanvas
        }
        .background(Theme.bg)
        .task(id: targetKey) {
            await loadAndAnimate()
        }
        .onDisappear {
            animationTask?.cancel()
        }
        .onChange(of: engine.isPaused) { _, paused in
            if paused { animationTask?.cancel() }
        }
        .task(id: engine.isPaused || engine.reduceMotion) {
            cursorVisible = true
            guard !engine.isPaused && !engine.reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 520_000_000)
                withAnimation(.easeInOut(duration: 0.12)) { cursorVisible.toggle() }
            }
        }
    }

    // MARK: - Open Files Tab Strip

    private var fileTabsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(engine.openFiles) { f in
                    let isActive = f.path == activeFilePath
                    Button {
                        let manual = LiveAction(
                            id: "tab-\(f.id)-\(Int(Date().timeIntervalSince1970))",
                            ts: f.lastTs,
                            sessionId: engine.activeSessionId,
                            agentLabel: action?.agentLabel ?? "Agent",
                            projectId: f.projectId,
                            surface: .codeEditor,
                            origin: .liveStream,
                            title: f.displayName,
                            subtitle: f.lastAction,
                            payload: .openFile(project: f.projectId, path: f.path, startLine: nil, limit: nil),
                            sourceEvent: nil
                        )
                        engine.focusAction(manual)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: iconForFile(f.displayName))
                                .font(.system(size: 11))
                                .foregroundStyle(isActive ? Theme.accent : Theme.textFaint)
                            Text(f.displayName)
                                .font(.system(size: 12, weight: isActive ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(isActive ? Theme.text : Theme.textDim)
                                .lineLimit(1)
                            if f.lastAction == "Edited" || f.lastAction == "Wrote" {
                                Circle()
                                    .fill(Theme.green)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isActive ? Theme.bg : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            if isActive {
                                RoundedRectangle(cornerRadius: 7).stroke(Theme.line, lineWidth: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: - Breadcrumb Header

    private var editorBreadcrumb: some View {
        HStack(spacing: 8) {
            if !activeFilePath.isEmpty {
                Image(systemName: iconForFile((activeFilePath as NSString).lastPathComponent))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accent)
                Text(relativeDisplayPath(activeFilePath))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Waiting for agent file activity…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textFaint)
            }

            if addedCount > 0 || removedCount > 0 {
                HStack(spacing: 5) {
                    if addedCount > 0 {
                        Text("+\(addedCount)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.green)
                    }
                    if removedCount > 0 {
                        Text("−\(removedCount)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.red)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.raised, in: Capsule())
            }

            Spacer(minLength: 8)

            if !activeFilePath.isEmpty {
                Text(isReconstructed ? "Animated edit" : "Live file")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isReconstructed ? Theme.accent : Theme.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((isReconstructed ? Theme.accent : Theme.green).opacity(0.12), in: Capsule())
            }

            if let proj = activeProjectId, !activeFilePath.isEmpty {
                Button {
                    app.openFile(project: proj, path: resolveRelativePath(activeFilePath, projectId: proj), line: (cursorLine ?? 0) + 1)
                } label: {
                    Label("Edit", systemImage: "square.and.pencil")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textDim)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Open in full interactive editor")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Theme.surface.opacity(0.6))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    // MARK: - Code Canvas

    private var codeCanvas: some View {
        ScrollViewReader { proxy in
            Group {
                if isLoading && displayedLines.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Opening \((activeFilePath as NSString).lastPathComponent)…")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textFaint)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, displayedLines.isEmpty {
                    EmptyNote(icon: "doc.text", text: "Couldn't load file", detail: errorMessage)
                } else if displayedLines.isEmpty {
                    EmptyNote(
                        icon: "chevron.left.forwardslash.chevron.right",
                        text: "Live Code Stage",
                        detail: "Files the agent reads or edits will open here automatically with live syntax highlighting and animated changes."
                    )
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(displayedLines.indices, id: \.self) { idx in
                                codeRow(index: idx, text: displayedLines[idx])
                                    .id(idx)
                            }
                        }
                        .padding(.vertical, 10)
                        .frame(minWidth: 680, alignment: .leading)
                    }
                    .textSelection(.enabled)
                    .onChange(of: cursorLine) { _, target in
                        guard let target, target >= 0, target < displayedLines.count else { return }
                        withAnimation(engine.reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func codeRow(index: Int, text: String) -> some View {
        let lineNo = index + 1
        let isCursorRow = cursorLine == index
        let isSelected = selectedRange?.contains(index) == true
        let isModified = modifiedLines.contains(lineNo)

        return HStack(alignment: .top, spacing: 0) {
            // Gutter line number
            Text("\(lineNo)")
                .font(.system(size: 11.5, weight: isCursorRow ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isCursorRow ? Theme.accent : Theme.textFaint.opacity(0.75))
                .frame(width: 48, alignment: .trailing)
                .padding(.trailing, 12)
                .padding(.vertical, 1.5)
                .background(isCursorRow ? Theme.accent.opacity(0.08) : Color.clear)

            // Active gutter bar
            Rectangle()
                .fill(isSelected ? Theme.red : isCursorRow ? Theme.accent : isModified ? Theme.green.opacity(highlightFadeOpacity) : Color.clear)
                .frame(width: 2.5)
                .padding(.trailing, 10)

            // Code content + animated cursor
            HStack(spacing: 0) {
                if isCursorRow && cursorCol <= text.count {
                    let prefixStr = String(text.prefix(cursorCol))
                    let suffixStr = String(text.dropFirst(cursorCol))
                    Text(highlighted(prefixStr))
                        .font(.system(size: 13, design: .monospaced))
                    // Glowing live cursor caret
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Theme.accent)
                        .frame(width: 2.2, height: 16)
                        .shadow(color: Theme.accent.opacity(0.75), radius: 4)
                        .opacity(cursorVisible ? 1.0 : 0.2)
                        .padding(.horizontal, 0.5)
                    Text(highlighted(suffixStr))
                        .font(.system(size: 13, design: .monospaced))
                } else {
                    Text(highlighted(text.isEmpty ? " " : text))
                        .font(.system(size: 13, design: .monospaced))
                }

                if isCursorRow, let label = action?.agentLabel {
                    Text(label)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Theme.accent, in: Capsule())
                        .padding(.leading, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                Spacer(minLength: 24)
            }
            .padding(.vertical, 1.5)
        }
        .background(rowBackground(isSelected: isSelected, isCursorRow: isCursorRow, isModified: isModified))
    }

    private func rowBackground(isSelected: Bool, isCursorRow: Bool, isModified: Bool) -> Color {
        if isSelected { return Theme.removedBg }
        if isModified { return Theme.addedBg.opacity(highlightFadeOpacity) }
        if isCursorRow { return Theme.accent.opacity(0.06) }
        return Color.clear
    }

    private func highlighted(_ line: String) -> AttributedString {
        if line.isEmpty { return AttributedString("") }
        if let cached = highlightCache[line] { return cached }
        return SyntaxHighlighter.attributed(line, path: activeFilePath)
    }

    // MARK: - Load & Animate Genuine Content

    private func loadAndAnimate() async {
        animationTask?.cancel()
        errorMessage = nil
        selectedRange = nil
        addedCount = 0
        removedCount = 0

        guard let action else { return }

        switch action.payload {
        case .openFile(let project, let path, let startLine, _):
            activeFilePath = path
            activeProjectId = project ?? app.locate(path)?.project.id ?? (path.hasPrefix("/") ? Project.computerId : nil)
            isReconstructed = false
            await loadFileForReading(projectId: activeProjectId, path: path, startLine: startLine)

        case .editFile(let project, let path, let diff, let edits, let writtenContent, let revisionId, _):
            activeFilePath = path
            activeProjectId = project ?? app.locate(path)?.project.id ?? (path.hasPrefix("/") ? Project.computerId : nil)
            isReconstructed = true
            await loadAndAnimateEdit(
                projectId: activeProjectId,
                path: path,
                diff: diff,
                edits: edits,
                writtenContent: writtenContent,
                revisionId: revisionId
            )

        default:
            break
        }
    }

    private func loadFileForReading(projectId: String?, path: String, startLine: Int?) async {
        isLoading = true
        defer { isLoading = false }
        guard let text = await fetchFileText(projectId: projectId, path: path) else {
            errorMessage = "The file could not be opened."
            return
        }
        guard !Task.isCancelled else { return }
        let lines = text.components(separatedBy: "\n")
        displayedLines = lines
        await warmHighlightCache(lines: lines, path: path)
        guard !Task.isCancelled else { return }
        let target = max(0, min((startLine ?? 1) - 1, max(0, lines.count - 1)))
        modifiedLines = []
        cursorLine = target
        cursorCol = 0
    }

    private func loadAndAnimateEdit(
        projectId: String?,
        path: String,
        diff: String?,
        edits: [EditPair],
        writtenContent: String?,
        revisionId: Int?
    ) async {
        isLoading = true
        var currentText: String? = await fetchFileText(projectId: projectId, path: path)
        var previousText: String? = nil

        if let rev = revisionId {
            struct RevContent: Decodable { let text: String?; let previousText: String? }
            if let rc = try? await app.client.get("/api/revisions/\(rev)", as: RevContent.self) {
                if let t = rc.text { currentText = t }
                previousText = rc.previousText
            }
        }
        isLoading = false

        guard !Task.isCancelled else { return }
        let rebuilt = await Task.detached(priority: .userInitiated) { [currentText, previousText] in
            EditReconstructor.reconstruct(
            currentFileText: currentText,
            previousFileText: previousText,
            diff: diff,
            edits: edits,
            writtenContent: writtenContent
            )
        }.value
        guard !Task.isCancelled else { return }

        guard !rebuilt.afterLines.isEmpty || !rebuilt.beforeLines.isEmpty else {
            errorMessage = "No content available for this change."
            engine.notifyAnimationFinished(for: action?.id)
            return
        }

        // Compute added/removed counts for header
        let beforeSet = rebuilt.beforeLines.count
        let afterSet = rebuilt.afterLines.count
        addedCount = max(rebuilt.changedLines.count, max(0, afterSet - beforeSet))
        removedCount = max(0, beforeSet - afterSet + max(0, rebuilt.changedLines.count - max(0, afterSet - beforeSet)))

        // Pre-warm syntax highlighting off-main-thread for smooth 60fps typing
        await warmHighlightCache(lines: rebuilt.beforeLines + rebuilt.afterLines, path: path)

        // Instant mode or massive queue: jump straight to final state with subtle highlight
        guard !Task.isCancelled else { return }
        let speedMult = engine.effectiveSpeedMultiplier
        if engine.isPaused || speedMult >= 50.0 || rebuilt.steps.isEmpty {
            displayedLines = rebuilt.afterLines
            cursorLine = max(0, min(rebuilt.firstChangedLine - 1, max(0, rebuilt.afterLines.count - 1)))
            cursorCol = 0
            modifiedLines = rebuilt.changedLines
            highlightFadeOpacity = 1.0
            scheduleHighlightFade()
            engine.notifyAnimationFinished(for: action?.id)
            return
        }

        // Start from genuine beforeLines and animate each genuine step
        displayedLines = rebuilt.beforeLines
        modifiedLines = []
        highlightFadeOpacity = 1.0

        animationTask = Task { @MainActor in
            let insertedStepCount = rebuilt.steps.filter {
                if case .insertLine = $0 { return true }
                return false
            }.count
            // Adaptive pacing: keep total edit animation crisp (0.6s – 3.5s)
            let charBudgetMs: Double = insertedStepCount > 24 ? 2.5 : (insertedStepCount > 8 ? 7.0 : 14.0)
            let chunkSize = insertedStepCount > 24 ? 12 : (insertedStepCount > 8 ? 5 : 2)

            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(2.4))
            for step in rebuilt.steps {
                if Task.isCancelled { return }
                let mult = max(0.3, engine.effectiveSpeedMultiplier)
                if mult >= 50.0 || clock.now >= deadline { break }

                switch step {
                case .moveCursor(let line, let col):
                    let idx = max(0, min(line - 1, max(0, displayedLines.count - 1)))
                    cursorLine = idx
                    cursorCol = col
                    try? await Task.sleep(nanoseconds: UInt64((180.0 / mult) * 1_000_000))

                case .selectLines(let range):
                    let clampedLow = max(0, min(range.lowerBound, max(0, displayedLines.count - 1)))
                    let clampedHigh = max(clampedLow, min(range.upperBound, max(0, displayedLines.count - 1)))
                    selectedRange = clampedLow...clampedHigh
                    cursorLine = clampedLow
                    try? await Task.sleep(nanoseconds: UInt64((260.0 / mult) * 1_000_000))

                case .deleteLines(let range):
                    let low = max(0, min(range.lowerBound, displayedLines.count))
                    let high = max(low, min(range.upperBound + 1, displayedLines.count))
                    if low < high {
                        withAnimation(.snappy(duration: 0.18)) {
                            displayedLines.removeSubrange(low..<high)
                        }
                    }
                    selectedRange = nil
                    cursorLine = max(0, min(low, max(0, displayedLines.count - 1)))
                    cursorCol = 0
                    try? await Task.sleep(nanoseconds: UInt64((140.0 / mult) * 1_000_000))

                case .insertLine(let index, let fullText):
                    let safeIdx = max(0, min(index, displayedLines.count))
                    displayedLines.insert("", at: safeIdx)
                    cursorLine = safeIdx
                    cursorCol = 0
                    modifiedLines.insert(safeIdx + 1)

                    if fullText.isEmpty {
                        try? await Task.sleep(nanoseconds: UInt64((35.0 / mult) * 1_000_000))
                    } else {
                        var pos = fullText.startIndex
                        var col = 0
                        while pos < fullText.endIndex && clock.now < deadline {
                            if Task.isCancelled { return }
                            let stepEnd = fullText.index(pos, offsetBy: chunkSize, limitedBy: fullText.endIndex) ?? fullText.endIndex
                            let slice = String(fullText[..<stepEnd])
                            if safeIdx < displayedLines.count {
                                displayedLines[safeIdx] = slice
                            }
                            col = slice.count
                            cursorCol = col
                            pos = stepEnd
                            let delayNs = UInt64(max(16.7, charBudgetMs / mult) * 1_000_000)
                            try? await Task.sleep(nanoseconds: delayNs)
                        }
                    }

                case .settle(let changed):
                    displayedLines = rebuilt.afterLines
                    modifiedLines = changed
                    selectedRange = nil
                }
            }

            if !Task.isCancelled {
                displayedLines = rebuilt.afterLines
                modifiedLines = rebuilt.changedLines
                selectedRange = nil
                scheduleHighlightFade()
                engine.notifyAnimationFinished(for: action?.id)
            }
        }
    }

    private func scheduleHighlightFade() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            withAnimation(.easeOut(duration: 1.1)) {
                highlightFadeOpacity = 0.0
            }
        }
    }

    private func fetchFileText(projectId: String?, path: String) async -> String? {
        if let loc = app.locate(path) {
            if let f = try? await app.client.get("/api/projects/\(loc.project.id.pathSegment)/file", ["path": loc.rel], as: FileContent.self),
               let text = f.text {
                return text
            }
        }
        if path.hasPrefix("/"), let rel = Project.computer.relative(path) {
            return (try? await app.client.get("/api/projects/\(Project.computerId.pathSegment)/file",
                                              ["path": rel], as: FileContent.self))?.text
        }
        if let pid = projectId {
            let rel = resolveRelativePath(path, projectId: pid)
            if let f = try? await app.client.get("/api/projects/\(pid.pathSegment)/file", ["path": rel], as: FileContent.self),
               let text = f.text {
                return text
            }
        }
        return nil
    }

    private func resolveRelativePath(_ path: String, projectId: String) -> String {
        if let loc = app.locate(path), loc.project.id == projectId { return loc.rel }
        if let root = app.project(projectId)?.path, path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        return path
    }

    private func relativeDisplayPath(_ path: String) -> String {
        if let loc = app.locate(path) { return loc.rel }
        return (path as NSString).lastPathComponent
    }

    private func warmHighlightCache(lines: [String], path: String) async {
        let built: [String: AttributedString] = await Task.detached(priority: .userInitiated) {
            let unique = Set(lines).prefix(2500)
            var dict: [String: AttributedString] = [:]
            dict.reserveCapacity(unique.count)
            for l in unique where !l.isEmpty {
                dict[l] = SyntaxHighlighter.attributed(l, path: path)
            }
            return dict
        }.value
        guard !Task.isCancelled else { return }
        highlightCache = built
    }

    private func iconForFile(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return "swift"
        case "js", "ts", "jsx", "tsx", "mjs": return "curlybraces"
        case "py": return "chevron.left.forwardslash.chevron.right"
        case "json", "yml", "yaml", "toml": return "doc.badge.gearshape"
        case "md", "txt": return "doc.plaintext"
        case "html", "css", "scss": return "globe"
        case "png", "jpg", "jpeg", "webp", "gif": return "photo"
        default: return "doc.text"
        }
    }
}

// MARK: - Live Code Search Surface

/// Automatically displayed when the agent searches the codebase (Grep / Glob /
/// Find / LS), showing the genuine search query and real project matches.
struct LiveCodeSearchView: View {
    @Environment(AppModel.self) private var app
    let engine: LiveActivityEngine
    let action: LiveAction?

    @State private var results: [SearchHit] = []
    @State private var isSearching = false
    @State private var queryText = ""
    @State private var scopePath: String? = nil
    @State private var toolLabel = "Search"

    struct SearchHit: Identifiable, Decodable {
        let path: String
        let line: Int?
        let text: String?
        var id: String { "\(path):\(line ?? 0):\(text ?? "")" }
    }

    struct SearchAPIResponse: Decodable {
        let results: [SearchHit]?
        let matches: [SearchHit]?
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(queryText.isEmpty ? "Searching project…" : queryText)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let scopePath, !scopePath.isEmpty {
                    Text("in \((scopePath as NSString).lastPathComponent)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                }
                Spacer()
                Text(toolLabel)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
                if isSearching {
                    ProgressView().scaleEffect(0.75)
                } else {
                    Text("\(results.count) match\(results.count == 1 ? "" : "es")")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            if results.isEmpty && !isSearching {
                EmptyNote(
                    icon: "magnifyingglass",
                    text: queryText.isEmpty ? "Code Search" : "Searching for \"\(queryText)\"",
                    detail: "Real project matches appear here as the agent explores the codebase."
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(results) { hit in
                            Button {
                                if let pid = action?.projectId ?? app.activeProjectId {
                                    let openAct = LiveAction(
                                        id: "search-open-\(hit.id)",
                                        ts: Date().timeIntervalSince1970 * 1000,
                                        sessionId: engine.activeSessionId,
                                        agentLabel: action?.agentLabel ?? "Agent",
                                        projectId: pid,
                                        surface: .codeEditor,
                                        origin: .liveStream,
                                        title: (hit.path as NSString).lastPathComponent,
                                        subtitle: hit.line.map { "Line \($0)" },
                                        payload: .openFile(project: pid, path: hit.path, startLine: hit.line, limit: nil),
                                        sourceEvent: nil
                                    )
                                    engine.focusAction(openAct)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "doc.text")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Theme.accent)
                                        Text(hit.path)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(Theme.text)
                                            .lineLimit(1)
                                        if let line = hit.line {
                                            Text(":\(line)")
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(Theme.textFaint)
                                        }
                                        Spacer()
                                    }
                                    if let snippet = hit.text, !snippet.isEmpty {
                                        Text(snippet.trimmingCharacters(in: .whitespaces))
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(Theme.textDim)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Theme.surface.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                                .padding(.horizontal, 10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .background(Theme.bg)
        .task(id: action?.id) {
            await runSearch()
        }
    }

    private func runSearch() async {
        guard let action, case .searchCode(let project, let query, let path, let tool) = action.payload else { return }
        queryText = query
        scopePath = path
        toolLabel = tool
        results = []

        guard let pid = project ?? app.activeProjectId, !query.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }

        let mode = (tool.lowercased().contains("glob") || tool.lowercased().contains("find")) ? "name" : "content"
        var q: [String: String?] = ["q": query, "mode": mode, "limit": "60"]
        if let path, !path.isEmpty {
            if let loc = app.locate(path), loc.project.id == pid { q["folder"] = loc.rel }
            else if !path.hasPrefix("/") { q["folder"] = path }
        }
        if let resp = try? await app.client.get("/api/projects/\(pid.pathSegment)/search", q, as: SearchAPIResponse.self) {
            results = resp.results ?? resp.matches ?? []
        }
    }
}
