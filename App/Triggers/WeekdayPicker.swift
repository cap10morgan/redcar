import RedcarModel
import SwiftUI

struct WeekdayPicker: View {
    @Binding var weekdays: Set<Int>
    @ScaledMetric(relativeTo: .callout) private var size = 30

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Trigger.Schedule.weekOrder, id: \.self) { day in
                let isOn = weekdays.contains(day)
                Button {
                    if isOn { weekdays.remove(day) } else { weekdays.insert(day) }
                } label: {
                    Text(Calendar.current.veryShortStandaloneWeekdaySymbols[day - 1])
                        .font(.callout.weight(isOn ? .semibold : .regular))
                        .foregroundStyle(isOn ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                        .minimumScaleFactor(0.6)
                        // All seven have to fit across an iPhone.
                        .frame(width: min(size, 40), height: min(size, 40))
                        .background(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[day - 1])
                .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Days")
    }
}
