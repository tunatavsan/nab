import AppKit
import NabCore
import SwiftUI

// Nab's visual language: Liquid Glass wherever Nab draws a surface. The menu bar panel, the rack and the Ask
// window are glass rings holding glass cells; the library window follows the same language, with the desktop
// showing through a glass ground and the page's regions as glass cells. The solid window, surface and sunken
// colors are what those glass layers fall back to when Reduce Transparency is on.
// DM Sans for words, SF Mono for numbers and shortcuts, neutral inks, and one lime accent that marks
// the primary action, live work and the current selection. Colors, type, radii and motion come from this
// folder; one-off layout numbers (a padding, a frame) may stay in the view.

enum Palette {
    /// Library window background and the toolbar area, with Reduce Transparency on.
    static let window = dynamic(dark: 0x101216, light: 0xECEEF1)
    /// Library cells with Reduce Transparency on.
    static let surface = dynamic(dark: 0x14161B, light: 0xFFFFFF)
    /// Side columns inside the surface.
    static let sunken = dynamic(dark: 0x121419, light: 0xF6F7F8)
    /// The tint of every ground (the panel's ring, the Ask window, the library window, the search palette); the
    /// numbers are `GroundRecipe`'s, whose targets the tests hold (T7).
    static let groundTint = dynamic(
        dark: GroundRecipe.dark.tint, light: GroundRecipe.light.tint, darkAlpha: GroundRecipe.dark.tintAlpha,
        lightAlpha: GroundRecipe.light.tintAlpha)
    /// Under the glass of every ground.
    static let groundUnderlay = dynamic(
        dark: GroundRecipe.dark.underlay, light: GroundRecipe.light.underlay,
        darkAlpha: GroundRecipe.dark.underlayAlpha,
        lightAlpha: GroundRecipe.light.underlayAlpha)
    /// Over the glass of every ground, under its content and cells: the glass lays a light film over what is under it,
    /// so only a veil on top darkens the ground. Dark only; clear in light.
    static let groundVeil = dynamic(
        dark: GroundRecipe.dark.veil, light: GroundRecipe.light.veil, darkAlpha: GroundRecipe.dark.veilAlpha,
        lightAlpha: GroundRecipe.light.veilAlpha)
    /// Extra tint for the cells that hold long text (transcript, chat answers, settings). Plain glass lets the
    /// desktop through at full strength, so a busy wallpaper can fight the words; this darkens (dark) or whitens
    /// (light) the glass behind them. The ground is nearly opaque now, so the wallpaper no longer fights the words
    /// and this only lifts the cell one more step off the ground. Unmeasured: set without a screenshot (queued).
    static let readingTint = dynamic(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.03, lightAlpha: 0.30)
    /// Cards and cells on the surface: a step off the ground, at least 4 L* (`GroundRecipe`).
    static let raised = dynamic(
        dark: GroundRecipe.dark.cell, light: GroundRecipe.light.cell, darkAlpha: GroundRecipe.dark.cellAlpha,
        lightAlpha: GroundRecipe.light.cellAlpha)
    /// A cell that explains rather than acts (the welcome cards, the menu bar hint): a little lighter than `raised`.
    static let raisedSoft = raised.opacity(0.7)
    /// Hairlines and card borders.
    static let line = dynamic(dark: 0xFFFFFF, light: 0x14181E, darkAlpha: 0.07, lightAlpha: 0.08)
    /// Selected card border and the rim of floating layers.
    static let lineStrong = dynamic(dark: 0xFFFFFF, light: 0x14181E, darkAlpha: 0.14, lightAlpha: 0.16)
    /// Selected row or card fill, and the "on" segment of a picker.
    static let selected = dynamic(
        dark: GroundRecipe.dark.cell, light: GroundRecipe.light.cell, darkAlpha: GroundRecipe.dark.selectedAlpha,
        lightAlpha: GroundRecipe.light.selectedAlpha)
    /// A row, chip or icon button under the pointer: at least 6 L* off its rest state on the ground (T8.3, tests).
    static let hover = dynamic(
        dark: GroundRecipe.dark.cell, light: GroundRecipe.light.cell, darkAlpha: GroundRecipe.dark.hoverAlpha,
        lightAlpha: GroundRecipe.light.hoverAlpha)
    static let pressed = dynamic(
        dark: GroundRecipe.dark.cell, light: GroundRecipe.light.cell, darkAlpha: GroundRecipe.dark.pressedAlpha,
        lightAlpha: GroundRecipe.light.pressedAlpha)

