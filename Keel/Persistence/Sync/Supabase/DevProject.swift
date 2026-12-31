#if DEBUG
import Foundation

/// The dev Supabase project (plan P3c): debug builds only, so no release build carries its address.
/// Internal and release builds get their own project's settings at P5.
enum DevProject {
    static let url = URL(string: "https://fvhivsajpszuoxhatquy.supabase.co")!
    /// Publishable: made to ship in apps; row-level security does the rest.
    static let publishableKey = "sb_publishable_F-zvynoPCzCAAf2yHzu4lQ_dCq-3DsU"
}
#endif
