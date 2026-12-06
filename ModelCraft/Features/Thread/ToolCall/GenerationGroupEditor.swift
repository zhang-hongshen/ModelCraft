import SwiftUI

struct GenerationVariantEditor: View {
    let prompt: String
    let onSubmit: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editedPrompt: String
    @State private var error: String?

    init(prompt: String, onSubmit: @escaping (String) throws -> Void) {
        self.prompt = prompt
        self.onSubmit = onSubmit
        _editedPrompt = State(initialValue: prompt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Variant").font(.headline)
            TextField("Prompt", text: $editedPrompt, axis: .vertical)
                .lineLimit(4...8)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Generate") {
                    do {
                        try onSubmit(editedPrompt)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedPrompt.isEmpty || trimmedPrompt == prompt)
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
        }
        .padding()
        .frame(width: 440)
    }

    private var trimmedPrompt: String { editedPrompt.trimmingCharacters(in: .whitespacesAndNewlines) }
}