    static let ink = dynamic(dark: 0xE8EAED, light: 0x14161A)
    /// Secondary and tertiary ink sit on glass, so they are set for the brightest desktop that can show through it,
    /// not for an opaque surface: on a white desktop the dark glass behind a card measured as light as #414141, and
    /// tertiary text needs 4.5:1 there (the small "2 messages" on a chat card measured 4.4 at ABB2BB, so dark tertiary
    /// sits one step higher). Secondary stays a step above tertiary.
    static let inkSecondary = dynamic(dark: 0xC0C6CE, light: 0x454B53)
    static let inkTertiary = dynamic(dark: 0xB0B7C0, light: 0x5C636C)

    /// The 1 pt rim around the outer ring.
    static let rim = Color.white.opacity(0.16)
    /// Behind thumbnails while they load.
    static let well = dynamic(dark: 0x0A0B0D, light: 0x222529)
    /// Lime fills: the primary action, the live dot, the current selection.
    static let accent = dynamic(dark: LimeRecipe.rest, light: LimeRecipe.rest)
    /// A lime button or selected lime part under the pointer: a lighter lime.
    static let accentHover = dynamic(dark: LimeRecipe.hover, light: LimeRecipe.hover)
    /// A lime button while it is pressed: a deeper lime.
    static let accentPressed = dynamic(dark: LimeRecipe.pressed, light: LimeRecipe.pressed)
    /// The glow around a hovered lime button, and its 1 pt inner border.
    static let accentGlow = accent.opacity(LimeRecipe.glowAlpha)
    static let accentRim = Color.white.opacity(LimeRecipe.rimAlpha)
    /// Text or glyphs on a lime fill.
    static let onAccent = dynamic(dark: 0x0F1115, light: 0x0F1115)
    /// Lime as text or a line on a neutral surface.
    static let accentInk = dynamic(dark: 0xC6F06A, light: 0x4B7A0E)
    /// Timecode chips and search-match highlights.
    static let accentWash = dynamic(dark: 0xC6F06A, light: 0xC6F06A, darkAlpha: 0.14, lightAlpha: 0.30)
    /// Spinner tracks and secondary ticks.
    static let accentSoft = dynamic(dark: 0xC6F06A, light: 0x4B7A0E, darkAlpha: 0.28, lightAlpha: 0.30)
    /// Over a thumbnail while it loads or has failed, and the ink drawn on it.
    static let scrim = Color.black.opacity(0.45)
    static let scrimStrong = Color.black.opacity(0.55)
    /// Behind a number or a duration drawn on a thumbnail.
    static let scrimBadge = Color.black.opacity(0.62)
    /// Shadows under floating cards: the composer, the search palette.
    static let shadowSoft = Color.black.opacity(0.28)
    static let shadowDeep = Color.black.opacity(0.4)
    /// The title of a search result: a step below full ink so the matched letters stand out.
    static let inkRow = ink.opacity(0.85)
    /// Behind the search palette: the window dimmed with the ground's own dark.
    static let paletteScrim = Color(red: 8 / 255, green: 9 / 255, blue: 12 / 255).opacity(0.55)
    static let onScrim = Color.white
    static let ok = dynamic(dark: 0x62B48C, light: 0x236A4B)
    /// Failures shown inline.
    static let error = dynamic(dark: 0xF07178, light: 0xB3261E)
    /// Behind text editors.
    static let field = Color.primary.opacity(0.06)
    /// Fill and border of round glass controls, at rest and while hovered.
    static let control = dynamic(
        dark: GroundRecipe.dark.cell, light: GroundRecipe.light.cell, darkAlpha: GroundRecipe.dark.controlAlpha,
        lightAlpha: GroundRecipe.light.controlAlpha)
    static let controlHover = dynamic(
        dark: GroundRecipe.dark.cell, light: GroundRecipe.light.cell, darkAlpha: GroundRecipe.dark.controlHoverAlpha,
        lightAlpha: GroundRecipe.light.controlHoverAlpha)
    static let controlBorder = dynamic(dark: 0xFFFFFF, light: 0x14181E, darkAlpha: 0.08, lightAlpha: 0.10)
    static let controlBorderHover = dynamic(dark: 0xFFFFFF, light: 0x14181E, darkAlpha: 0.18, lightAlpha: 0.18)

