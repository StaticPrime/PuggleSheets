import AppKit
import CloudKit
import PuggleSheetsKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MenuBuilder.makeMainMenu()
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
        CollaborationController.shared = CollaborationController(service: makeCollaborationService())
        // The splash screen and the update check, before any spreadsheet opens.
        let updates = UpdateController.shared
        updates.onHandoff = { LaunchHandoff($0)?.perform() }
        updates.handoffsForOpenDocuments = { LaunchHandoff.forOpenSharedCopies() }
        updates.start()
    }

    // MARK: Opening spreadsheets, once the app has opened (see UpdateController)

    func application(_ application: NSApplication, open urls: [URL]) {
        UpdateController.shared.whenLaunched(opening: urls)
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        UpdateController.shared.whenLaunchedOpenUntitled()
        return true
    }

    /// Never while macOS's installer is changing the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        UpdateController.shared.isInstalling ? .terminateCancel : .terminateNow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // AppKit opens no untitled spreadsheet while the splash screen is up, so the update controller does, when this
        // launch is one that would have.
        UpdateController.shared.launchIsDefault = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        CollaborationController.shared.start()
        #if DEBUG
        DebugLaunchOptions.runIfRequested()
        SelfTest.runIfRequested()
        #endif
    }

    /// iCloud, where spreadsheets are shared; in debug runs that ask for it, a stand-in for it.
    private func makeCollaborationService() -> CollaborationService {
        #if DEBUG
        if StandInCloud.isRequested { return StandInCollaboration(me: StandInCloud.me, cloud: .shared) }
        #endif
        if CloudKitCollaboration.isEntitled { return CloudKitCollaboration() }
        return UnavailableCollaboration(reason: "Sharing goes through iCloud, which this copy of PuggleSheets isn’t signed to use.")
    }

    // MARK: Shared spreadsheets

    /// Joins a spreadsheet someone shared, from the link they sent, and opens it.
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        UpdateController.shared.whenLaunched(handoff: metadata.share.url.map { LaunchHandoff.invitation($0).encoded }) {
            CollaborationController.shared.accept(metadata)
        }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        CollaborationController.shared.receivedPush(userInfo)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showAboutWindow(_ sender: Any?) { AboutWindowController.show() }

    /// PuggleSheets ▸ Check for Updates…: what it finds shows on the window in front, or on a spreadsheet's.
    @objc func checkForUpdates(_ sender: Any?) {
        let spreadsheet = NSApp.orderedWindows.first { $0.isVisible && $0.windowController is DocumentWindowController }
        UpdateController.shared.checkForUpdates(in: NSApp.mainWindow ?? NSApp.keyWindow ?? spreadsheet)
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.show() }
}

/// Something PuggleSheets was asked to open as it started, kept for the new version when it restarts to finish
/// updating first (spreadsheets with files are opened in the new version directly).
enum LaunchHandoff: Codable {
    /// An invitation link to a spreadsheet someone shared.
    case invitation(URL)
    /// A spreadsheet someone shares, open here or named by a notification.
    case shared(id: UUID, ownerID: String, title: String)

    var encoded: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    init?(_ encoded: String) {
        guard let handoff = try? JSONDecoder().decode(LaunchHandoff.self, from: Data(encoded.utf8)) else { return nil }
        self = handoff
    }

    func perform() {
        guard let controller = CollaborationController.shared else { return }
        switch self {
        case let .invitation(url):
            controller.openInvitationLink(url) { error in
                guard let error else { return }
                let alert = NSAlert()
                alert.messageText = "The shared spreadsheet couldn’t be opened."
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        case let .shared(id, ownerID, title):
            let entry = controller.sharedWithMe.first { $0.id == id } ?? SharedDocumentEntry(id: id, title: title, ownerName: "", ownerID: ownerID)
            controller.openShared(entry)
        }
    }

    /// The open spreadsheets someone else shares, which have no file of their own here.
    static func forOpenSharedCopies() -> [String] {
        NSDocumentController.shared.documents.compactMap { ($0 as? SpreadsheetDocument)?.sharedCopy }.map {
            LaunchHandoff.shared(id: $0.id, ownerID: $0.ownerID, title: $0.title).encoded
        }
    }
}

#if DEBUG
/// Launch arguments used during development to check rendering without manual interaction:
/// `-PSSampleDocument YES` fills new spreadsheets with sample content, and
/// `-PSSnapshot <file name>` writes a PNG of the first window to the app's temporary folder and quits.
/// `-PSAppearance dark` (or `light`) sets the app's appearance whatever the Mac's own (its windows stay light), and
/// `-PSFrostedGlass YES` shows the glass of macOS 14 and 15 (see `GlassLook`).
enum DebugLaunchOptions {
    static var wantsSample: Bool { UserDefaults.standard.bool(forKey: "PSSampleDocument") }

