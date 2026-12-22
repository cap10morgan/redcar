import RedcarModel
import SwiftUI

struct WeekdayPicker: View {
    @Binding var weekdays: Set<Int>

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Trigger.Schedule.weekOrder, id: \.self) { day in
                let isOn = weekdays.contains(day)
                Button {
                    if isOn { weekdays.remove(day) } else { weekdays.insert(day) }
                } label: {
                    Text(Calendar.current.veryShortStandaloneWeekdaySymbols[day - 1])
                        .font(.callout.weight(isOn ? .semibold : .regular))
                        .foregroundStyle(isOn ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
                        .frame(minWidth: 30, minHeight: 30)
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
