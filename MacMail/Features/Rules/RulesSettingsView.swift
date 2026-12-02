import MailStorage
import SwiftUI

/// Rules pane (RUL-01–07): list with enable toggles, ordering, and a
/// create/edit sheet over the pure `RulesEngine` condition/action model.
struct RulesSettingsView: View {
    @Environment(RulesStore.self) private var rulesStore
    @State private var editingRule: RuleRecord?
    @State private var showNewRule = false

    var body: some View {
        List {
            if let error = rulesStore.lastRunError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.yellow)
            }

            if rulesStore.rules.isEmpty {
                ContentUnavailableView(
                    "No rules yet",
                    systemImage: "wand.and.stars",
                    description: Text("Rules run automatically on new mail. Create one to flag, file, or organize messages as they arrive.")
                )
            } else {
                ForEach(rulesStore.rules) { rule in
                    RuleRow(rule: rule) { editingRule = rule }
                }
                .onMove { from, to in
                    Task { await rulesStore.move(fromOffsets: from, toOffset: to) }
                }
                .onDelete { offsets in
                    for index in offsets {
                        Task { await rulesStore.delete(rulesStore.rules[index]) }
                    }
                }
            }

            if let lastRun = rulesStore.lastRunAt {
                LabeledContent("Last automatic run", value: lastRun.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    showNewRule = true
                } label: {
                    Label("New Rule", systemImage: "plus")
                }
                .buttonStyle(.glassProminent)
            }
        }
        .sheet(isPresented: $showNewRule) {
            RuleEditorView(rule: nil)
        }
        .sheet(item: $editingRule) { rule in
            RuleEditorView(rule: rule)
        }
        .task { await rulesStore.refresh() }
    }
}

private struct RuleRow: View {
    @Environment(RulesStore.self) private var rulesStore
    let rule: RuleRecord
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(.blue)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name).font(.headline)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Toggle("Enabled", isOn: Binding(
                get: { rule.enabled },
                set: { enabled in Task { await rulesStore.setEnabled(enabled, for: rule) } }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityLabel("Enable rule \(rule.name)")
            Button("Edit", action: onEdit)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Rule \(rule.name), \(summary)")
        .accessibilityAddTraits(.isButton)
    }

    private var summary: String {
        let group = RulesEngine.decodeConditions(rule.conditionTreeJSON)
        let conditionText = group.conditions.map(Self.conditionDescription).joined(separator: group.mode == .all ? " AND " : " OR ")
        let actions = RulesEngine.decodeActions(rule.actionsJSON)
        let actionText = actions.map(Self.actionDescription).joined(separator: ", ")
        return "When \(conditionText.isEmpty ? "…" : conditionText) → \(actionText.isEmpty ? "…" : actionText)"
    }

    private static func conditionDescription(_ condition: RulesEngine.Condition) -> String {
        let field = condition.field.rawValue.capitalized
        switch condition.op {
        case .contains: return "\(field) contains “\(condition.value)”"
        case .equals: return "\(field) is “\(condition.value)”"
        case .startsWith: return "\(field) starts with “\(condition.value)”"
        case .endsWith: return "\(field) ends with “\(condition.value)”"
        case .matchesRegex: return "\(field) matches “\(condition.value)”"
        case .isTrue: return "\(field) is set"
        case .isFalse: return "\(field) is not set"
        }
    }

    private static func actionDescription(_ action: RulesEngine.Action) -> String {
        switch action.kind {
        case .markRead: return "mark read"
        case .flag: return "flag"
        case .archive: return "archive"
        case .trash: return "move to Trash"
        case .markForReply: return "add to To Reply"
        case .setCategory: return "set category \(action.parameter ?? "?")"
        case .assignTag: return "apply tag \(action.parameter ?? "?")"
        }
    }
}

/// Create/edit sheet. One editable row per condition keeps the tree flat
/// (mode decides AND/OR); nested groups are a power feature intentionally
/// left to the storage format.
private struct RuleEditorView: View {
    @Environment(RulesStore.self) private var rulesStore
    @Environment(\.dismiss) private var dismiss

    let existing: RuleRecord?

    @State private var name: String = ""
    @State private var mode: RulesEngine.ConditionGroup.Mode = .all
    @State private var conditions: [RulesEngine.Condition] = []
    @State private var actions: [RulesEngine.Action] = []
    @State private var stopProcessing = false