    /// `-PSBenchmark YES`: fills a sheet with 100,000 cells and times recalculation and redrawing.
    static func runBenchmark() {
        guard UserDefaults.standard.bool(forKey: "PSBenchmark") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let window = NSApp.windows.compactMap({ $0.windowController as? DocumentWindowController }).first,
                  let document = window.spreadsheet else { return }
            var sheet = Sheet(name: "Benchmark", rowCount: 5000, columnCount: 26)
            var cells: [CellAddress: Cell] = [:]
            for row in 0..<4000 {
                for column in 0..<25 {
                    let address = CellAddress(row: row, column: column)
                    switch column % 5 {
                    case 0: cells[address] = Cell(value: .number(Double(row * 25 + column)))
                    case 1: cells[address] = Cell(value: .text("Item \(row)"))
                    case 2: cells[address] = Cell(formula: "=A\(row + 1)*2")
                    case 3: cells[address] = Cell(value: .number(Double(row) / 7), format: { var f = CellFormat(); f.numberFormat = "#,##0.00"; return f }())
                    default: cells[address] = Cell(formula: "=SUM(A\(row + 1):D\(row + 1))")
                    }
                }
            }
            sheet.setCells(cells)
            document.workbook = Workbook(sheets: [sheet])
            let start = Date()
            window.controller.reloadFromDocument()
            print(String(format: "BENCHMARK: load and recalculate %d cells: %.0f ms", cells.count, Date().timeIntervalSince(start) * 1000))
            let grid = window.grid
            let drawStart = Date()
            for step in 0..<30 {
                grid.setScrollOffset(CGPoint(x: CGFloat(step * 37), y: CGFloat(step * 911)))
                grid.display()
            }
            print(String(format: "BENCHMARK: draw: %.1f ms per frame", Date().timeIntervalSince(drawStart) * 1000 / 30))
            let editStart = Date()
            window.controller.commitInput("5", at: CellAddress(row: 10, column: 0))
            print(String(format: "BENCHMARK: edit and recalculate: %.1f ms", Date().timeIntervalSince(editStart) * 1000))
            fflush(stdout)
            exit(0)
        }
    }

