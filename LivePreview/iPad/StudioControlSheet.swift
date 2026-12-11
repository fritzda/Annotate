import SwiftUI

/// Keep continuous changes under the user's finger. Apply them to the canvas as they edit.
struct StudioControlSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

struct StudioValueSlider: View {
    let title: String
    @State private var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let change: (Double) -> Void

    init(_ title: String, value: Double, in range: ClosedRange<Double>, step: Double,
         format: @escaping (Double) -> String, change: @escaping (Double) -> Void) {
        self.title = title
        _value = State(initialValue: value)
        self.range = range
        self.step = step
        self.format = format
        self.change = change
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
                .onChange(of: value) { _, new in change(new) }
        }
    }
}
