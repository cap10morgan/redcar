import SwiftUI

struct TriggersView: View {
    /// Empty to begin with, so every category starts collapsed.
    @State private var expanded: Set<TriggerCategory.ID> = []

    var body: some View {
        List(TriggerCategory.starters) { category in
            DisclosureGroup(isExpanded: isExpanded(category)) {
                ForEach(category.triggers) { trigger in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trigger.name)
                        Text(trigger.action)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            } label: {
                Label(category.name, systemImage: category.systemImage)
                    .font(.headline)
            }
        }
        .navigationTitle("Triggers")
    }

    private func isExpanded(_ category: TriggerCategory) -> Binding<Bool> {
        Binding {
            expanded.contains(category.id)
        } set: { isExpanded in
            if isExpanded {
                expanded.insert(category.id)
            } else {
                expanded.remove(category.id)
            }
        }
    }
}
