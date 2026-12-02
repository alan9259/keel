import Foundation

/// The content behind "Tell your friends": a short recommendation plus the app's
/// public link, handed to the iOS share sheet. Kept pure so the copy and the link
/// are unit-testable and there is exactly one place to set the URL at launch.
enum ShareInvite {
    /// Keel's public App Store listing (Apple ID 6813055804, TRY Keel Pty Ltd). The
    /// storefront is in the path on purpose: without one the link 404s in a desktop
    /// browser (checked 2 Dec 2026), while an iPhone opens the App Store app either way
    /// and moves an NZ account to its own store. The id form survives a listing rename.
    static let appStoreURL = URL(string: "https://apps.apple.com/au/app/id6813055804")!

    /// A warm, first-person recommendation. Most share destinations let her edit it
    /// before sending, so this is a friendly default, not a fixed script.
    static let message = "I've been using Keel, a gentle companion for perimenopause and menopause. Thought you might find it helpful too."

    /// Items for a `UIActivityViewController`: the note, then the link.
    static var activityItems: [Any] { [message, appStoreURL] }
}
