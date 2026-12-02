import FoundationModels
import MailStorage
import SwiftUI

struct SenderOption: Identifiable {
    let id: String
    /// The owning linked account used for sending. For aliases this is the
    /// account the identity belongs to, never the identity id — the send
    /// path looks up accounts by it (ACC-04).
    let accountID: String
    let name: String
    let address: String
    let symbol: String
    let tint: Color

    /// True when this option is an alias identity rather than the account's
    /// default address.
    var isAlias: Bool { id != accountID }

    static let samples = [
        Self(id: "Work", accountID: "Work", name: "Work", address: "work@example.com", symbol: "briefcase.fill", tint: .indigo),
        Self(id: "Personal", accountID: "Personal", name: "Personal", address: "personal@example.com", symbol: "person.fill", tint: .blue),
        Self(id: "Studio", accountID: "Studio", name: "Studio", address: "studio@example.com", symbol: "paintpalette.fill", tint: .orange)
    ]

    init(account: MailIdentity) {
        id = account.id
        accountID = account.id
        address = account.address
        name = account.name == account.address ? account.address.components(separatedBy: "@")[0] : account.name
        symbol = account.provider.symbol
        tint = account.setup.map { Color(accountRGB: $0.color) } ?? account.provider.tint
    }

    /// An alias identity on an account (ACC-04): its own From entry.
    init(identity: IdentityRecord, account: MailIdentity) {
        id = identity.id
        accountID = account.id
        address = identity.address
        name = identity.displayName.isEmpty ? identity.address.components(separatedBy: "@")[0] : identity.displayName
        symbol = account.provider.symbol
        tint = account.setup.map { Color(accountRGB: $0.color) } ?? account.provider.tint
    }

    private init(id: String, accountID: String, name: String, address: String, symbol: String, tint: Color) {
        self.id = id
        self.accountID = accountID
        self.name = name
        self.address = address
        self.symbol = symbol
        self.tint = tint
    }
}

struct SenderPicker: View {
    let options: [SenderOption]
    @Binding var selection: String
    @State private var showing = false
    @State private var hovered: String?
    private var selected: SenderOption? { options.first { $0.id == selection } }

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 6) {
                if let selected { badge(selected) }
                Text(selected?.name ?? "Choose sender").lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }.font(.callout.weight(.medium)).padding(.horizontal, 9).frame(height: 27)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain).help(selected?.address ?? "Choose a sending account")
        .accessibilityLabel("From").accessibilityValue(selected?.address ?? "Choose sender")
        .popover(isPresented: $showing, arrowEdge: .top) {
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }.frame(width: 255).frame(maxHeight: 330).padding(6)
                .onDisappear { hovered = nil }
        }
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(options) { option in
                Button {
                    selection = option.id
                    showing = false
                } label: {
                    HStack(spacing: 10) {
                        badge(option)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.name).fontWeight(.medium)
                            Text(option.address).font(.caption)
                                .foregroundStyle(hovered == option.id ? Color.white.opacity(0.9) : .secondary)
                        }.lineLimit(1)
                        Spacer()
                        if selection == option.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .foregroundStyle(hovered == option.id ? Color.white : .primary)
                    .background(hovered == option.id ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).onHover { inside in
                    if inside { hovered = option.id } else if hovered == option.id { hovered = nil }
                }.accessibilityAddTraits(selection == option.id ? .isSelected : [])
            }
        }
    }

    private func badge(_ option: SenderOption) -> some View {
        Image(systemName: option.symbol).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white).frame(width: 19, height: 19)
            .background(option.tint.gradient, in: RoundedRectangle(cornerRadius: 5)).accessibilityHidden(true)
    }
}

struct ReplyBar: View {
    @Binding var text: String
    @Binding var sender: String
    let options: [SenderOption]
    let recipient: String
    let context: String
    let busy: Bool
    let expand: () -> Void
    let forward: () -> Void
    let send: () -> Void

    @FocusState private var focused: Bool
    @State private var quoted = false
    @State private var assist = false
    @State private var instruction = ""
    @State private var request: Task<Void, Never>?
    @State private var suggestion = ""
    @State private var problem: String?
    @State private var original = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "arrowshape.turn.up.left.fill").foregroundStyle(Color.accentColor)
                Text(recipient).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button { quoted.toggle() } label: { Image(systemName: "quote.bubble") }
                    .foregroundStyle(quoted ? Color.accentColor : .secondary)
                    .accessibilityLabel("Toggle original message").help("Show or hide original message")
                Menu {
                    Button("Open in Composer", systemImage: "arrow.up.right.square", action: expand)
                    Button("Forward", systemImage: "arrowshape.turn.up.right", action: forward)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuIndicator(.hidden).fixedSize().accessibilityLabel("Message actions")
            }.buttonStyle(.borderless).padding(.horizontal, 13).padding(.vertical, 9)
            Divider()
            if quoted {
                ScrollView {
                    Text(context).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 72).padding(9)
                    .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 2) }
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6)).padding(9)
            }
            TextField("Write a reply…", text: $text, axis: .vertical)
                .lineLimit(2...5).textFieldStyle(.plain).focused($focused)
                .accessibilityLabel("Reply to " + recipient).padding(13)
            HStack(spacing: 8) {
                Button { assist = true } label: { Image(systemName: "sparkles") }
                    .buttonStyle(.glass).accessibilityLabel("Draft a reply").help("Draft a reply with Apple Intelligence")
                    .popover(isPresented: $assist) { assistance }
                Spacer(minLength: 0)
                SenderPicker(options: options, selection: $sender).frame(maxWidth: 116, alignment: .trailing)
                Button(action: send) {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: "paperplane.fill") }
                }.buttonStyle(.glassProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !options.contains { $0.id == sender })
                    .accessibilityLabel("Send reply").help("Send reply (⌘Return)")
            }.padding(.horizontal, 10).padding(.bottom, 9)
        }.disabled(busy)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.45))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.14)) }
            .onDisappear { request?.cancel() }
    }

    private var assistance: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Draft a reply", systemImage: "sparkles").font(.headline)
            if SystemLanguageModel.default.availability == .available {
                TextField("What would you like to say?", text: $instruction, axis: .vertical)
                    .lineLimit(2...4).disabled(request != nil)
                if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                if !suggestion.isEmpty {
                    ScrollView { Text(suggestion).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                        .frame(maxHeight: 160)
                }
                HStack {
                    Button(suggestion.isEmpty ? "Draft" : "Try again") { generate() }
                        .disabled(request != nil || instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if request != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    if !suggestion.isEmpty {
                        Button("Use draft") { text = suggestion; assist = false; focused = true }
                            .buttonStyle(.borderedProminent).disabled(request != nil || text != original)
                    }
                }
            } else {
                Text("On-device drafting requires Apple Intelligence to be enabled and ready on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.padding(16).frame(width: 294)
            .onDisappear { request?.cancel(); request = nil; suggestion = ""; problem = nil }
    }

    private func generate() {
        original = text
        problem = nil
        suggestion = ""
        let prompt = "Received email (quoted for context):\n" + String(context.prefix(3200))
            + "\nCurrent draft:\n" + String(text.prefix(1800)) + "\nWriter’s request:\n" + instruction
        request = Task {
            defer { if !Task.isCancelled { request = nil } }
            do {
                let session = LanguageModelSession(instructions: "Draft a concise email reply following the writer’s request. Use the received email as context only. Return just the reply body.")
                let result = try await session.respond(to: prompt)
                try Task.checkCancellation()
                suggestion = result.content
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
