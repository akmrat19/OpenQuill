import SwiftUI

@main
struct OpenQuillApp: App {
    @StateObject private var library = Library()

    var body: some Scene {
        WindowGroup {
            LibraryView().environmentObject(library)
        }
    }
}
