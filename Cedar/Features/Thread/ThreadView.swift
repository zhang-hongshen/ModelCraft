//
//  ThreadView.swift
//  Cedar
//
//  Created by Hongshen on 23/3/24.
//

import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftUI
import KeyboardShortcuts
import SwiftData
import AppKit
import UniformTypeIdentifiers


struct ThreadView: View {

    let thread: Thread?
    
    @Query(Project.fetch()) private var projects: [Project]
    
    @Query(ModelTask.fetchUnCompletedDownloadTask)
    private var uncompletedDownloadTasks: [ModelTask] = []
    
    @State private var draft = Message(role: .user)
    @State private var isRewinding = false
    @State private var voiceInputTask: Task<Void, Never>?
    @State private var voiceInputError: String?
    @State private var skillCommands: [ThreadCommand] = []
    @State private var selectedCommand: ThreadCommand = .compact
    @State private var composerSelectionLocation = 0
    @State private var slashCommandLocation: Int?
    @State private var projectEdition: Project?
    @State private var additionalDirectoryImporterPresented = false
    @State private var directoryError: String?
    @State private var promotedThreadID: UUID?
    @State private var requestError: String?
    @State private var tasksPopoverPresented = false
    @State private var creationsPopoverPresented = false
    @State private var rightSidebarWidth: CGFloat = 500
    @State private var dragStartSidebarWidth: CGFloat?
    @State private var isDropTargeted = false
    @AppStorage(UserDefaults.toolPermissionMode)
    private var toolPermissionMode = UserDefaultSettings.toolPermissionMode
    @Environment(\.controlActiveState) private var controlActiveState

    @Environment(GlobalStore.self) private var globalStore
    @Environment(CreationStore.self) private var creationStore
    @Environment(LocalModelStore.self) private var localModelStore
    @Environment(STTService.self) private var sttService
    
    @State private var draftThreadService = ThreadService()
    private static let minWidth: CGFloat = 270
    
    var body: some View {
        GeometryReader { geometry in
            let maxSidebarWidth = max(420, geometry.size.width * 0.62)
            let clampedSidebarWidth = min(maxSidebarWidth, max(420, rightSidebarWidth))

            HStack(spacing: 0) {
                MainView()
                    .frame(minWidth: ThreadView.minWidth, maxWidth: .infinity, minHeight: 250, maxHeight: .infinity)
                    .dropDestination(for: URL.self) { urls, _ in
                        draft.addFiles(urls)
                        return true
                    } isTargeted: {
                        isDropTargeted = $0
                    }
                    .overlay {
                        if isDropTargeted {
                            RoundedRectangle()
                                .strokeBorder(.primary, lineWidth: 2)
                                .background(.primary.opacity(0.08), in: RoundedRectangle())
                                .padding(6)
                                .allowsHitTesting(false)
                        }
                    }

                if globalStore.isInspectorPresented {
                    RightSidebarResizeDivider(
                        currentWidth: clampedSidebarWidth,
                        minWidth: 420,
                        maxWidth: maxSidebarWidth,
                        dragStartWidth: $dragStartSidebarWidth,
                        sidebarWidth: $rightSidebarWidth
                    )
                    RightSidebarView(thread: thread)
                        .frame(width: clampedSidebarWidth)
                }
            }
        }
        .toolbar(content: ToolbarItems)
            .environment(\.openURL, OpenURLAction(handler: openURL))
            .sheet(item: $projectEdition) { project in
                ProjectEdition(project: project)
                    .presentationDetents([.medium, .large])
            }
            .fileImporter(
                isPresented: $additionalDirectoryImporterPresented,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    addWorkingDirectories(urls)
                case .failure(let error):
                    if !isUserCancellation(error) {
                        directoryError = error.localizedDescription
                    }
                }
            }
            .alert("Could Not Add Folder", isPresented: Binding(
                get: { directoryError != nil },
                set: { if !$0 { directoryError = nil } }
            )) {
                Button("OK") { directoryError = nil }
            } message: {
                Text(directoryError ?? "")
            }
            .alert("Request Failed", isPresented: Binding(
                get: { requestError != nil },
                set: { if !$0 { requestError = nil } }
            )) {
                Button("OK") { requestError = nil }
            } message: {
                Text(requestError ?? "")
            }
            .onChange(of: localModelStore.models, initial: true) { _, availableModels in
                guard globalStore.selectedModel == nil else { return }
                globalStore.selectedModel = availableModels.first
            }
            .onChange(of: slashCommandLocation) {
                if slashCommandLocation != nil {
                    reloadCommands()
                }
            }
            .onChange(of: thread?.id) { oldID, newID in
                cancelVoiceInput()
                globalStore.previewURL = nil
                if case .file = globalStore.rightSidebarContent {
                    globalStore.rightSidebarContent = nil
                    globalStore.isInspectorPresented = false
                } else if let newID {
                    if let first = creationStore.threadProjects(for: newID).first {
                        if globalStore.isInspectorPresented {
                            globalStore.openCreation(first.id)
                        }
                    } else if case .creation(let openID) = globalStore.rightSidebarContent,
                              let summary = creationStore.summaries.first(where: { $0.id == openID }),
                              summary.threadID != nil && summary.threadID != newID {
                        globalStore.closeRightSidebar()
                    }
                } else {
                    globalStore.closeRightSidebar()
                }
                if let newID, promotedThreadID == newID {
                    promotedThreadID = nil
                } else {
                    promotedThreadID = nil
                    if let oldID {
                        globalStore.releaseIdleThreadService(for: oldID)
                    } else {
                        draftThreadService.additionalWorkingDirectories = []
                    }
                }
            }
            .onChange(of: completedMediaSignature, initial: true) { _, _ in
                ingestCompletedMediaMessages()
            }
            .onChange(of: activeProjectWorkingDirectory) { _, newDirectory in
                if let newDirectory {
                    activeThreadService?.removeWorkingDirectory(newDirectory)
                }
            }
            .onChange(of: globalStore.newThreadFiles, initial: true) {
                // Read from the store, not the new value, so with several windows only
                // the first takes the files.
                let files = globalStore.newThreadFiles
                guard !files.isEmpty else { return }
                globalStore.newThreadFiles = []
                draft.addFiles(files)
            }
            .onChange(of: globalStore.newThreadPrompt, initial: true) {
                guard let prompt = globalStore.newThreadPrompt else { return }
                globalStore.newThreadPrompt = nil
                if !submitMessage(content: prompt.content, files: prompt.files) {
                    // No model to send with yet; keep the request in the composer.
                    draft.content = prompt.content
                    draft.files.append(contentsOf: prompt.files)
                }
            }
            .alert("Voice Input Failed", isPresented: Binding(
                get: { voiceInputError != nil },
                set: { if !$0 { voiceInputError = nil } }
            )) {
                Button("OK") { voiceInputError = nil }
            } message: {
                Text(voiceInputError ?? "")
            }
            .onChange(of: pendingInteraction?.id) {
                if pendingInteraction != nil {
                    cancelVoiceInput()
                }
            }
            .task(id: controlActiveState == .key) {
                guard controlActiveState == .key else { return }
                for await _ in KeyboardShortcuts.events(.keyDown, for: .voiceInput) {
                    guard !Task.isCancelled, controlActiveState == .key else { return }
                    toggleVoiceInput()
                }
            }
            .onDisappear(perform: cancelVoiceInput)
    }
}