    /// Template images use only alpha, so the ink color is ignored.
    static let nsTemplateInk = NSColor.black
    static let nsAccent = NSColor(srgbRed: 0xC6 / 255, green: 0xF0 / 255, blue: 0x6A / 255, alpha: 1)
    /// `accentInk` in light appearance, for the menu bar mark drawn by hand.
    static let nsAccentInk = NSColor(srgbRed: 0x4B / 255, green: 0x7A / 255, blue: 0x0E / 255, alpha: 1)
    static let nsOK = NSColor(srgbRed: 0x62 / 255, green: 0xB4 / 255, blue: 0x8C / 255, alpha: 1)

    private static func dynamic(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let hex = isDark ? dark : light
                return NSColor(
                    srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? darkAlpha : lightAlpha)
            })
    }
}

@MainActor
enum Typeface {
    static var largeTitle: Font { DMSans.font(28, .semibold) }
    static let largeTitleTracking: CGFloat = -0.5
    /// Chat title.
    static var display: Font { DMSans.font(22, .semibold) }
    /// Video title on its page.
    static var videoTitle: Font { DMSans.font(19, .semibold) }
    /// Section headers.
    static var title: Font { DMSans.font(17, .semibold) }
    static var cardTitle: Font { DMSans.font(14, .semibold) }
    static var heading: Font { DMSans.font(15, .semibold) }
    static var rowTitle: Font { DMSans.font(13.5, .semibold) }
    static var body: Font { DMSans.font(13.5) }
    /// Buttons and statuses.
    static var button: Font { DMSans.font(13, .semibold) }
    /// Section labels, tile labels.
    static var label: Font { DMSans.font(12, .semibold) }
    /// Meta lines, empty states, help text.
    static var meta: Font { DMSans.font(12) }
    /// Transcript text.
    static var reading: Font { DMSans.font(15) }
    static var readingStrong: Font { DMSans.font(15, .semibold) }
    static let readingLineSpacing: CGFloat = 9
    /// Chat answers.
    static var chat: Font { DMSans.font(14.5) }
    static var chatStrong: Font { DMSans.font(14.5, .semibold) }
    static let chatLineSpacing: CGFloat = 7
    /// Durations, counts, shortcuts.
    static let mono = Font.system(size: 12, design: .monospaced).monospacedDigit()
    /// Timecode chips and keycaps inside buttons.
    static let chip = Font.system(size: 11.5, weight: .semibold, design: .monospaced).monospacedDigit()
    /// The number or duration on a small thumbnail.
    static let monoSmall = Font.system(size: 10, weight: .medium, design: .monospaced).monospacedDigit()
    /// Commands and prompts being edited.
    static let code = Font.system(size: 12, design: .monospaced)
    /// Symbols. Sizes follow where the symbol sits, not the text beside it.
    static let iconHero = Font.system(size: 20, weight: .semibold)
    static let iconTool = Font.system(size: 18)
    static let iconLead = Font.system(size: 16)
    static let iconMark = Font.system(size: 16, weight: .semibold)
    static let iconButton = Font.system(size: 15, weight: .semibold)
    static let iconAction = Font.system(size: 14, weight: .semibold)
    static let icon = Font.system(size: 13, weight: .semibold)
    static let iconBadge = Font.system(size: 12, weight: .bold)
    static let iconSmall = Font.system(size: 10, weight: .bold)
    static let iconMicro = Font.system(size: 9, weight: .bold)
    /// The magnifier of the search palette, and the icon in a result row's box.
    static let iconPalette = Font.system(size: 16, weight: .medium)
    static let iconRow = Font.system(size: 12, weight: .semibold)
    /// What is typed into the search palette.
    static var paletteInput: Font { DMSans.font(18) }
    static let iconSend = Font.system(size: 13, weight: .bold)

}

enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// The smallest side of anything that can be pressed.
    static let minTarget: CGFloat = 24
    static let readingWidth: CGFloat = 660
    static let chatWidth: CGFloat = 640
    static let drawerWidth: CGFloat = 392
}

enum Radius {
    /// Floating layers: menu panel, rack, floating AI window.
    static let ring: CGFloat = 26
    /// The content surface and settings cards.
    static let cell: CGFloat = 18
    /// Chat cards and rack cards.
    static let card: CGFloat = 14
    /// Large thumbnails.
    static let thumb: CGFloat = 12
    /// Row thumbnails.
    static let thumbSmall: CGFloat = 7
    /// Buttons, rows and fields.
    static let row: CGFloat = 10
    static let chip: CGFloat = 6
    /// Small controls drawn inside a field or button: the key hint (⌘K), an icon button in a find field.
    static let small: CGFloat = 5
    /// A line of a list under the buttons.
    static let listRow: CGFloat = 8
    /// The find field of a page or a drawer.
    static let find: CGFloat = 9
    /// A row card that holds a thumbnail: a source in a chat, a result of the search palette.
    static let rowCard: CGFloat = 12
    /// The search palette's card.
    static let palette: CGFloat = 22
    /// Chat message bubbles.
    static let bubble: CGFloat = 16
    /// The chat composer.
    static let composer: CGFloat = 26
}

/// The key hints under a field (T2.5): 18 pt caps, 24 pt row, 18 pt between hints, 6 pt between a key and its label.
enum HintMetrics {
    static let height: CGFloat = 24
    static let capHeight: CGFloat = 20
    static let pairSpacing: CGFloat = 18
    static let keyLabelSpacing: CGFloat = 6
    static let capSpacing: CGFloat = 3
}

/// The library window: its sizes and the sidebar's geometry (T4.3, T4.5).
enum LibraryMetrics {
    static let minWidth: CGFloat = 1000
    static let minHeight: CGFloat = 640
    static let defaultWidth: CGFloat = 1240
    static let defaultHeight: CGFloat = 800
    static let sidebarWidth: CGFloat = 300
    /// The toast at the bottom of the window: its distance from the bottom edge, its height and the countdown line.
    static let toastInset: CGFloat = 20
    static let toastHeight: CGFloat = 40
    static let toastBar: CGFloat = 2
    /// A row's thumbnail is 16:9 at this width (50 × 28).
    static let rowThumbWidth: CGFloat = 50
    /// A session's stack of up to three thumbnails: each one sits this far right of the one behind it.
    static let stackOffset: CGFloat = 4
    static let stackDepth = 3
    /// Space between a row's thumbnail and its text, and inside the row.
    static let rowGap: CGFloat = 10
    static let rowPadding: CGFloat = 8
    /// A child item under its session is indented by this much.
    static let childIndent: CGFloat = 18
    static let chipHeight: CGFloat = 26
    static let chevronWidth: CGFloat = 14
    /// The rail beside a record's transcript or photos: cover, chips and chapters.
    static let railWidth: CGFloat = 280
    /// The room around the player inside its cell (T8.2).
    static let playerPadding: CGFloat = Space.l
}

