import SwiftUI

/**
 Quick Fix: the typos to replace as they are typed, and the switch for it.

 A page of its own, because it works differently from everything under
 Corrections: no trigger, no model and no rules, and a permission of its own.
 The permission is asked for when the switch is turned on, which is the moment
 the user has a reason to give it.
 */
struct QuickFixSettingsView: View {
    let model: AppModel

    @State private var selection: Set<TypingFix.ID> = []
    @State private var editing: FixDraft?

    private var preferences: Preferences { model.preferences }
    private var watcher: TypingFixWatcher { model.typingFixes }

    var body: some View {
        SettingsSurface {
            SettingsSection(
                footer: "While Quick Fix is on, Typoless sees your key presses. It keeps only the current word, in memory, and stores nothing."
            ) {
                SettingsLine(
                    "Quick Fix",
                    note: "Replaces a typo from the list as soon as you type a space or punctuation after it."
                ) {
                    SettingsSwitch(isOn: isOn)
                }

                SettingsLine(
                    "Flash the fixed word",
                    note: "Marks the word briefly, like a correction marks the words it changed. Only in fields that tell Typoless where their text is."
                ) {
                    SettingsSwitch(isOn: Bindable(preferences).isTypingFixFlashEnabled)
                }

                if preferences.isTypingFixEnabled, !watcher.hasInputMonitoring {
                    SettingsLine(
                        "Needs Input Monitoring",
                        note: "Turn on Typoless in the list. macOS then asks you to quit and open Typoless again."
                    ) {
                        Button("Open System Settings…") { watcher.requestAccess() }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                Table(preferences.typingFixes, selection: $selection) {
                    TableColumn("Typo", value: \.typo)
                    TableColumn("Fix", value: \.fix)
                }
                .contextMenu(forSelectionType: TypingFix.ID.self) { ids in
                    if ids.count == 1, let id = ids.first {
                        Button("Edit…") { edit(id) }
                    }
                    Button("Delete") { delete(ids) }
                } primaryAction: { ids in
                    if ids.count == 1, let id = ids.first { edit(id) }
                }
                .overlay {
                    if preferences.typingFixes.isEmpty {
                        Text("No typos yet")
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(height: 220)

                Divider()

                /** The add and remove buttons under a list, as macOS draws them. */
                HStack(spacing: 0) {
                    Button { editing = FixDraft() } label: {
                        Image(systemName: "plus").frame(width: 24, height: 20)
                    }
                    Divider().frame(height: 16)
                    Button { delete(selection) } label: {
                        Image(systemName: "minus").frame(width: 24, height: 20)
                    }
                    .disabled(selection.isEmpty)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.separator.opacity(0.6))
            }
        }
        .sheet(item: $editing) { draft in
            FixEditor(draft: draft, onSave: save)
        }
        /**
         Input Monitoring is granted in System Settings, and nothing tells this
         app when. Checked while the page is open, so the row goes away and the
         watcher starts as soon as the system allows it.
         */
        .task {
            while !Task.isCancelled {
                let hadAccess = watcher.hasInputMonitoring
                watcher.refreshAccess()
                if !hadAccess, watcher.hasInputMonitoring {
                    model.updateTypingFixes()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { preferences.isTypingFixEnabled },
            set: { isOn in
                preferences.isTypingFixEnabled = isOn
                if isOn { watcher.requestAccess() }
            }
        )
    }

    private func edit(_ id: TypingFix.ID) {
        guard let entry = preferences.typingFixes.first(where: { $0.id == id }) else { return }

        editing = FixDraft(original: entry)
    }

    private func delete(_ ids: Set<TypingFix.ID>) {
        preferences.typingFixes.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    /** An edited typo keeps its place in the list, and a typo already listed gets the new fix. */
    private func save(_ entry: TypingFix, replacing original: TypingFix?) {
        var fixes = preferences.typingFixes

        let index = original.flatMap { original in fixes.firstIndex { $0.id == original.id } }
            ?? fixes.firstIndex { $0.id == entry.id }

        if let index {
            fixes[index] = entry
            /** Another entry with the same typo would now be a second copy of it. */
            fixes = fixes.enumerated()
                .filter { $0.offset == index || $0.element.id != entry.id }
                .map(\.element)
        } else {
            fixes.append(entry)
        }

        preferences.typingFixes = fixes
        selection = [entry.id]
    }
}

/** The popup's state: a new entry, or a change to one already listed. */
private struct FixDraft: Identifiable {
    let id = UUID()
    var original: TypingFix?
}

/** The popup with the two fields. */
private struct FixEditor: View {
    let draft: FixDraft
    let onSave: (TypingFix, TypingFix?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var typo = ""
    @State private var fix = ""

    private var entry: TypingFix {
        TypingFix(
            typo: typo.trimmingCharacters(in: .whitespaces),
            fix: fix.trimmingCharacters(in: .whitespaces)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.original == nil ? "Add a Typo" : "Edit Typo")
                .font(.headline)

            Form {
                TextField("Typo", text: $typo, prompt: Text("chnage"))
                TextField("Fix", text: $fix, prompt: Text("change"))
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.original == nil ? "Add" : "Save") {
                    onSave(entry, draft.original)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!entry.isValid)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            typo = draft.original?.typo ?? ""
            fix = draft.original?.fix ?? ""
        }
    }
}
