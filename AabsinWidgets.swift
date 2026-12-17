import SwiftUI
import WidgetKit

@main
struct AabsinWidgets: WidgetBundle {
    var body: some Widget {
        DeparturesWidget()
        ConnectionWidget()
        ShortcutWidget()
        TripLiveActivity()
    }
}
