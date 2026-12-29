import WidgetKit
import SwiftUI

@main
struct MemoWidgets: WidgetBundle {
    var body: some Widget {
        MemoListWidget()
        PetFeedingWidget()
        WalkWidget()
        MemoLiveActivity()
        WalkLiveActivity()
    }
}
