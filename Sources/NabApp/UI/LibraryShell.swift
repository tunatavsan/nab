import NabCore
import SwiftUI

/// The right pane of the library window: the page of the route. The inside of a thread's page is still today's video
/// and session pages, joined to the new route here (P14 replaces them with one page).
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
            } else if model.showsChat {
                SessionPage(ids: ids, model: model).id(Conversation.id(for: ids)).transition(.page)
            } else {
                VideoPage(entryID: ids[0], model: model).id(ids[0]).transition(.page)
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

/// Several rows picked. The page for them is P14's; this holds the place with the actions that already exist.
private struct SelectionPage: View {
    let ids: [String]
    let model: LibraryModel

    var body: some View {
        let ready = ids.filter { model.center.entry($0)?.capture != nil }
        VStack(spacing: Space.l) {
            Text("\(ids.count) items selected").font(Typeface.display).foregroundStyle(Palette.ink)
            Text(RackText.count(Tally(ids.compactMap { model.center.entry($0) })))
                .font(Typeface.body).foregroundStyle(Palette.inkTertiary)
            HStack(spacing: Space.s) {
                NabButton("Ask about \(ready.count)", kind: .primary) { model.ask(about: ready) }
                    .disabled(ready.isEmpty)
                NabButton("Copy context") { model.copy(ids) }
                NabButton("Remove", kind: .ghost) { model.removeMarked() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .libraryCell()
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
