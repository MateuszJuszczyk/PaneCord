import Testing
@testable import PaneCordKit

@Suite struct NestedCornerTests {
    @Test func innerCornersRunParallelToTheOuterOnes() {
        #expect(LayoutMetrics.innerRadius(20, inset: 8) == 12)
        #expect(LayoutMetrics.innerRadius(12, inset: 4) == 8)
        // Never below half, however large the inset is.
        #expect(LayoutMetrics.innerRadius(16, inset: 12) == 8)
        #expect(LayoutMetrics.innerRadius(14, inset: 40) == 7)
    }
}
