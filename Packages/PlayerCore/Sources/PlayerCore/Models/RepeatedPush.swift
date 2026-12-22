import Foundation

/// A quick double press opens a page once: the same page again within `window` seconds is dropped while the page opened
/// by the first press is still on the stack.
public struct RepeatedPush<Page: Hashable> {
    /// About the time a page needs to slide in and take the focus.
    public static var window: Double { 0.7 }

    private var last: (page: Page, depth: Int, at: Double)?

    public init() {}

    /// `depth`: pages on the stack before this push; `now`: uptime in seconds.
    public mutating func allows(_ page: Page, depth: Int, now: Double) -> Bool {
        if let l = last, l.page == page, depth > l.depth, now - l.at < Self.window { return false }
        last = (page, depth, now)
        return true
    }
}
