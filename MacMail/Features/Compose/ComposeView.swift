import MailCore
import MailStorage
import SwiftUI
import UniformTypeIdentifiers

struct ComposeView: View {
    @Environment(ComposeStore.self) private var store
    @Environment(LinkedAccounts.self) private var linked
    @Environment(\.dismissWindow) private var dismissWindow
    let id: UUID

    var body: some View {
        if let message = store.messages.first(where: { $0.id == id }) {
            ComposeEditor(draft: message, store: store) {
                dismissWindow(id: "compose", value: id)
            }
        } else {
            ContentUnavailableView("Draft unavailable", systemImage: "envelope")
        }
    }
}

private struct ComposeEditor: View {
    @Bindable var store: ComposeStore
    @Environment(LinkedAccounts.self) private var linked
    @Environment(IdentityStore.self) private var identities
    @Environment(AssistantProvider.self) private var assistantProvider
    @State var draft: MailDraft
    let close: () -> Void
    private enum Field: Hashable { case to, cc, bcc, body }
    @FocusState private var focusedField: Field?
    @State private var showCopies: Bool
    @State private var formatting = false
    @State private var selectingFiles = false
    @State private var scheduling = false
    @State private var scheduledDate = Date.now.addingTimeInterval(3600)
    @State private var discard = false
    @State private var confirmEmptySubject = false
    @State private var pendingDate: Date?
    @State private var issue: String?
    @State private var selection = AttributedTextSelection()
    @State private var chooseLanguage = false
    @State private var language = ""
    @State private var aiWorking = false
    @State private var sending = false
    @State private var suggestion: String?
    @State private var originalText = ""
    @State private var showLink = false
    @State private var linkName = ""
    @State private var linkAddress = ""
    @AppStorage("composeSignature") private var signature = ""
    @State private var editSignature = false
    @State private var templateText = ""
    @AppStorage("composeTemplate") private var savedTemplate = ""
    @State private var editTemplate = false

    init(draft: MailDraft, store: ComposeStore, close: @escaping () -> Void) {
        self.store = store
        _draft = State(initialValue: draft)
        _showCopies = State(initialValue: !draft.cc.isEmpty || !draft.bcc.isEmpty)
        self.close = close
    }

