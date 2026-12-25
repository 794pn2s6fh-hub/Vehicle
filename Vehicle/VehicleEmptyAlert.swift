import SwiftUI

/// Matches Lara's PartyUI PlainAlert row, tinted with Vehicle's accent.
struct VehicleEmptyAlert: View {
    @Environment(\.vehicleAccentColor) private var accentColor
    let title: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(accentColor)
                .imageScale(.large)

            VStack(alignment: .leading) {
                Text(title)
                    .fontWeight(.medium)
                Text(text)
                    .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}
