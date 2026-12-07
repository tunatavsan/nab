import NabAI
import SwiftUI

/// The radio mark of a selectable row. Provider rows and model rows draw it the same way.
struct RadioMark: View {
    let on: Bool

    var body: some View {
        Circle()
            .strokeBorder(on ? Palette.accentInk : Palette.lineStrong, lineWidth: PickerMetrics.radioStroke)
            .frame(width: PickerMetrics.radioSize, height: PickerMetrics.radioSize)
            .overlay {
                Circle().fill(on ? Palette.accentInk : .clear)
                    .frame(width: PickerMetrics.radioDot, height: PickerMetrics.radioDot)
            }
    }
}

/// One selectable model: radio mark, title, and a note on the right ("now 5.5"). The settings cards and the list of
/// specific versions draw their rows with this, so a selected row looks the same everywhere.
struct ModelRadioRow: View {
    let title: String
    var note: String?
    let selected: Bool

    var body: some View {
        HStack(spacing: Space.s) {
            RadioMark(on: selected)
            Text(title).font(Typeface.body).foregroundStyle(Palette.ink).lineLimit(1)
            Spacer(minLength: Space.xs)
            if let note {
                Text(note).font(Typeface.meta).foregroundStyle(Palette.inkTertiary).lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .contentShape(.rect)
    }
}

/// The one model picker: families ("Always the newest"), the provider's own list ("A specific version"), the CLI's
/// "Default" and a typed id ("Other…"). The rows come from `ModelCatalog.menu`; this draws them as a menu (the chat
/// chip, the provider chooser) or as a grid of cards (the settings page). `model` is the stored value.
struct ModelPicker<Extras: View>: View {
    enum Style { case menu, grid }
    /// Where the picker is drawn; it names the line in the debug state log.
    enum Surface: String { case settings, chooser, chip }

    let assistant: Assistant
    let kind: ProviderKind
    @Binding var model: String
    let surface: Surface
    let style: Style
    /// The grid dims and stops answering while the provider's connection is not ready.
    var enabled = true
    @ViewBuilder let extras: Extras

    private enum Popup: Identifiable {
        case versions, other
        var id: Self { self }
    }

    /// Typing a model id: the field is open and no row shows as chosen.
    @State private var typing = false
    /// What the field holds; nil shows the stored value.
    @State private var draft: String?
    @State private var focusTick = 0
    @State private var popup: Popup?

    /// A list longer than this gets a search field instead of a submenu.
    private static var searchAbove: Int { 12 }

    private var store: ModelStore { assistant.modelStore }

    private var menu: ModelMenuModel {
        ModelCatalog.menu(
            kind: kind, models: store.models(kind), stored: model, lastResolved: store.lastResolved(kind))
    }

    var body: some View {
        let menu = menu
        Group {
            switch style {
            case .menu: chip(menu)
            case .grid: grid(menu)
            }
        }
        .onChange(of: probeLine(menu), initial: true) { _, _ in log(menu) }
        .onChange(of: kind) {
            typing = false
            draft = nil
            popup = nil
        }
        .task(id: refreshID) { await autoRefresh() }
    }

    // MARK: Menu

    private func chip(_ menu: ModelMenuModel) -> some View {
        MenuChip(title: menu.title) {
            if !menu.newest.isEmpty {
                Section("Always the newest") {
                    ForEach(menu.newest) { row in item(row, menu: menu) { pick(row.id) } }
                }
            }
            if !menu.versions.isEmpty {
                if menu.versions.count > Self.searchAbove {
                    Button("A specific version…") { open(.versions) }
                } else {
                    Menu("A specific version") {
                        ForEach(menu.versions) { row in item(row, menu: menu) { pick(row.id) } }
                    }
                }
            }
            if let standard = menu.standard { item(standard, menu: menu) { pick(standard.id) } }
            item(menu.other, menu: menu) { startOther(menu) }
            statusItems
            if Extras.self != EmptyView.self {
                Divider()
                extras
            }
        }
        .popover(item: $popup, arrowEdge: .bottom) { popup in
            switch popup {
            case .versions: versionList(menu)
            case .other:
                otherField(menu)
                    .padding(Space.m)
                    .frame(width: PickerMetrics.popoverWidth)
            }
        }
    }

    private func item(_ row: ModelMenuModel.Row, menu: ModelMenuModel, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let text = row.note.map { "\(row.title) · \($0)" } ?? row.title
            if row.selected {
                Label(text, systemImage: "checkmark")
            } else {
                Text(text)
            }
        }
    }

    /// A menu cannot hold a spinner, so loading is a line of words there.
    @ViewBuilder private var statusItems: some View {
        if !kind.isCLI {
            switch store.state(kind) {
            case .loading:
                Divider()
                Text("Loading models…")
            case .failed:
                Divider()
                Button("Couldn't load models · Retry") { Task { await refresh(force: true) } }
            case .idle, .loaded:
                EmptyView()
            }
        }
    }

    // MARK: Grid

    private func grid(_ menu: ModelMenuModel) -> some View {
        let columns = [GridItem(.adaptive(minimum: PickerMetrics.cardMinWidth), spacing: Space.s)]
        return VStack(alignment: .leading, spacing: Space.m) {
            if !menu.newest.isEmpty {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("Always the newest").font(Typeface.label).foregroundStyle(Palette.inkTertiary)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: Space.s) {
                        ForEach(menu.newest) { row in card(row) { pick(row.id) } }
                    }
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: Space.s) {
                if !menu.versions.isEmpty { versionsCard(menu) }
                if let standard = menu.standard { card(standard) { pick(standard.id) } }
                card(menu.other, selected: menu.other.selected || typing) { startOther(menu) }
            }
            if typing || menu.other.selected { otherField(menu, autofocus: typing) }
            gridStatus
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : PickerMetrics.unavailableOpacity)
        .popover(item: $popup, arrowEdge: .bottom) { _ in versionList(menu) }
    }

