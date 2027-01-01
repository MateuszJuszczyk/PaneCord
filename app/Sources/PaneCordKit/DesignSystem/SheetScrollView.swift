import SwiftUI

/// A list in a sheet, with its scroll bar in the margin at the right edge of the sheet. In a
/// plain `ScrollView` the bar lies on the ends of the rows, where their buttons are.
struct SheetScrollView<Content: View>: View {
    /// The padding of the sheet around the list.
    var margin: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        // The room has to be in the content: a bar keeps clear of `contentMargins`.
        ScrollView { content.padding(.trailing, margin) }
            .padding(.trailing, -margin)
    }
}
