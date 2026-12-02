import SwiftUI
import UIKit

/// A file to hand to `ShareSheet`. Present it with `.sheet(item:)` so the sheet is built
/// from this value. `.sheet(isPresented:)` reading a separate `@State` URL showed an empty
/// sheet on the simulator: the content was built before the new URL reached it.
struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// The system share sheet (`UIActivityViewController`) for SwiftUI, used by "Tell your
/// friends", the GP Visit Summary and the backup export. `onFinish` runs when the share
/// completes or she cancels it: the moment a temp file handed to it can be deleted.
///
/// Don't rely on a `.sheet(item:)`'s `onDismiss` reading the item for that: SwiftUI has
/// already cleared it by then, which is why GP summary PDFs were never deleted (seen on
/// the simulator, 2 Dec 2026). Keep the file's URL separately.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onFinish: (() -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        Self.makeController(items: items, onFinish: onFinish)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}

    static func makeController(items: [Any], onFinish: (() -> Void)?) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish?() }
        return controller
    }
}