    private func card(_ row: ModelMenuModel.Row, selected: Bool? = nil, action: @escaping () -> Void) -> some View {
        let on = (selected ?? row.selected) && (selected != nil || !typing)
        return Button(action: action) {
            cardFrame(on: on) { ModelRadioRow(title: row.title, note: row.note, selected: on) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.note.map { "\(row.title), \($0)" } ?? row.title)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func cardFrame<Content: View>(on: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, Space.m)
            .frame(maxWidth: .infinity, minHeight: PickerMetrics.cardHeight, alignment: .leading)
            .background(
                on ? Palette.selected : Palette.control, in: .rect(cornerRadius: Radius.row, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .strokeBorder(on ? Palette.accentInk : Palette.controlBorder)
            )
            .contentShape(.rect(cornerRadius: Radius.row, style: .continuous))
    }

    /// "A specific version ▸": the provider's list, in a menu or, when long, in a searchable popover.
    @ViewBuilder private func versionsCard(_ menu: ModelMenuModel) -> some View {
        let chosen = menu.versions.first { $0.selected && !typing }
        let label = cardFrame(on: chosen != nil) {
            HStack(spacing: Space.s) {
                Text("A specific version").font(Typeface.body).foregroundStyle(Palette.ink).lineLimit(1)
                Spacer(minLength: Space.xs)
                if let chosen {
                    Text(chosen.title).font(Typeface.meta).foregroundStyle(Palette.inkTertiary).lineLimit(1)
                        .truncationMode(.middle)
                }
                Image(systemName: "chevron.right").font(Typeface.iconMicro).foregroundStyle(Palette.inkSecondary)
            }
        }
        if menu.versions.count > Self.searchAbove {
            Button {
                open(.versions)
            } label: {
                label
            }.buttonStyle(.plain)
        } else {
            Menu {
                ForEach(menu.versions) { row in item(row, menu: menu) { pick(row.id) } }
            } label: {
                label
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        }
    }

    @ViewBuilder private var gridStatus: some View {
        if !kind.isCLI { gridState }
    }

    @ViewBuilder private var gridState: some View {
        switch store.state(kind) {
        case .loading:
            HStack(spacing: Space.s) {
                LimeSpinner()
                Text("Loading models…").font(Typeface.meta).foregroundStyle(Palette.inkSecondary)
            }
        case .failed(let error):
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.s) {
                    Text("Couldn't load models").font(Typeface.meta).foregroundStyle(Palette.error)
                    Text("·").font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                    Button("Retry") { Task { await refresh(force: true) } }
                        .buttonStyle(.plain).font(Typeface.meta).foregroundStyle(Palette.accentInk)
                }
                Text(error.message).font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                    .lineLimit(2).textSelection(.enabled)
            }
        case .idle, .loaded:
            EmptyView()
        }
    }

    // MARK: Popups

    private func versionList(_ menu: ModelMenuModel) -> some View {
        VersionList(rows: menu.versions) { id in pick(id) }
            .frame(width: PickerMetrics.popoverWidth)
    }

    private func otherField(_ menu: ModelMenuModel, autofocus: Bool = true) -> some View {
        OtherField(
            placeholder: kind == .ollama || kind == .lmStudio ? "Model name" : "Model ID",
            text: Binding(
                get: { draft ?? (menu.other.selected ? model : "") },
                set: { value in
                    draft = value
                    let trimmed = value.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { model = trimmed }
                }),
            autofocus: autofocus, focusTick: focusTick,
            onSubmit: { popup = nil })
    }

    // MARK: Behavior

    private func pick(_ id: String) {
        typing = false
        draft = nil
        popup = nil
        model = id
    }

    private func startOther(_ menu: ModelMenuModel) {
        draft = menu.other.selected ? nil : ""
        typing = true
        focusTick += 1
        if style == .menu { open(.other) }
    }

    /// A popover opens after the menu that asked for it has closed.
    private func open(_ next: Popup) {
        Task { @MainActor in popup = next }
    }

    private var key: String { kind.usesKey ? assistant.key(for: kind) : "" }

    private var setUp: Bool {
        ModelCatalog.isSetUp(kind, settings: assistant.settings, hasKey: !key.isEmpty)
    }

    private var refreshID: String {
        "\(kind.rawValue)|\(setUp)|\(assistant.settings.baseURLs[kind] ?? "")|\(key.count)|\(assistant.settings.kind == kind)"
    }

    /// The settings card fetches when it shows and when the connection changes; the menus only when the list is
    /// older than a day, and they show the saved list at once.
    private func autoRefresh() async {
        guard !kind.isCLI, setUp else { return }
        if surface == .settings {
            // The address and key are typed; wait for the typing to pause.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
        }
        await refresh(force: surface == .settings)
    }

    /// The chooser looks at providers without choosing one, so it never goes through the assistant, whose fetch also
    /// writes a family into the active provider's settings.
    private func refresh(force: Bool) async {
        guard !kind.isCLI else { return }
        if surface != .chooser, kind == assistant.settings.kind {
            await assistant.refreshModels(ifStale: !force)
            return
        }
        var settings = assistant.settings
        settings.kind = kind
        let apiKey = kind.usesKey ? key : nil
        if force {
            await store.refresh(settings, apiKey: apiKey)
        } else {
            await store.refreshIfStale(settings, apiKey: apiKey)
        }
    }

    // MARK: Debug state log

    private func probeLine(_ menu: ModelMenuModel) -> String {
        let rows = menu.rows.map { row in row.note.map { "\(row.title) (\($0))" } ?? row.title }
        return " kind=\(kind.rawValue) rows=[\(rows.joined(separator: "|"))]"
    }

    private func log(_ menu: ModelMenuModel) {
        UIProbe.state("models \(surface.rawValue)", probeLine(menu))
        let models = store.models(kind)
        for row in menu.newest {
            let id: String
            switch ModelCatalog.resolve(row.id, kind: kind, models: models) {
            case .id(let value), .alias(let value): id = value
            case .flagless: id = ""
            case .unknownFamily: id = "unknown"
            case .needsList: id = "pending"
            }
            UIProbe.state("models resolve", " kind=\(kind.rawValue) family=\(row.id) id=\(id)")
        }
    }
}

extension ModelPicker where Extras == EmptyView {
    init(
        assistant: Assistant, kind: ProviderKind, model: Binding<String>, surface: Surface, style: Style,
        enabled: Bool = true
    ) {
        self.init(
            assistant: assistant, kind: kind, model: model, surface: surface, style: style, enabled: enabled
        ) { EmptyView() }
    }
}

/// The field a typed model id goes in. It takes focus when it opens, so typing starts at once.
private struct OtherField: View {
    let placeholder: String
    @Binding var text: String
    var autofocus = true
    var focusTick = 0
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Model ID", text: $text, prompt: Text(placeholder))
            .labelsHidden()
            .font(Typeface.code)
            .settingsField(focus: $focused)
            .onSubmit(onSubmit)
            .task { if autofocus { focused = true } }
            .onChange(of: focusTick) { focused = true }
            .accessibilityLabel("Model ID")
    }
}

/// A long list of models, with a search field.
private struct VersionList: View {
    let rows: [ModelMenuModel.Row]
    let onPick: (String) -> Void
    @State private var search = ""
    @FocusState private var focused: Bool

    private var shown: [ModelMenuModel.Row] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return rows }
        return rows.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TextField("Search models", text: $search)
                .labelsHidden()
                .font(Typeface.body)
                .settingsField(focus: $focused)
                .accessibilityLabel("Search models")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { row in
                        Button {
                            onPick(row.id)
                        } label: {
                            ModelRadioRow(title: row.title, note: row.note, selected: row.selected)
                                .padding(.vertical, Space.xs)
                                .padding(.horizontal, Space.s)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(SettingsRowStyle())
                        .accessibilityAddTraits(row.selected ? [.isSelected] : [])
                    }
                    if shown.isEmpty {
                        Text("No match").font(Typeface.meta).foregroundStyle(Palette.inkTertiary)
                            .padding(Space.s)
                    }
                }
            }
            .frame(maxHeight: PickerMetrics.listMaxHeight)
        }
        .padding(Space.m)
        .task { focused = true }
    }
}