    init(rule: RuleRecord?) {
        existing = rule
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Rule name", text: $name)
                }
                Section {
                    Picker("Match", selection: $mode) {
                        Text("all conditions").tag(RulesEngine.ConditionGroup.Mode.all)
                        Text("any condition").tag(RulesEngine.ConditionGroup.Mode.any)
                    }
                    ForEach(conditions.indices, id: \.self) { index in
                        ConditionRow(condition: $conditions[index])
                    }
                    Button {
                        conditions.append(RulesEngine.Condition(field: .from, op: .contains, value: ""))
                    } label: {
                        Label("Add Condition", systemImage: "plus.circle")
                    }
                } header: {
                    Text("When")
                }
                Section("Then") {
                    ForEach(actions.indices, id: \.self) { index in
                        ActionRow(action: $actions[index], onRemove: { actions.remove(at: index) })
                    }
                    Menu {
                        ForEach(RulesEngine.Action.Kind.allCases, id: \.self) { kind in
                            Button {
                                actions.append(RulesEngine.Action(kind: kind))
                            } label: {
                                Text(kind.editorLabel)
                            }
                        }
                    } label: {
                        Label("Add Action", systemImage: "plus.circle")
                    }
                }
                Section {
                    Toggle("Stop evaluating further rules when this one matches", isOn: $stopProcessing)
                }
            }
            .navigationTitle(existing == nil ? "New Rule" : "Edit Rule")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await save() }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || conditions.isEmpty || actions.isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let existing else {
            conditions = [RulesEngine.Condition(field: .from, op: .contains, value: "")]
            actions = [RulesEngine.Action(kind: .markRead)]
            return
        }
        name = existing.name
        let group = RulesEngine.decodeConditions(existing.conditionTreeJSON)
        mode = group.mode
        conditions = group.conditions.isEmpty
            ? [RulesEngine.Condition(field: .from, op: .contains, value: "")]
            : group.conditions
        actions = RulesEngine.decodeActions(existing.actionsJSON)
        stopProcessing = existing.stopProcessing
    }

    private func save() async {
        let group = RulesEngine.ConditionGroup(mode: mode, conditions: conditions)
        var updated = existing ?? RuleRecord(
            id: UUID().uuidString,
            accountScope: ["*"],
            name: "",
            conditionTreeJSON: "",
            actionsJSON: "",
            sortOrder: rulesStore.rules.count
        )
        updated.name = name.trimmingCharacters(in: .whitespaces)
        updated.conditionTreeJSON = RulesEngine.encode(group)
        updated.actionsJSON = RulesEngine.encode(actions)
        updated.stopProcessing = stopProcessing
        // Editing an existing rule bumps its version so verdict idempotence
        // re-arms for messages it already processed.
        if existing != nil { updated.version += 1 }
        updated.updatedAt = .now
        await rulesStore.upsert(updated)
    }
}

private struct ConditionRow: View {
    @Binding var condition: RulesEngine.Condition

    var body: some View {
        HStack(spacing: 8) {
            Picker("Field", selection: Binding(
                get: { condition.field },
                set: { condition.field = $0 }
            )) {
                ForEach(RulesEngine.Condition.Field.allCases, id: \.self) { field in
                    Text(field.rawValue.capitalized).tag(field)
                }
            }
            .labelsHidden()
            .frame(width: 110)

            Picker("Operator", selection: Binding(
                get: { condition.op },
                set: { condition.op = $0 }
            )) {
                ForEach(RulesEngine.Condition.Op.allCases, id: \.self) { op in
                    Text(op.editorLabel).tag(op)
                }
            }
            .labelsHidden()
            .frame(width: 100)

            if condition.op != .isTrue && condition.op != .isFalse {
                TextField("Value", text: Binding(
                    get: { condition.value },
                    set: { condition.value = $0 }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }
}

private struct ActionRow: View {
    @Binding var action: RulesEngine.Action
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(action.kind.editorLabel)
            if action.kind == .setCategory || action.kind == .assignTag {
                TextField(
                    action.kind == .setCategory ? "Category (primary/updates/promotions)" : "Tag ID",
                    text: Binding(
                        get: { action.parameter ?? "" },
                        set: { action.parameter = $0.isEmpty ? nil : $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)
            }
            Spacer()
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove action")
        }
    }
}

extension RulesEngine.Action.Kind {
    var editorLabel: String {
        switch self {
        case .markRead: "Mark as read"
        case .flag: "Flag"
        case .archive: "Archive"
        case .trash: "Move to Trash"
        case .setCategory: "Set category…"
        case .assignTag: "Apply tag…"
        case .markForReply: "Add to To Reply"
        }
    }
}

extension RulesEngine.Condition.Op {
    var editorLabel: String {
        switch self {
        case .contains: "contains"
        case .equals: "is"
        case .startsWith: "starts with"
        case .endsWith: "ends with"
        case .matchesRegex: "matches"
        case .isTrue: "is set"
        case .isFalse: "is not set"
        }
    }
}
