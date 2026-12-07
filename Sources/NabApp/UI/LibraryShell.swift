import NabCore
import SwiftUI

/// The right pane of the library window: the page of the route.
struct LibraryDetail: View {
    let model: LibraryModel

    var body: some View {
        ZStack { page }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var page: some View {
        switch model.route {
        case .thread(let ids):
            if ids.isEmpty {
                NoThreadPage().transition(.page)
            } else {
                ThreadPage(ids: ids, model: model).id(Conversation.id(for: ids)).transition(.page)
            }
        case .selection(let ids):
            SelectionPage(ids: ids, model: model).transition(.page)
        case .settings:
            SettingsView(assistant: model.assistant, shortcutAvailable: model.center.shortcutAvailable)
                .transition(.page)
        case .welcome:
            OnboardingView(model: model).transition(.page)
        }
    }
}

/// Nothing is chosen (or nothing matches the filter).
private struct NoThreadPage: View {
    var body: some View {
        Text("Pick a thread from the list.")
            .font(Typeface.meta)
            .foregroundStyle(Palette.inkTertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .libraryCell()
    }
}

/// Several rows picked (U-3): what is selected, and the way to ask about all of it at once.
private struct SelectionPage: View {
    let ids: [String]
    let model: LibraryModel

    var body: some View {
        let entries = ids.compactMap { model.center.entry($0) }
        let ready = entries.filter { $0.capture != nil }
        VStack(spacing: Space.l) {
            VStack(spacing: Space.xs) {
                Text(ThreadText.selected(ids.count)).font(Typeface.display).foregroundStyle(Palette.ink)
                Text(RackText.count(Tally(entries))).font(Typeface.body).foregroundStyle(Palette.inkTertiary)
            }
            ScrollView {
                VStack(spacing: Space.xs) {
                    ForEach(entries) { entry in
                        HStack(spacing: LibraryMetrics.rowGap) {
                            Thumbnail(entry: entry, width: LibraryMetrics.rowThumbWidth)
                            Text(entry.title).font(Typeface.rowTitle).foregroundStyle(Palette.ink).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(LibraryMetrics.rowPadding)
                    }
                }
                .frame(maxWidth: Space.chatWidth)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 280)
            HStack(spacing: Space.s) {
                NabButton(
                    ThreadText.askAbout(ready: ready.count), shortcut: "⌘J", kind: .primary,
                    action: model.askAboutSelection
                )
                .disabled(ready.isEmpty)
                NabButton("Copy context", shortcut: "⇧⌘C") { model.copy(ids) }
                NabButton("Remove", shortcut: "⌘⌫", kind: .ghost, action: model.removeMarked)
            }
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .libraryCell()
        .onAppear { UIProbe.log("selection items=\(ids.count) ready=\(ready.count)") }
    }
}

/// The whole window while the library has nothing: the welcome the first time, the first-run view after.
struct EmptyLibraryPage: View {
    let model: LibraryModel
    @AppStorage("onboarding.version") private var onboardingSeen = 0

    var body: some View {
        if Onboarding.opensAutomatically(libraryIsEmpty: true, seenVersion: onboardingSeen) {
            OnboardingView(model: model)
        } else {
            FirstRunView(model: model).libraryCell()
        }
    }
}
