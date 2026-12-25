import SwiftUI

/// Temporary: texts that are cut and texts that aren't, to see which the accessibility audit reports.
struct ClipControl: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Always cut because it has no room").lineLimit(1).frame(width: 120)
                Text("Cut large").lineLimit(1).frame(width: 120)
                Text("Cut by height").frame(width: 300, height: 24)
                Text("Cut by edge").fixedSize().frame(width: 100, height: 24, alignment: .leading).clipped()
                Text("Shrinks a lot").lineLimit(1).minimumScaleFactor(0.2).frame(width: 120)
                Text("emoji 🙈")
                WholeWords("Leaderboards Go").font(.brand(.headline, .semibold)).frame(width: 240)
                AddressText("To tester@example.com.")
                Text("fine")
            }
            .font(.caption)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .systemBackground))
    }
}
