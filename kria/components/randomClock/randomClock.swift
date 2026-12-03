import SwiftUI

struct RandomClockFeatureView: View {
    @ObservedObject private var randomClockViewModel = RandomClockViewModel.shared
    let showsDetailsOnRight: Bool

    var body: some View {
        RandomClockCardView(randomClockViewModel: randomClockViewModel, showsDetailsOnRight: showsDetailsOnRight)
    }
}