    static func runIfRequested() {
        if let appearance = UserDefaults.standard.string(forKey: "PSAppearance") {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        runBenchmark()
        guard let name = UserDefaults.standard.string(forKey: "PSSnapshot") else { return }
        let defaults = UserDefaults.standard
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard let controller = NSApp.windows.compactMap({ $0.windowController as? DocumentWindowController }).first else { return }
            // Shown in front, as it's used; `-PSInactive YES` leaves it behind other apps' windows, to check how it
            // looks there.
            if !defaults.bool(forKey: "PSInactive") {
                NSApp.activate()
                controller.window?.makeKeyAndOrderFront(nil)
            }
            let width = defaults.double(forKey: "PSWindowWidth")
            if width > 0, let window = controller.window {
                window.setContentSize(NSSize(width: width, height: window.contentLayoutRect.height))
            }
            let zoom = defaults.double(forKey: "PSZoom")
            if zoom > 0 { controller.setZoom(zoom) }
            if let sheet = defaults.string(forKey: "PSSheet"), let index = controller.controller.workbook.sheetIndex(named: sheet) {
                controller.controller.showSheet(id: controller.controller.workbook.sheets[index].id)
            }
            if let reference = defaults.string(forKey: "PSSelect"), let range = CellRange(a1: reference) {
                controller.controller.selection = GridSelection(range: range)
            }
            if let text = defaults.string(forKey: "PSType") {
                controller.grid.beginEditing(replacingWith: text, entry: .replace)
            }
            if let name = defaults.string(forKey: "PSWriteFile"),
               let format = SpreadsheetFileFormat(typeName: (name as NSString).pathExtension) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                let data = try? SpreadsheetIO.write(controller.controller.workbook, activeSheet: controller.controller.activeSheetIndex, format: format)
                print("PSWriteFile: \((try? data?.write(to: url)) != nil ? "wrote" : "failed") \(url.path)")
            }
            if let query = defaults.string(forKey: "PSFind") {
                controller.find.show()
                controller.find.state.query = query
                controller.find.search()
            }
            if let query = defaults.string(forKey: "PSFindReplace") {
                controller.findReplace.state.options.query = query
                controller.findReplace.state.options.replacement = defaults.string(forKey: "PSReplaceWith") ?? ""
                controller.showFindReplace()
                if defaults.bool(forKey: "PSReplaceAll") { controller.findReplace.replaceAll() } else { controller.findReplace.find() }
            }
            if let name = defaults.string(forKey: "PSWritePDF") {
                var settings = PrintSettings()
                settings.pageNumbers = true
                settings.sheetName = true
                let view = PrintPagesView(controller: controller.controller, settings: settings, title: controller.state.title)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                print("PSWritePDF: \(view.pages.count) pages, \((try? view.pdfData().write(to: url)) != nil ? "wrote" : "failed") \(url.path)")
            }
            if defaults.bool(forKey: "PSPrintSettings") { controller.showPrintSettings(export: false) }
            let sheet = controller.controller.sheet
            if defaults.bool(forKey: "PSSelectObject"), let object = sheet.objects.first { controller.controller.selectedObjectID = object.id }
            if defaults.bool(forKey: "PSChartEditor"), let chart = sheet.objects.first(where: { $0.chart != nil }) { controller.showChartEditor(chart.id) }
            if defaults.bool(forKey: "PSPivotEditor"), let pivot = sheet.pivotTables.first { controller.showPivotEditor(pivot.id) }
            if defaults.bool(forKey: "PSFilterView"), let view = sheet.filterViews.first { controller.controller.openFilterView(view.id) }
            if defaults.bool(forKey: "PSLinkEditor") { controller.showLinkEditor() }
            if defaults.bool(forKey: "PSShowNote"), let noted = sheet.cells.first(where: { $0.value.note != nil })?.key {
                controller.grid.hoveredAddress = noted
                controller.updateNotePopup()
            }
            if defaults.bool(forKey: "PSCommentCard"), let commented = sheet.cells.first(where: { $0.value.comment != nil })?.key {
                controller.controller.selection = GridSelection(commented)
            }
            if defaults.bool(forKey: "PSShowProtected") { controller.grid.showsProtectedRanges = true }
            if defaults.bool(forKey: "PSShowFormulas") { controller.grid.showsFormulas = true }
            if defaults.bool(forKey: "PSTableSettings"), let table = sheet.tables.first {
                controller.controller.selection = GridSelection(table.range.start)
                controller.showTableSettings(table.id)
            }
            if defaults.bool(forKey: "PSSlicerEditor"), let slicer = sheet.objects.first(where: { $0.slicer != nil }) {
                controller.showSlicerEditor(slicer.id)
            }
            switch defaults.string(forKey: "PSSidebar") {
            case "comments": controller.showSidebar(.comments)
            case "protections": controller.showSidebar(.protections)
            case "columnStats": controller.showSidebar(.columnStats)
            default: break
            }
            if defaults.bool(forKey: "PSFormulaBarEdit") {
                controller.window?.makeFirstResponder(controller.formulaBar.field)
            }
            switch defaults.string(forKey: "PSSidebar") {
            case "conditionalFormatting": controller.showSidebar(.conditionalFormatting)
            case "dataValidation": controller.showSidebar(.dataValidation)
            case "alternatingColors": controller.showSidebar(.alternatingColors)
            case "namedRanges": controller.showSidebar(.namedRanges)
            default: break
            }
            if let column = defaults.object(forKey: "PSFilterColumn") as? String, let index = Int(column),
               let rect = controller.grid.filterButtonRect(column: index) {
                controller.showFilterPopover(column: index, at: rect)
            }
            if defaults.bool(forKey: "PSCollaborationDemo") { CollaborationDemo.start(controller) }
            switch defaults.string(forKey: "PSOpenSheet") {
            case "shortcuts": controller.psShowShortcuts(nil)
            case "settings": SettingsWindowController.show()
            case "collaborate":
                DispatchQueue.main.asyncAfter(deadline: .now() + (defaults.bool(forKey: "PSCollaborationDemo") ? 1.6 : 0)) {
                    controller.showCollaborate()
                }
            default: break
            }
            if defaults.bool(forKey: "PSShowAbout"), let appMenu = NSApp.mainMenu?.items.first?.submenu {
                appMenu.performActionForItem(at: appMenu.indexOfItem(withTitle: "About PuggleSheets"))
            }
            if defaults.bool(forKey: "PSNoteEditor") { controller.showNoteEditor(at: controller.controller.selection.active) }
            if defaults.bool(forKey: "PSImportBanner") {
                controller.state.banner = "This is a copy of “Budget.ods”. PuggleSheets can’t keep sparklines yet, so your original file was left untouched. Saving creates a new file."
            }
            if defaults.bool(forKey: "PSCheckForUpdates"), let appMenu = NSApp.mainMenu?.items.first?.submenu {
                appMenu.performActionForItem(at: appMenu.indexOfItem(withTitle: "Check for Updates…"))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (defaults.bool(forKey: "PSCollaborationDemo") ? 5.0 : 2.5)) {
            snapshot(name)
        }
    }

    // MARK: Snapshots