private extension ThreadView {
    
    @ViewBuilder
    func ModelPicker() -> some View {
        
        if localModelStore.models.isEmpty {
            Text("No Models Available").disabled(true)
        } else {
            ForEach(localModelStore.models) { model in
                Button {
                    globalStore.selectedModel = model
                } label: {
                    Text(model.displayName)
                    if globalStore.selectedModel == model {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
        ForEach(uncompletedDownloadTasks) { task in
            ModelTaskView(task: task).disabled(true)
        }
    }

    @ToolbarContentBuilder
    func ToolbarItems() -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Tasks", systemImage: "checklist") {
                tasksPopoverPresented.toggle()
            }
            .labelStyle(.iconOnly)
            .help("Tasks")
            .popover(isPresented: $tasksPopoverPresented, arrowEdge: .bottom) {
                TaskInspectorView(
                    thread: thread,
                    project: thread == nil ? globalStore.newThreadProject : thread?.project
                )
                .frame(width: 300, height: 320)
            }

            Button("Creations", systemImage: "square.stack.3d.up") {
                creationsPopoverPresented.toggle()
            }
            .labelStyle(.iconOnly)
            .help("Creations")
            .popover(isPresented: $creationsPopoverPresented, arrowEdge: .bottom) {
                ThreadCreationsPopover(
                    thread: thread,
                    workspaceProject: activeProject,
                    onDismiss: { creationsPopoverPresented = false }
                )
            }

            Button("Editor Sidebar", systemImage: "sidebar.right") {
                if globalStore.isInspectorPresented {
                    globalStore.closeRightSidebar()
                } else if globalStore.rightSidebarContent != nil {
                    globalStore.isInspectorPresented = true
                } else if let thread, let latest = creationStore.threadProjects(for: thread.id).first {
                    globalStore.openCreation(latest.id)
                } else if let last = globalStore.lastCreationID, creationStore.project(id: last) != nil {
                    globalStore.openCreation(last)
                } else if let preview = globalStore.previewURL {
                    globalStore.openFilePreview(preview)
                } else {
                    globalStore.isInspectorPresented = true
                }
            }
            .labelStyle(.iconOnly)
            .help("Editor Sidebar")
        }
    }

    @ViewBuilder
    func PermissionModePickerButton() -> some View {
        Menu {
            Picker("Permission Mode", selection: $toolPermissionMode) {
                ForEach(ToolPermissionMode.allCases) { mode in
                    Label {
                        Text(mode.title)
                    } icon: {
                        Image(systemName: mode.systemImage)
                    }
                    .tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: toolPermissionMode.systemImage)
                    .accessibilityHidden(true)
                Text(toolPermissionMode.title)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Choose which actions run without asking")
    }

    @ViewBuilder
    func ModelPickerButton() -> some View {
        Menu {
            ModelPicker()
        } label: {
            HStack(spacing: 4) {
                Text(globalStore.selectedModel?.displayName ?? String(localized: "Select Model"))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 160)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
    }

    
    @ViewBuilder
    func ProjectPickerButton() -> some View {
        Menu {
            if !projects.isEmpty {
                if globalStore.newThreadProject != nil {
                    Button {
                        globalStore.newThreadProject = nil
                    } label: {
                        Text("No Project")
                    }

                    Divider()
                }

                ForEach(projects) { project in
                    Button {
                        globalStore.newThreadProject = project
                    } label: {
                        Text(project.title)
                        if globalStore.newThreadProject == project {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Divider()
            }

            Button {
                projectEdition = Project()
            } label: {
                Label("New Project", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
        } label: {
            Label(
                globalStore.newThreadProject?.title ?? String(localized: "Choose Project"),
                systemImage: "folder")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
    }
    
    @ViewBuilder
    func VoiceInputButton() -> some View {
        Button(action: startVoiceInput) {
            Image(systemName: "mic")
                .font(.title3)
                .frame(width: 36, height: 36)
                .background(.quaternary, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(sttService.state != .idle)
        .help("Voice Input")
        .accessibilityLabel("Start Voice Input")
    }

    @ViewBuilder
    func VoiceInputContent() -> some View {
        HStack(spacing: 8) {
            Button(action: cancelVoiceInput) {
                Image(systemName: "xmark")
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cancel Voice Input")

            VoiceLevelView(sttService: sttService)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    func FinishVoiceInputButton() -> some View {
        Button(action: sttService.stop) {
            Image(systemName: "pause.fill")
                .font(.title3)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .frame(width: 36, height: 36)
        .disabled(sttService.state != .recording)
        .accessibilityLabel("Stop Recording and Transcribe")
    }

    @ViewBuilder
    func StopGeneratingMessageButton() -> some View {
        Button {
            Task {
                if let thread, let service = globalStore.existingThreadService(for: thread) {
                    await service.stopGenerating(thread: thread)
                }
            }
        } label: {
            Image(systemName: "stop.fill")
                .font(.title3)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .frame(width: 36, height: 36)
        .accessibilityLabel("Stop Generating")
    }
    
    @ViewBuilder
    func SubmitMessageButton() -> some View {
        Button(action: submitDraft) {
            Image(systemName: "arrow.up")
                .font(.title3)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .frame(width: 36, height: 36)
        .disabled(globalStore.selectedModel == nil || isRewinding)
        .accessibilityLabel("Send Message")
    }
    
    @ViewBuilder
    func MainView() -> some View {
        if let thread = thread {
            VStack(spacing: 0) {
                let messages = thread.conversation
                let items = ConversationContentBuilder.items(from: messages)
                let lastItemID = items.last?.id
                let bottomTransitionHeight: CGFloat = 32
                ScrollViewReader { proxy in
                    ScrollView {
                        ConversationItemsView(items: items, onRewind: rewindMessage)
                            .disabled(isRewinding)
                            .safeAreaPadding()
                            .background(SmallScrollerConfigurator())
                    }
                    .contentMargins(.leading, Layout.padding, for: .scrollContent)
                    .contentMargins(.bottom, bottomTransitionHeight, for: .scrollContent)
                    .contentMargins(0, for: .scrollIndicators)
                    .onChange(of: messages.last) {
                        scrollToBottom(proxy, lastID: lastItemID)
                    }
                    .onAppear {
                        scrollToBottom(proxy, lastID: lastItemID)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollTargetBehavior(.paging)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .frame(height: bottomTransitionHeight)
                        .mask {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: bottomTransitionHeight)
                    }
                }
                .clipped()
                ComposerView(showsProjectPicker: false)
                    .shadow(color: Color.primary.opacity(0.1), radius: 8, x: 0, y: -4)
                    .safeAreaPadding()
            }
        } else {
            NewThreadLandingView {
                ComposerView(showsProjectPicker: true)
            }
            .safeAreaPadding()
        }
    }

    @ViewBuilder
    func ComposerView(showsProjectPicker: Bool) -> some View {
        let pendingInteraction = self.pendingInteraction
        VStack(spacing: 8) {
            if isCommandPalettePresented {
                ThreadCommandPalette(
                    skillCommands: skillCommands,
                    selectedCommand: selectedCommand,
                    isEnabled: isCommandEnabled,
                    onSelect: runCommand)
            }

            if let pendingInteraction {
                UserInteractionRequestView(
                    pendingInteraction: pendingInteraction,
                    onSubmitUserInput: { answers in
                        guard self.pendingInteraction?.id == pendingInteraction.id else { return }
                        if let thread {
                            globalStore.recordActivity(for: thread.id)
                        }
                        activeThreadService?.interactionCoordinator.submitUserInput(answers)
                    },
                    onResolveApproval: { decision in
                        guard self.pendingInteraction?.id == pendingInteraction.id else { return }
                        if let thread {
                            globalStore.recordActivity(for: thread.id)
                        }
                        activeThreadService?.interactionCoordinator.resolveApproval(decision)
                    })
                .id(pendingInteraction.id)
                .background(.surface, in: RoundedRectangle())
            }

            let additionalDirectories = resolvedAdditionalDirectories()
            if !additionalDirectories.isEmpty {
                AdditionalWorkingDirectoriesBar(
                    items: additionalDirectories,
                    onRemove: removeWorkingDirectory)
                .disabled(voiceInputTask != nil || pendingInteraction != nil)
            }

            ThreadInputView(
                userInput: draft,
                skillNames: skillCommands.compactMap(\.skillName),
                placeholder: "Type Anything",
                selectionLocation: $composerSelectionLocation,
                slashCommandLocation: $slashCommandLocation,
                onCommand: handleEditorCommand,
                isVoiceInputActive: voiceInputTask != nil,
                voiceContent: { VoiceInputContent() },
                trailing: {
                    if voiceInputTask != nil {
                        FinishVoiceInputButton()
                    } else if isCompacting && !isRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else if draft.files.isEmpty, draft.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if isRunning {
                            StopGeneratingMessageButton()
                        } else {
                            VoiceInputButton()
                        }
                    } else {
                        SubmitMessageButton()
                    }
                }
            )
            .onKeyPress(
                keys: [.upArrow, .downArrow, .return, .escape],
                phases: [.down, .repeat],
                action: handleCommandKeyPress)

            HStack(spacing: 12) {
                if showsProjectPicker {
                    ProjectPickerButton()
                }
                PermissionModePickerButton()
                Spacer(minLength: 0)
                if let thread, let model = globalStore.selectedModel, model.contextWindow > 0 {
                    ContextWindowUsageView(thread: thread, model: model)
                }
                ModelPickerButton()
            }
            .disabled(voiceInputTask != nil || pendingInteraction != nil)
            .padding(.horizontal, 12)
        }
    }
}

private struct NewThreadLandingView<Composer: View>: View {

    @ViewBuilder let composer: Composer

    var body: some View {
        VStack(spacing: 24) {
            Text("How can I help you today?")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)

            composer
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SmallScrollerConfigurator: NSViewRepresentable {

    func makeNSView(context: Context) -> ConfiguratorView {
        ConfiguratorView()
    }

    func updateNSView(_ nsView: ConfiguratorView, context: Context) {
        nsView.configureScroller()
    }

    final class ConfiguratorView: NSView {

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureScroller()
        }

        func configureScroller() {
            enclosingScrollView?.verticalScroller?.controlSize = .small
        }
    }
}

private extension ThreadView {

    var activeThreadService: ThreadService? {
        guard let thread else { return draftThreadService }
        return globalStore.existingThreadService(for: thread)
    }

    var isRunning: Bool {
        activeThreadService?.isRunning ?? false
    }

    var isCompacting: Bool {
        activeThreadService?.isCompacting ?? false
    }

    var pendingInteraction: UserInteractionCoordinator.PendingInteraction? {
        activeThreadService?.interactionCoordinator.pendingInteraction
    }

    var additionalWorkingDirectories: [URL] {
        activeThreadService?.additionalWorkingDirectories ?? []
    }

    func mutableThreadService() -> ThreadService {
        guard let thread else { return draftThreadService }
        return globalStore.threadService(for: thread)
    }

    var isCommandPalettePresented: Bool {
        voiceInputTask == nil && slashCommandLocation != nil
    }

    var commands: [ThreadCommand] {
        ThreadCommand.builtInCommands + skillCommands
    }

    func isCommandEnabled(_ command: ThreadCommand) -> Bool {
        switch command {
        case .compact:
            return thread?.messages.isEmpty == false
                && globalStore.selectedModel != nil
                && !isRunning
                && !isCompacting
        case .addDir, .skill:
            return true
        }
    }

    func reloadCommands() {
        SkillManager.shared.loadSkills()
        skillCommands = SkillManager.shared.skills.values
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { .skill(name: $0.name, description: $0.description) }
        selectedCommand = commands.first(where: isCommandEnabled) ?? .compact
    }

    func handleCommandKeyPress(_ keyPress: KeyPress) -> KeyPress.Result {
        let command: ThreadComposerCommand
        switch keyPress.key {
        case .upArrow:
            command = .previous
        case .downArrow:
            command = .next
        case .return:
            command = .select
        case .escape:
            command = .dismiss
        default:
            return .ignored
        }
        return handleComposerCommand(command) ? .handled : .ignored
    }

    /// Return in the text editor runs the selected palette command, or else sends the draft.
    func handleEditorCommand(_ command: ThreadComposerCommand) -> Bool {
        guard voiceInputTask == nil else { return true }
        if handleComposerCommand(command) { return true }
        guard command == .select else { return false }
        if globalStore.selectedModel != nil, !draft.content.isEmpty || !draft.files.isEmpty {
            submitDraft()
        }
        return true
    }

    func handleComposerCommand(_ command: ThreadComposerCommand) -> Bool {
        guard isCommandPalettePresented else { return false }
        switch command {
        case .previous:
            selectPreviousCommand()
        case .next:
            selectNextCommand()
        case .select:
            runCommand(selectedCommand)
        case .dismiss:
            replaceCommandSlash(with: "")
        }
        return true
    }

    func selectPreviousCommand() {
        guard let index = commands.firstIndex(of: selectedCommand) else { return }
        selectedCommand = commands[(index - 1 + commands.count) % commands.count]
    }

    func selectNextCommand() {
        guard let index = commands.firstIndex(of: selectedCommand) else { return }
        selectedCommand = commands[(index + 1) % commands.count]
    }

    func runCommand(_ command: ThreadCommand) {
        guard isCommandEnabled(command) else { return }

        switch command {
        case .compact:
            replaceCommandSlash(with: "")
            guard let model = globalStore.selectedModel,
                  let thread else {
                return
            }
            Task {
                do {
                    try await globalStore.compactContext(model: model, thread: thread)
                } catch is CancellationError {
                } catch {
                    if globalStore.isViewing(thread) {
                        requestError = error.localizedDescription
                    }
                }
            }
        case .addDir:
            replaceCommandSlash(with: "")
            additionalDirectoryImporterPresented = true
        case .skill(let name, _):
            replaceCommandSlash(with: "/\(name) ")
        }
    }

    func replaceCommandSlash(with replacement: String) {
        guard let slashCommandLocation else { return }
        let content = draft.content as NSString
        guard slashCommandLocation < content.length else { return }
        draft.content = content.replacingCharacters(
            in: NSRange(location: slashCommandLocation, length: 1),
            with: replacement)
        composerSelectionLocation = slashCommandLocation + (replacement as NSString).length
        self.slashCommandLocation = nil
    }
    
    func submitMessage(content: String, files: [URL]) -> Bool {
        guard let model = globalStore.selectedModel,
              !files.isEmpty || !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (!isCompacting || isRunning), !isRewinding else {
            return false
        }
        let activeThread = openThread()
        let message = Message(role: .user, content: content, files: files)
        let messageID = message.id
        Task {
            do {
                try await globalStore.sendMessage(
                    model: model,
                    thread: activeThread,
                    message: message
                )
            } catch is CancellationError {
                // Stopped by the user or superseded by a newer request.
            } catch {
                if globalStore.isViewing(activeThread) {
                    if draft.content.isEmpty, draft.files.isEmpty,
                       !activeThread.messages.contains(where: { $0.id == messageID }) {
                        draft.content = content
                        draft.files = files
                        composerSelectionLocation = (content as NSString).length
                    }
                    requestError = error.localizedDescription
                }
            }
        }
        return true
    }

    /// The open thread, or a new thread that becomes the open one.
    func openThread() -> Thread {
        if let thread {
            return thread
        }
        let service = draftThreadService
        let newThread = service.createThread(project: globalStore.newThreadProject)
        globalStore.registerThreadService(service, for: newThread)
        draftThreadService = ThreadService()
        promotedThreadID = newThread.id
        globalStore.currentTab = .thread(newThread)
        globalStore.newThreadProject = nil
        return newThread
    }

    var activeProject: Project? {
        thread == nil ? globalStore.newThreadProject : thread?.project
    }

    var activeProjectWorkingDirectory: URL? {
        activeProject?.workingDirectory.map(canonicalDirectoryURL)
    }

    func resolvedAdditionalDirectories() -> [AdditionalWorkingDirectoryItem] {
        let addedDirectories = additionalWorkingDirectories
        guard !addedDirectories.isEmpty else { return [] }

        var titlesByURL: [URL: String] = [:]
        for project in projects {
            guard let workingDirectory = project.workingDirectory else { continue }
            let canonical = canonicalDirectoryURL(workingDirectory)
            let trimmedTitle = project.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmedTitle.isEmpty ? canonical.lastPathComponent : trimmedTitle
            if titlesByURL[canonical] == nil {
                titlesByURL[canonical] = title
            }
        }

        return addedDirectories.map { url in
            let fallback = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            return AdditionalWorkingDirectoryItem(url: url, title: titlesByURL[url] ?? fallback)
        }
    }

    func canonicalDirectoryURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    func addWorkingDirectories(_ urls: [URL]) {
        let primary = activeProjectWorkingDirectory
        let service = mutableThreadService()
        for url in urls {
            let canonical = canonicalDirectoryURL(url)
            if canonical == primary {
                continue
            }
            do {
                try service.addWorkingDirectory(canonical)
            } catch {
                directoryError = error.localizedDescription
            }
        }
    }

    func removeWorkingDirectory(_ url: URL) {
        activeThreadService?.removeWorkingDirectory(url)
    }

    func isUserCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    func rewindMessage(_ message: Message) {
        guard let thread, !isRewinding, !isCompacting else { return }
        isRewinding = true
        Task {
            defer { isRewinding = false }
            do {
                let service = globalStore.threadService(for: thread)
                guard let restoredDraft = try await service.rewindMessage(thread: thread, message: message)
                else { return }
                globalStore.recordActivity(for: thread.id)
                draft = restoredDraft
                composerSelectionLocation = (draft.content as NSString).length
                slashCommandLocation = nil
            } catch {
                if globalStore.isViewing(thread) {
                    requestError = error.localizedDescription
                }
            }
        }
    }

    func submitDraft() {
        guard voiceInputTask == nil else { return }
        if !submitMessage(content: draft.content, files: draft.files) {
            return
        }
        clearDraft()
    }

    /// Starts recording, or stops a recording so it is transcribed into the draft.
    func toggleVoiceInput() {
        if voiceInputTask == nil {
            startVoiceInput()
        } else if sttService.state == .recording {
            sttService.stop()
        }
    }

    /// Records until stopped and inserts the transcript into the draft at the cursor, where
    /// it can be edited before sending.
    func startVoiceInput() {
        guard voiceInputTask == nil, sttService.state == .idle,
              !isCompacting, !isRewinding,
              pendingInteraction == nil else { return }
        voiceInputTask = Task {
            defer { voiceInputTask = nil }
            do {
                let text = try await sttService.record()
                try Task.checkCancellation()
                if !text.isEmpty {
                    insertIntoDraft(text)
                }
            } catch is CancellationError {
                // Cancelled by the user or by leaving the view.
            } catch {
                guard !Task.isCancelled else { return }
                voiceInputError = error.localizedDescription
            }
        }
    }

    /// Discards the recording; cancelling the task stops it.
    func cancelVoiceInput() {
        voiceInputTask?.cancel()
        if voiceInputTask != nil { sttService.cancel() }
    }

    func insertIntoDraft(_ text: String) {
        let content = draft.content as NSString
        let location = min(composerSelectionLocation, content.length)
        draft.content = content.replacingCharacters(in: NSRange(location: location, length: 0), with: text)
        composerSelectionLocation = location + (text as NSString).length
    }
    
    func clearDraft() {
        draft.content = ""
        draft.files = []
        composerSelectionLocation = 0
        slashCommandLocation = nil
    }

    func openURL(_ url: URL) -> OpenURLAction.Result {
        let path: String
        if let requestedPath = FilePreviewLink.path(from: url) {
            path = requestedPath
        } else if url.isFileURL {
            path = url.path
        } else if url.scheme == nil {
            path = url.relativePath
        } else {
            return .systemAction
        }

        guard let url = resolvedPreviewURL(for: path) else {
            return .discarded
        }

        globalStore.openFilePreview(url)
        return .handled
    }

    var completedMediaSignature: String {
        guard let thread else { return "" }
        return thread.conversation
            .filter { msg in
                guard msg.toolCallStatus == .completed, let name = msg.toolCall?.function.name else { return false }
                return name == ToolNames.textToImage || name == ToolNames.textToVideo || name == "text_to_audio"
            }
            .map { $0.id.uuidString }
            .joined(separator: ",")
    }

    func ingestCompletedMediaMessages() {
        guard let thread else { return }
        let isLive = globalStore.isViewing(thread)
        for message in thread.conversation {
            guard message.toolCallStatus == .completed,
                  let name = message.toolCall?.function.name,
                  name == ToolNames.textToImage || name == ToolNames.textToVideo || name == "text_to_audio" else {
                continue
            }
            let alreadyTracked = creationStore.summary(forSourceMessageID: message.id) != nil
            if !alreadyTracked {
                _ = creationStore.ingestCompletedToolMessage(
                    message,
                    autoOpen: isLive && (name == ToolNames.textToImage || name == ToolNames.textToVideo)
                )
            }
        }
    }

    func resolvedPreviewURL(for path: String) -> URL? {
        guard let thread else { return nil }
        let baseURL = thread.project?.workingDirectory ?? thread.directory
        let url = URL(
            fileURLWithPath: (path as NSString).expandingTildeInPath,
            relativeTo: baseURL
        )
        .standardizedFileURL
        .resolvingSymlinksInPath()

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }

        guard let project = thread.project else {
            return url
        }

        let roots = [project.workingDirectory, thread.directory, ResourceStore.directory, creationStore.rootDirectory].compactMap { $0 }
            + project.resources
            + additionalWorkingDirectories
            + projects.compactMap(\.workingDirectory)
            + projects.flatMap(\.resources)
        guard roots.contains(where: { contains(url, root: $0) }) else {
            return nil
        }
        return url
    }

    func contains(_ candidate: URL, root: URL) -> Bool {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        if candidate == root {
            return true
        }

        let values = try? root.resourceValues(forKeys: [.isDirectoryKey])
        return values?.isDirectory == true
            && candidate.pathComponents.starts(with: root.pathComponents)
    }
    
    func scrollToBottom(_ proxy: ScrollViewProxy, lastID: ConversationContentItem.ID?) {
        guard let lastID else { return }
        withAnimation {
            proxy.scrollTo(lastID, anchor: .bottom)
        }
    }
}

private struct AdditionalWorkingDirectoryItem: Identifiable, Equatable {
    let url: URL
    let title: String

    var id: URL { url }
}

private struct AdditionalWorkingDirectoriesBar: View {

    let items: [AdditionalWorkingDirectoryItem]
    let onRemove: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(items) { item in
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(verbatim: item.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 200, alignment: .leading)
                        Button {
                            onRemove(item.url)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(item.title)")
                    }
                    .font(.callout)
                    .padding(.vertical, 4)
                    .padding(.horizontal, 10)
                    .background(.surface, in: Capsule())
                    .overlay {
                        Capsule()
                            .stroke(.separator)
                    }
                    .help(item.url.path)
                }
            }
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }
}

private enum ThreadCommand: Identifiable, Equatable {
    case compact
    case addDir
    case skill(name: String, description: String)

    static let builtInCommands: [ThreadCommand] = [.compact, .addDir]

    var id: String {
        switch self {
        case .compact:
            "command:compact"
        case .addDir:
            "command:add-dir"
        case .skill(let name, _):
            "skill:\(name)"
        }
    }

    var title: String {
        switch self {
        case .compact:
            "/compact"
        case .addDir:
            "/add-dir"
        case .skill(let name, _):
            "/\(name)"
        }
    }

    var icon: String {
        switch self {
        case .compact:
            "arrow.down.right.and.arrow.up.left"
        case .addDir:
            "folder.badge.plus"
        case .skill:
            "cube"
        }
    }

    var skillName: String? {
        switch self {
        case .compact, .addDir:
            nil
        case .skill(let name, _):
            name
        }
    }
}

private struct ThreadCommandPalette: View {

    let skillCommands: [ThreadCommand]
    let selectedCommand: ThreadCommand
    let isEnabled: (ThreadCommand) -> Bool
    let onSelect: (ThreadCommand) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            ThreadCommandPaletteContent(
                skillCommands: skillCommands,
                selectedCommand: selectedCommand,
                isEnabled: isEnabled,
                onSelect: onSelect)

            ScrollViewReader { proxy in
                ScrollView {
                    ThreadCommandPaletteContent(
                        skillCommands: skillCommands,
                        selectedCommand: selectedCommand,
                        isEnabled: isEnabled,
                        onSelect: onSelect)
                }
                .onChange(of: selectedCommand) {
                    proxy.scrollTo(selectedCommand.id, anchor: .center)
                }
            }
        }
        .frame(maxHeight: 320)
        .padding(6)
        .background(.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator)
        }
    }
}

private struct ThreadCommandPaletteContent: View {

    let skillCommands: [ThreadCommand]
    let selectedCommand: ThreadCommand
    let isEnabled: (ThreadCommand) -> Bool
    let onSelect: (ThreadCommand) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ThreadCommandSection(
                commands: ThreadCommand.builtInCommands,
                selectedCommand: selectedCommand,
                isEnabled: isEnabled,
                onSelect: onSelect)

            if !skillCommands.isEmpty {
                Text("Skills")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 4)

                ThreadCommandSection(
                    commands: skillCommands,
                    selectedCommand: selectedCommand,
                    isEnabled: isEnabled,
                    onSelect: onSelect)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ThreadCommandSection: View {

    let commands: [ThreadCommand]
    let selectedCommand: ThreadCommand
    let isEnabled: (ThreadCommand) -> Bool
    let onSelect: (ThreadCommand) -> Void

    var body: some View {
        VStack(spacing: 2) {
            ForEach(commands) { command in
                Button {
                    onSelect(command)
                } label: {
                    ThreadCommandRow(
                        command: command,
                        isSelected: selectedCommand == command)
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled(command))
                .id(command.id)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ThreadCommandRow: View {

    let command: ThreadCommand
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: command.icon)
                .frame(width: 18)
                .foregroundStyle(.secondary)

            Text(command.title)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            switch command {
            case .compact:
                Text(
                    "Compress conversation history to free context space.",
                    comment: "Description of the slash command that manually compacts thread context.")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
            case .addDir:
                Text(
                    "Add a working folder for this chat.",
                    comment: "Description of the slash command that adds an extra writable working folder to the chat.")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
            case .skill(_, let description):
                Text(description)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isSelected ? Color.primary.opacity(0.14) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct UserInteractionRequestView: View {

    let pendingInteraction: UserInteractionCoordinator.PendingInteraction
    let onSubmitUserInput: ([UserInputAnswer]) -> Void
    let onResolveApproval: (ToolApprovalDecision) -> Void

    var body: some View {
        VStack {
            switch pendingInteraction {
            case .userInput(let pendingUserInput):
                UserInputRequestView(
                    pendingUserInput: pendingUserInput,
                    onConfirm: onSubmitUserInput)
                    // A new request starts on its first page with empty answers.
                    .id(pendingUserInput.id)
            case .approval(let pendingApproval):
                ToolApprovalRequestView(
                    request: pendingApproval.request,
                    onResolve: onResolveApproval)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UserInputRequestView: View {

    let pendingUserInput: UserInteractionCoordinator.PendingUserInput
    let onConfirm: ([UserInputAnswer]) -> Void

    @State private var form = UserInputFormModel()
    @State private var fileImporterPresented = false
    @State private var importingFieldID: String?
    @State private var fileImportError: String?

    /// The position of the question on screen.
    @State private var page = 0

    private var fields: [UserInputField] {
        pendingUserInput.request.fields
    }

    var body: some View {
        let field = fields[page]
        let isLastPage = page == fields.count - 1
        VStack(alignment: .leading, spacing: 12) {
            if fields.count > 1 {
                Text(verbatim: "\(page + 1) / \(fields.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            UserInputFieldView(
                field: field,
                form: form,
                onChooseFiles: presentFileImporter)
                .id(field.id)

            if let fileImportError {
                Text(fileImportError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                if page > 0 {
                    Button("Back") {
                        page -= 1
                    }
                }
                Spacer()
                Button("Skip") {
                    form.clear(field.id)
                    goForward()
                }
                Button(isLastPage ? LocalizedStringKey("Confirm") : LocalizedStringKey("Next")) {
                    goForward()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!form.hasAnswer(for: field))
            }
        }
        .padding()
        .fileImporter(
            isPresented: $fileImporterPresented,
            allowedContentTypes: importerContentTypes,
            allowsMultipleSelection: importerAllowsMultipleSelection
        ) { result in
            guard let importingFieldID else { return }
            switch result {
            case .success(let urls):
                form.setFiles(urls, for: importingFieldID)
                fileImportError = nil
            case .failure(let error):
                fileImportError = error.localizedDescription
            }
            self.importingFieldID = nil
        }
    }

    /// Shows the next question, or sends every answer after the last one.
    /// A skipped question is sent with no values.
    private func goForward() {
        if page < fields.count - 1 {
            page += 1
        } else {
            onConfirm(form.answers(for: fields))
        }
    }

    private var importingField: UserInputField? {
        fields.first { $0.id == importingFieldID }
    }

    private var importerContentTypes: [UTType] {
        importingField?.type == .directory ? [.folder] : [.item]
    }

    private var importerAllowsMultipleSelection: Bool {
        importingField?.allowsMultipleSelection == true
    }

    private func presentFileImporter(_ field: UserInputField) {
        importingFieldID = field.id
        fileImporterPresented = true
    }
}

private struct UserInputFieldView: View {

    let field: UserInputField
    let form: UserInputFormModel
    let onChooseFiles: (UserInputField) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(field.label)
                    .font(.headline)
                if let description = field.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            switch field.type {
            case .singleChoice, .multipleChoice:
                UserInputChoiceFieldView(field: field, form: form)
            case .text:
                UserInputTextFieldView(field: field, form: form, isMultiline: false)
            case .multilineText:
                UserInputTextFieldView(field: field, form: form, isMultiline: true)
            case .file, .directory:
                UserInputFileFieldView(
                    field: field,
                    selectedURLs: form.files(for: field.id),
                    onChoose: { onChooseFiles(field) })
            }
        }
    }
}

private struct UserInputChoiceFieldView: View {

    let field: UserInputField
    let form: UserInputFormModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(field.options ?? []) { option in
                Button {
                    form.select(option.id, in: field)
                } label: {
                    UserInputOptionLabel(
                        option: option,
                        selectionType: field.type,
                        isSelected: form.isSelected(option.id, in: field.id),
                        isRecommended: field.recommendedOptionID == option.id)
                }
                .buttonStyle(.plain)
            }

            if field.allowsCustomAnswer == true {
                Button {
                    form.selectCustomAnswer(in: field.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: form.isCustom(field.id) ? "largecircle.fill.circle" : "circle")
                        Text("Custom")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if form.isCustom(field.id) {
                    UserInputTextFieldView(field: field, form: form, isMultiline: false)
                }
            }
        }
    }
}

private struct UserInputTextFieldView: View {

    let field: UserInputField
    let form: UserInputFormModel
    let isMultiline: Bool

    var body: some View {
        @Bindable var form = form
        TextField(
            field.placeholder ?? String(localized: "Enter your answer"),
            text: $form[textFor: field.id],
            axis: .vertical)
        .lineLimit(isMultiline ? 3...8 : 1...1)
        .textFieldStyle(.roundedBorder)
    }
}

private struct UserInputFileFieldView: View {

    let field: UserInputField
    let selectedURLs: [URL]
    let onChoose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(selectedURLs, id: \.self) { url in
                Label(url.lastPathComponent, systemImage: field.type == .directory ? "folder" : "doc")
                    .font(.caption)
            }

            Button(action: onChoose) {
                Text(pickerTitle)
            }
        }
    }

    private var pickerTitle: LocalizedStringResource {
        switch (field.type, field.allowsMultipleSelection == true) {
        case (.directory, true): "Choose Folders"
        case (.directory, false): "Choose Folder"
        case (.file, true): "Choose Files"
        default: "Choose File"
        }
    }
}

private struct UserInputOptionLabel: View {

    let option: UserInputOption
    let selectionType: UserInputFieldType
    let isSelected: Bool
    let isRecommended: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: selectionImageName)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(option.label)
                    if isRecommended {
                        Text("Recommended")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let description = option.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var selectionImageName: String {
        switch selectionType {
        case .multipleChoice:
            isSelected ? "checkmark.square.fill" : "square"
        default:
            isSelected ? "largecircle.fill.circle" : "circle"
        }
    }
}

private struct ToolApprovalRequestView: View {

    let request: ToolApprovalRequest
    let onResolve: (ToolApprovalDecision) -> Void

    @State private var detailHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Allow this action?")
                .font(.headline)

            HStack(spacing: 6) {
                if let connector = Connector(toolName: request.toolName) {
                    Image(connector.iconName)
                        .resizable()
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                }
                Text(request.title)
            }
            if let detail = request.detail, !detail.isEmpty {
                // Show the whole command, patch, or script so the user knows what runs, but
                // scroll a long one instead of letting it push the buttons off screen.
                ScrollView {
                    Text(verbatim: detail)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            detailHeight = height
                        }
                }
                .frame(height: min(detailHeight, 240))
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

                if request.toolName == ToolNames.runAppleScript {
                    if detail.localizedCaseInsensitiveContains("do shell script") {
                        Label(
                            "This script can run shell commands with Cedar's permissions.",
                            systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if request.isDestructive {
                Label(
                    "This action modifies or deletes data and cannot be undone.",
                    systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                Button("Deny") {
                    onResolve(.deny)
                }
                Button("Allow Once") {
                    onResolve(.allowOnce)
                }
                .buttonStyle(.borderedProminent)
                if request.allowsAlways {
                    Button("Always Allow") {
                        onResolve(.alwaysAllow)
                    }
                }
            }
        }
        .padding()
    }
}

@MainActor
@Observable
private final class UserInputFormModel {

    private var selectedOptionIDs: [String: Set<String>] = [:]
    private var customFieldIDs: Set<String> = []
    private var textAnswers: [String: String] = [:]
    private var selectedFiles: [String: [URL]] = [:]

    subscript(textFor fieldID: String) -> String {
        get { textAnswers[fieldID] ?? "" }
        set { textAnswers[fieldID] = newValue }
    }

    func select(_ optionID: String, in field: UserInputField) {
        customFieldIDs.remove(field.id)
        if field.type == .multipleChoice {
            var selections = selectedOptionIDs[field.id] ?? []
            if selections.contains(optionID) {
                selections.remove(optionID)
            } else {
                selections.insert(optionID)
            }
            selectedOptionIDs[field.id] = selections
        } else {
            selectedOptionIDs[field.id] = [optionID]
        }
    }

    func selectCustomAnswer(in fieldID: String) {
        customFieldIDs.insert(fieldID)
        selectedOptionIDs[fieldID] = []
    }

    func isSelected(_ optionID: String, in fieldID: String) -> Bool {
        !customFieldIDs.contains(fieldID)
            && selectedOptionIDs[fieldID]?.contains(optionID) == true
    }

    func isCustom(_ fieldID: String) -> Bool {
        customFieldIDs.contains(fieldID)
    }

    func setFiles(_ urls: [URL], for fieldID: String) {
        selectedFiles[fieldID] = urls
    }

    func files(for fieldID: String) -> [URL] {
        selectedFiles[fieldID] ?? []
    }

    func hasAnswer(for field: UserInputField) -> Bool {
        !values(for: field).isEmpty
    }

    /// Removes the answer of a skipped question.
    func clear(_ fieldID: String) {
        selectedOptionIDs[fieldID] = nil
        customFieldIDs.remove(fieldID)
        textAnswers[fieldID] = nil
        selectedFiles[fieldID] = nil
    }

    func answers(for fields: [UserInputField]) -> [UserInputAnswer] {
        fields.map { field in
            UserInputAnswer(fieldID: field.id, values: values(for: field))
        }
    }

    private func values(for field: UserInputField) -> [String] {
        switch field.type {
        case .singleChoice, .multipleChoice:
            if customFieldIDs.contains(field.id) {
                return trimmedText(for: field.id).map { [$0] } ?? []
            }
            let selections = selectedOptionIDs[field.id] ?? []
            return (field.options ?? []).compactMap { option in
                selections.contains(option.id) ? option.id : nil
            }
        case .text, .multilineText:
            return trimmedText(for: field.id).map { [$0] } ?? []
        case .file, .directory:
            return (selectedFiles[field.id] ?? []).map(\.path)
        }
    }

    private func trimmedText(for fieldID: String) -> String? {
        let value = (textAnswers[fieldID] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

private struct ConversationItemsView: View {

    let items: [ConversationContentItem]
    let onRewind: (Message) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(items) { item in
                switch item {
                case .message(let message):
                    MessageView(message: message, onRewind: onRewind)
                        .scrollTargetLayout()
                case .assistantTurn(let turn):
                    AssistantTurnView(turn: turn)
                        .scrollTargetLayout()
                }
            }
        }
    }
}

#if DEBUG
#Preview(traits: .preview) {
    ThreadView(thread: .preview)
        .frame(width: 760, height: 900)
}
#endif

// MARK: - Voice input

/// Samples microphone power with Robin's fast attack and slow release. Quiet input
/// settles to a static baseline; there is no synthetic idle animation.
struct VoiceLevelView: View {
    let sttService: STTService

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var levels = Array(repeating: 0.0, count: 64)

    var body: some View {
        HStack {
            if sttService.state == .recording {
                Canvas { context, size in
                    let count = min(levels.count, max(1, Int(size.width / 5)))
                    let spacing = size.width / Double(count)
                    for index in 0..<count {
                        let height = 2 + 26 * levels[levels.count - count + index]
                        let rect = CGRect(
                            x: Double(index) * spacing + (spacing - 3) / 2,
                            y: (size.height - height) / 2,
                            width: 3, height: height)
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: 1.5),
                            with: .foreground)
                    }
                }
                .accessibilityLabel("Listening")
                .task {
                    var envelope = 0.0
                    while !Task.isCancelled {
                        let input = Double(sttService.level)
                        envelope += (input - envelope) * (input > envelope ? 0.85 : 0.45)
                        if envelope < 0.01 { envelope = 0 }
                        if envelope > 0 || levels.contains(where: { $0 > 0 }) {
                            if reduceMotion {
                                levels = Array(repeating: envelope, count: levels.count)
                            } else {
                                levels.removeFirst()
                                levels.append(envelope)
                            }
                        }
                        do {
                            try await Task.sleep(for: .seconds(1.0 / 30))
                        } catch { return }
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                if sttService.state == .transcribing {
                    Text("Transcribing")
                } else {
                    Text("Microphone")
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 36)
        .accessibilityElement(children: .combine)
    }
}
