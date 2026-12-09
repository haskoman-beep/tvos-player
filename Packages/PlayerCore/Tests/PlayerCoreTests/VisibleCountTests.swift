import Foundation
import Testing
@testable import PlayerCore

// Final review F4: the home poster prefetch is suspended while no `HomeView` is visible. A rebuilt tab view can run
// the new view's `onAppear` before the old one's `onDisappear`; a count (not a bool) keeps it running then.

@Test func visibleCountSurvivesOverlappingAppearances() {
    var c = VisibleCount()
    #expect(!c.isVisible)
    c.appeared()
    #expect(c.isVisible)
    c.appeared()      // the new view appears first
    c.disappeared()   // then the old one goes
    #expect(c.isVisible)
    c.disappeared()
    #expect(!c.isVisible)
}

@Test func visibleCountClampsAtZero() {
    var c = VisibleCount()
    c.disappeared()   // a stray disappear before any appear
    #expect(!c.isVisible)
    c.appeared()
    #expect(c.isVisible)
    c.disappeared()
    #expect(!c.isVisible)
}