    private var editorTitle: String {
        if draft.queuedFor != nil { return "Local outbox" }
        switch draft.kind {
        case .forward: return "Forward Message"
        case .reply: return "Reply"
        case nil: return "New Message"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: draft.kind == .forward ? "arrowshape.turn.up.right" : "square.and.pencil")
                    .font(.headline).foregroundStyle(Color.accentColor).frame(width: 32, height: 32)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                Text(editorTitle).font(.title3.weight(.semibold))
                Spacer()
                Button { exportMessage() } label: { Image(systemName: "square.and.arrow.up") }
                    .help("Export email (.eml)").accessibilityLabel("Export email")
                if draft.queuedFor == nil {
                    Button("Save & Close") { if save() { close() } }
                    Button(role: .destructive) { discard = true } label: { Image(systemName: "trash") }
                        .help("Discard draft")
                }
            }.padding(16)
            Divider()
            if let due = draft.queuedFor {
                Label("Local outbox · " + due.formatted(), systemImage: "tray.full")
                    .font(.callout).padding()
                Text("This sample account stores messages on this Mac.").foregroundStyle(.secondary).padding(.horizontal)
                Button("Return to drafts") { draft.queuedFor = nil }.padding()
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    fieldLabel("From")
                    SenderPicker(options: fromOptions,
                                 selection: fromSelection)
                    Spacer()
                    Button(showCopies ? "Hide Cc/Bcc" : "Cc/Bcc") { showCopies.toggle() }
                        .buttonStyle(.borderless)
                }
                Divider()
                addressField("To", $draft.to, .to)
                if showCopies {
                    addressField("Cc", $draft.cc, .cc)
                    addressField("Bcc", $draft.bcc, .bcc)
                }
                Divider()
                HStack {
                    fieldLabel("Subject")
                    TextField("Add a subject", text: $draft.subject)
                        .font(.body.weight(.semibold)).textFieldStyle(.plain).accessibilityLabel("Subject")
                }
            }.padding(.horizontal, 20).padding(.vertical, 12).disabled(draft.queuedFor != nil)
            TextEditor(text: $draft.body, selection: $selection)
                .focused($focusedField, equals: .body)
                .textInputFormattingControlVisibility(formatting ? .visible : .automatic, for: .accessoryBar)
                .scrollContentBackground(.hidden)
                .font(.body).padding(16).accessibilityLabel("Message body")
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .topLeading) {
                    if draft.body.characters.isEmpty {
                        Text("Write your message…").foregroundStyle(.tertiary).padding(20)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.09)) }
                .padding(.horizontal, 12).padding(.bottom, 8)
                .disabled(draft.queuedFor != nil)
            if !draft.attachments.isEmpty { attachmentList }
            if let issue { Text(issue).font(.callout).foregroundStyle(.red).padding(.horizontal) }
            if draft.queuedFor == nil { toolbar }
        }
        .frame(minWidth: 560, minHeight: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            guard draft.queuedFor == nil else { return }
            focusedField = draft.to.isEmpty ? .to : .body
        }
        .onChange(of: draft) { _, _ in _ = save() }
        .fileImporter(isPresented: $selectingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): add(urls)
            case .failure(let error): issue = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard draft.queuedFor == nil else { return false }
            add(urls); return true
        }
        .alert("Discard this draft?", isPresented: $discard) {
            Button("Discard", role: .destructive) {
                do { try store.discard(draft.id); close() } catch { issue = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Queue without a subject?", isPresented: $confirmEmptySubject) {
            Button(linked.accounts.contains(where: { $0.id == draft.account }) ? "Send" : "Queue") { queue(pendingDate ?? .now) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { suggestion != nil }, set: { if !$0 { suggestion = nil } })) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Suggested text").font(.headline)
                ScrollView { Text(suggestion ?? "").textSelection(.enabled) }
                HStack {
                    Button("Cancel") { suggestion = nil }
                    Button("Use suggestion") {
                        draft.body = AttributedString(suggestion ?? ""); suggestion = nil
                    }.disabled(String(draft.body.characters) != originalText || draft.queuedFor != nil)
                }
            }.padding(24).frame(width: 440, height: 320)
        }
    }

    /// From options: every linked account plus the current draft account's
    /// alias identities (ACC-04).
    private var fromOptions: [SenderOption] {
        var options = linked.accounts.map(SenderOption.init(account:))
        if let account = linked.accounts.first(where: { $0.id == draft.account }),
           let aliases = identities.identitiesByAccount[account.id] {
            options += aliases.map { SenderOption(identity: $0, account: account) }
        }
        return options
    }

    /// Selection by option id: an alias is picked when its address matches
    /// the draft's explicit From; picking an option writes the owning
    /// account into draft.account and the address into draft.from, so the
    /// send path keeps resolving an account (ACC-04).
    private var fromSelection: Binding<String> {
        Binding(
            get: {
                fromOptions.first { $0.isAlias && $0.address.caseInsensitiveCompare(draft.from) == .orderedSame }?.id ?? draft.account
            },
            set: { newID in
                guard let option = fromOptions.first(where: { $0.id == newID }) else { return }
                draft.account = option.accountID
                draft.from = option.address
            })
    }

    private func fieldLabel(_ label: String) -> some View {
        Text(label).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
    }

    private func addressField(_ label: String, _ text: Binding<String>, _ field: Field) -> some View {
        HStack {
            fieldLabel(label)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Add recipients", text: text).textFieldStyle(.plain)
                    .focused($focusedField, equals: field)
                    .accessibilityLabel(label).help("Separate addresses with commas or semicolons")
                    .onChange(of: lastRecipientFragment(in: text.wrappedValue)) { _, fragment in
                        store.updateSuggestions(for: fragment, accountID: draft.account)
                    }
                if !store.addressSuggestions.isEmpty && focusedField == field {
                    suggestionList(text)
                }
            }
        }
    }

    /// Only the address being typed suggests — completed ones are already valid.
    private func lastRecipientFragment(in text: String) -> String {
        text.split(whereSeparator: { $0 == "," || $0 == ";" }).last.map(String.init) ?? text
    }

    private func suggestionList(_ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(store.addressSuggestions) { suggestion in
                Button {
                    text.wrappedValue = completeRecipient(in: text.wrappedValue, with: suggestion)
                    store.clearSuggestions()
                } label: {
                    HStack {
                        Text(suggestion.displayName?.isEmpty == false ? suggestion.displayName! : suggestion.normalizedAddress)
                            .font(.callout)
                        Spacer()
                        Text(suggestion.normalizedAddress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 3)
                .accessibilityLabel("Use " + suggestion.normalizedAddress)
            }
        }
        .padding(.vertical, 4)
    }

    private func completeRecipient(in text: String, with suggestion: AddressRecord) -> String {
        let separator = text.contains(",") ? ", " : ""
        let trimmed = text.contains(",")
            ? text.split(separator: ",").dropLast().map(String.init).joined(separator: ",") + separator
            : ""
        let display = suggestion.displayName?.isEmpty == false ? "\(suggestion.displayName!) <\(suggestion.normalizedAddress)>" : suggestion.normalizedAddress
        return trimmed + display
    }

    private var attachmentList: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(draft.attachments) { attachment in
                    HStack {
                        Image(systemName: "paperclip")
                        Text(attachment.name).lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.bytes), countStyle: .file)).foregroundStyle(.secondary)
                        if draft.queuedFor == nil {
                            Button { remove(attachment) } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.plain).accessibilityLabel("Remove " + attachment.name)
                        }
                    }.font(.caption).padding(7).background(.quaternary, in: Capsule())
                }
            }.padding(.horizontal)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button { selectingFiles = true } label: { Image(systemName: "paperclip") }.help("Attach files")
            Button { formatting.toggle() } label: { Image(systemName: "textformat") }.help("Text formatting")
            Button { showLink = true } label: { Image(systemName: "link") }.help("Insert link")
                .popover(isPresented: $showLink) {
                    VStack {
                        TextField("Link text", text: $linkName)
                        TextField("https://", text: $linkAddress)
                        Button("Insert link") {
                            guard let url = URL(string: linkAddress), ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else {
                                issue = "Use an https, http, or mailto link."; showLink = false; return
                            }
                            var text = AttributedString(linkName.isEmpty ? linkAddress : linkName)
                            text.link = url
                            insert(text); showLink = false; linkName = ""; linkAddress = ""
                        }
                    }.padding().frame(width: 280)
                }
            Menu {
                Button("Insert template") { insert(AttributedString(savedTemplate.replacingOccurrences(of: "{{recipient}}", with: draft.to).replacingOccurrences(of: "{{subject}}", with: draft.subject))) }
                    .keyboardShortcut("t", modifiers: .control).disabled(savedTemplate.isEmpty)
                Button("Edit template…") { templateText = savedTemplate; editTemplate = true }
                Divider()
                Button("Insert signature") { insert(AttributedString("\n\n" + signature)) }.disabled(signature.isEmpty)
                Button("Edit signature…") { editSignature = true }
            } label: { Image(systemName: "text.badge.plus") }.help("Templates and signature")
            .popover(isPresented: $editTemplate) {
                VStack { Text("Reply template").font(.headline); Text("Use {{recipient}} and {{subject}} for message details.").font(.caption); TextEditor(text: $templateText)
                    Button("Save template") { savedTemplate = templateText; editTemplate = false }
                }.padding().frame(width: 300, height: 190)
            }
            .popover(isPresented: $editSignature) {
                VStack { Text("Signature").font(.headline); TextEditor(text: $signature)
                    Button("Done") { editSignature = false }
                }.padding().frame(width: 300, height: 190)
            }
            Menu {
                Section(assistantProvider.settings.disclosure) {
                    ForEach(["Polish wording", "Make shorter", "Draft from notes"], id: \.self) { instruction in
                        Button(instruction) { Task { await rewrite(instruction) } }
                    }
                    Button("Translate…") { chooseLanguage = true }
                }
            } label: { Image(systemName: "sparkles") }
            .popover(isPresented: $chooseLanguage) {
                VStack {
                    TextField("Target language", text: $language)
                    Button("Translate") {
                        chooseLanguage = false
                        Task { await rewrite("Translate the email into " + language) }
                    }.disabled(language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding().frame(width: 240)
            }
            .help("AI writing tools — \(assistantProvider.settings.disclosure)").disabled(aiWorking || draft.body.characters.isEmpty)
            Spacer()
            // RCP-01: per-message read-receipt request, off by default.
            Button {
                draft.requestReadReceipt = !(draft.requestReadReceipt ?? false)
            } label: {
                Image(systemName: draft.requestReadReceipt == true ? "arrowshape.turn.up.right.badge.clock.fill" : "arrowshape.turn.up.right.badge.clock")
            }
            .help(draft.requestReadReceipt == true
                  ? "Read receipt requested for this message"
                  : "Request a read receipt for this message")
            Button { scheduling = true } label: { Image(systemName: "clock") }.help("Queue for later")
                .popover(isPresented: $scheduling) {
                    VStack {
                        DatePicker("Queue for", selection: $scheduledDate, in: Date.now...)
                        Button("Schedule locally") { scheduling = false; prepareQueue(scheduledDate) }
                    }.padding()
                }
            Button(linked.accounts.contains(where: { $0.id == draft.account }) ? "Send" : "Queue locally", systemImage: "paperplane.fill") { prepareQueue(.now) }
                .buttonStyle(.glassProminent).tint(.blue).keyboardShortcut(.return, modifiers: .command)
                .disabled(sending).overlay { if sending { ProgressView().controlSize(.small) } }
        }.buttonStyle(.glass).controlSize(.small).padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
    }

    private func exportMessage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
        panel.nameFieldStringValue = draft.title.replacingOccurrences(of: "/", with: "-") + ".eml"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try MailExport.write(draft, store: store, to: url) }
        catch { issue = error.localizedDescription }
    }

    private func insert(_ text: AttributedString) {
        draft.body.replaceSelection(&selection, with: text)
    }

    private func save() -> Bool {
        do { try store.save(draft); return true } catch { issue = error.localizedDescription; return false }
    }

    private func remove(_ attachment: MailAttachment) {
        let previous = draft
        draft.attachments.removeAll { $0.id == attachment.id }
        guard save() else { draft = previous; return }
        do { try FileManager.default.removeItem(at: store.file(attachment, in: draft.id).deletingLastPathComponent()) }
        catch { issue = error.localizedDescription }
    }

    private func add(_ urls: [URL]) {
        for url in urls {
            do { draft.attachments.append(try store.attach(url, to: draft.id)) }
            catch { issue = error.localizedDescription }
        }
    }

    private func prepareQueue(_ date: Date) {
        if let error = draft.recipientError { issue = error; return }
        issue = nil
        if draft.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingDate = date; confirmEmptySubject = true
        } else { queue(date) }
    }

    private func queue(_ date: Date) {
        guard linked.accounts.contains(where: { $0.id == draft.account }) else {
            draft.queuedFor = date
            if save() { close() } else { draft.queuedFor = nil }
            return
        }
        // All sends go through the durable outbox (CMP-09/10): an immediate
        // send becomes an undo-window job (SCH-01), a future date becomes a
        // scheduled job (SCH-02). The dispatcher promotes and delivers them.
        if date > .now { draft.queuedFor = date }
        if !save() { return }
        Task {
            await linked.enqueueSend(draft)
            close()
        }
    }

    private func rewrite(_ instruction: String) async {
        guard assistantProvider.assistant.isAvailable else {
            issue = assistantProvider.assistant.unavailableReason ?? "The assistant is unavailable."
            return
        }
        aiWorking = true
        defer { aiWorking = false }
        originalText = String(draft.body.characters)
        do {
            suggestion = try await assistantProvider.assistant.rewrite(originalText, instruction: instruction)
        } catch { issue = error.localizedDescription }
    }
}
