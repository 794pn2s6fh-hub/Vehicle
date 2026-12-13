import SwiftUI

/// Erosion's PlainToggle row without the optional info/warning accessory.
struct VehiclePlainToggle: View {
    let text: String
    let minVrs: Double
    let maxVrs: Double
    @Binding private var isOn: Bool

    init(
        _ text: String,
        minVrs: Double = 0.0,
        maxVrs: Double = 100.0,
        isOn: Binding<Bool>
    ) {
        self.text = text
        self.minVrs = minVrs
        self.maxVrs = maxVrs
        self._isOn = isOn
    }

    var body: some View {
        if doubleSysVrs() >= minVrs && doubleSysVrs() <= maxVrs {
            Toggle(isOn: $isOn) {
                HStack(spacing: 10) {
                    Text(text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