/// Fixed geometry of the menu bar panel, so its height is known before SwiftUI lays it out and the
/// window can grow downward in one step.
enum PanelMetrics {
    static let width: CGFloat = 340
    static let ring: CGFloat = 6
    static let gap: CGFloat = 6
    static let cellPadding: CGFloat = 10
    static let headerHeight: CGFloat = 18
    static let headerGap: CGFloat = 8
    /// A video row: the 32 pt thumbnail plus 4 pt above and below.
    static let rowHeight: CGFloat = 40
    static let visibleRows = PanelLayout.visibleTrayRows
    /// The "+N more" line under four records.
    static let moreHeight: CGFloat = 28
    static let emptyHeight: CGFloat = 36
    static let actionsHeight: CGFloat = 50
    static let menuRowHeight: CGFloat = 30
    /// Padding around the menu rows.
    static let menuPadding: CGFloat = 2
    /// A divider with its margins.
    static let ruleHeight: CGFloat = 9
    static let buttonHeight: CGFloat = 40
    /// The unseen-answer dot on the menu bar icon, and the marker at the start of an answer row.
    static let dotSize: CGFloat = 6
    static let markerWidth: CGFloat = 14
    /// The ⌘1…⌘3 caps at the end of an answer row are quiet until needed.
    static let hintOpacity: Double = 0.55

    static let geometry = PanelGeometry(
        ring: ring, gap: gap, cellPadding: cellPadding, headerHeight: headerHeight, headerGap: headerGap,
        rowHeight: rowHeight, moreHeight: moreHeight, emptyHeight: emptyHeight, actionsHeight: actionsHeight,
        menuRowHeight: menuRowHeight, menuPadding: menuPadding, ruleHeight: ruleHeight)

    static func listHeight(rows: Int) -> CGFloat { PanelLayout.listHeight(rows: rows, in: geometry) }

    static func sessionHeight(rows: Int) -> CGFloat { PanelLayout.sessionHeight(rows: rows, in: geometry) }

    /// The Answers cell: nothing without chats, otherwise header and up to three rows.
    static func answersHeight(rows: Int) -> CGFloat { PanelLayout.answersHeight(rows: rows, in: geometry) }

    static func menuHeight(sessionEmpty: Bool) -> CGFloat {
        PanelLayout.menuHeight(sessionEmpty: sessionEmpty, in: geometry)
    }

    static func height(rows: Int, answers: Int) -> CGFloat {
        PanelLayout.height(trayRows: rows, answerRows: answers, in: geometry)
    }
}

/// The model picker's card grid and its version list.
enum PickerMetrics {
    static let popoverWidth: CGFloat = 320
    static let cardMinWidth: CGFloat = 150
    static let cardHeight: CGFloat = 36
    static let listMaxHeight: CGFloat = 280
    /// A picker whose provider cannot answer yet is drawn faded and takes no clicks.
    static let unavailableOpacity: Double = 0.5
    /// The radio mark every selectable row draws.
    static let radioSize: CGFloat = 16
    static let radioStroke: CGFloat = 1.5
    static let radioDot: CGFloat = 6
}

/// First-run and welcome surfaces (S-22).
extension Radius {
    /// The paste field and the step cards of the first-run page.
    static let welcome: CGFloat = 16
    /// The app mark's tile.
    static let mark: CGFloat = 22
}

extension Palette {
    /// The app mark's tile and its second quote mark.
    static let markGround = Color(red: 0x16 / 255, green: 0x21 / 255, blue: 0x3B / 255)
    static let markQuote = Color(white: 0.95)
    /// The knob of a switch.
    static let knob = Color.white
}

/// The small preview of a chat in `Recent` and in the panel's Answers: a thumbnail of its first record, or two, the
/// second peeking out behind the first.
enum PreviewMetrics {
    static let width: CGFloat = 36
    static let height: CGFloat = 20
    /// A second thumbnail sits this far to the right of, and above, the first.
    static let stackX: CGFloat = 4
    static let stackY: CGFloat = 3
    /// Space for the stack, so rows line up whether a chat shows one thumbnail or two.
    static let slotWidth = width + stackX
    static let slotHeight = height + stackY
}
