import SwiftUI

/// Leave partial edits in the field editor. Updating linked dimensions while
/// typing would make Escape unable to restore the original crop and output.
struct IntegerField: NSViewRepresentable {
    let title: String
    @Binding var value: Int

    init(_ title: String, value: Binding<Int>) {
        self.title = title
        _value = value
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.alignment = .right
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.cell?.sendsActionOnEndEditing = true
        field.target = field
        field.action = #selector(Field.commit)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.setAccessibilityLabel(title)
        field.isEnabled = context.environment.isEnabled
        field.value = $value
        if field.currentEditor() == nil { field.stringValue = String(value) }
    }

    final class Field: NSTextField {
        var value: Binding<Int>?

        @objc func commit() {
            guard let value else { return }
            if let number = Int(stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
               number != value.wrappedValue {
                value.wrappedValue = number
            }
            stringValue = String(value.wrappedValue)
        }

        func discard() {
            abortEditing()
            if let value { stringValue = String(value.wrappedValue) }
        }
    }
}