    /// Writes a PNG of the first window, with whatever of the app's is open over it, then quits.
    private static func snapshot(_ name: String) {
        let defaults = UserDefaults.standard
        let windows = NSApp.windows.filter { $0.isVisible && $0.frame.width > 1 }
        guard let documentWindow = windows.first(where: { $0.windowController is DocumentWindowController }) else {
            print("PSSnapshot: no document window")
            NSApp.terminate(nil)
            return
        }
        // The splash screen or an update's progress, Settings and About are drawn on their own, as is the Find and
        // replace panel with `-PSSnapshotPanel YES`.
        let update = windows.first { $0.windowController is UpdateWindowController }
        let about = windows.first { $0.windowController is AboutWindowController }
        let panel = documentWindow.childWindows?.first { $0 is NSPanel && $0.isVisible && defaults.bool(forKey: "PSSnapshotPanel") }
        let base = update ?? SettingsWindowController.visibleWindow ?? about ?? panel ?? documentWindow
        // Over the spreadsheet's window go its popovers, panels and sheet, the highest first.
        let over = base === documentWindow
            ? windows.filter { $0 !== base && $0.frame.intersects(base.frame) }.sorted { $0.level.rawValue > $1.level.rawValue }
            : []
        let shown = over + [base]
        print("PSSnapshot: window=\(base.frame.size)")
        let png = composite(shown)
            ?? (base.contentView?.superview ?? base.contentView).flatMap { view -> Data? in
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
                view.cacheDisplay(in: view.bounds, to: rep)
                return rep.representation(using: .png, properties: [:])
            }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? png?.write(to: url)
        print("PSSnapshot: \(url.path)")
        // The app's temporary folder is in its container, so `-PSSnapshotPrint YES` prints the picture too.
        if defaults.bool(forKey: "PSSnapshotPrint"), let png { print("PSSnapshotData: " + png.base64EncodedString()) }
        // Exit directly: quitting normally would wait on any open sheet or unsaved-changes prompt.
        fflush(stdout)
        exit(0)
    }

    /// The windows (front first) as the window server draws them together, over their own part of the screen (through
    /// `CGWindowListCreateImageFromArray`, looked up at run time: it's deprecated, but a debug build may still use it).
    /// What's behind a window doesn't show through it in a picture.
    private static func composite(_ windows: [NSWindow]) -> Data? {
        typealias Create = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray"),
              let screen = NSScreen.screens.first else { return nil }
        let create = unsafeBitCast(symbol, to: Create.self)
        let frame = windows.dropFirst().reduce(windows[0].frame) { $0.union($1.frame) }
        // Core Graphics counts down from the top of the first screen.
        let bounds = CGRect(x: frame.minX, y: screen.frame.height - frame.maxY, width: frame.width, height: frame.height)
        var numbers = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
        guard let array = CFArrayCreate(kCFAllocatorDefault, &numbers, numbers.count, nil),
              // At full resolution, without the windows' frames (kCGWindowImageBoundsIgnoreFraming, BestResolution).
              let image = create(bounds, array, 1 << 0 | 1 << 3)?.takeRetainedValue() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

/// `-PSCollaborationDemo YES` (with `-PSStandInCloud YES`) shares the window's spreadsheet on the stand-in "iCloud"
/// with two people, who open it, type and comment, for screenshots of a shared spreadsheet. `-PSDemoOffline YES` then
/// takes this Mac offline, to show a shared spreadsheet while iCloud can't be reached.
enum CollaborationDemo {
    static let ana = StandInPerson(Collaborator(id: "ana@example.com", name: "Ana Lopez", address: "ana@example.com"))
    static let ben = StandInPerson(Collaborator(id: "ben@example.com", name: "Ben Carter", address: "ben@example.com"))

    static func start(_ controller: DocumentWindowController) {
        guard let document = controller.spreadsheet else { return }
        SpreadsheetCollaboration.noticeDelay = 3
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Team budget.xlsx")
        document.save(to: url, ofType: SpreadsheetFileFormat.xlsx.typeIdentifier, for: .saveAsOperation) { _ in
            MainActor.assumeIsolated {
                CollaborationController.shared.share(document, in: controller, access: .invited, permission: .edit) { _ in
                    guard let id = document.collaboration?.id else { return }
                    let service = CollaborationController.shared.service
                    service.invite("ana@example.com", permission: .edit, to: id) { result in
                        if case let .success(sharing) = result { document.collaboration?.sharingUpdated(sharing) }
                    }
                    service.invite("ben@example.com", permission: .comment, to: id) { result in
                        if case let .success(sharing) = result { document.collaboration?.sharingUpdated(sharing) }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        ana.join(id)
                        ben.join(id)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        ana.type("Updated by Ana", in: "A1")
                        ben.comment("Can we add a column for next month?", on: "B2")
                    }
                    if UserDefaults.standard.bool(forKey: "PSDemoOffline") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { StandInCloud.shared.isReachable = false }
                    }
                }
            }
        }
    }
}
#endif
