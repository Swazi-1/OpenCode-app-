import SwiftUI

/// What the AI wants to know before it goes on.
struct Questions: View {
    let chat: ChatModel
    var body: some View {
        if let permission = chat.permissions.first {
            PermissionCard(chat: chat, permission: permission).id(permission.id)
        } else if let form = chat.forms.first {
            FormCard(chat: chat, form: form).id(form.id)
        }
    }
}

private struct PermissionCard: View {
    let chat: ChatModel
    let permission: Permission

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(permission.title).font(.headline).foregroundStyle(Theme.text)
            if let message = permission.message { Text(message).font(.subheadline).foregroundStyle(Theme.soft) }
            if !permission.resources.isEmpty {
                ScrollView {
                    Text(permission.resources.joined(separator: "\n")).font(Theme.mono).foregroundStyle(Theme.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 130)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .background(Theme.code, in: RoundedRectangle(cornerRadius: 12))
            }
            HStack(spacing: 8) {
                CardButton(title: "Deny") { chat.answer(permission, .reject) }
                if permission.canAlways { CardButton(title: "Always") { chat.answer(permission, .always) } }
                CardButton(title: "Allow once", main: true) { chat.answer(permission, .once) }
            }
        }
        .card()
    }
}

private struct FormCard: View {
    let chat: ChatModel
    let form: AskForm
    @State private var answers: [String: JSON] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(form.title).font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Button { chat.dismiss(form) } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.soft).frame(width: 36, height: 36) }.accessibilityLabel("Skip the question")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { ForEach(form.shown(answers)) { field($0) } }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            CardButton(title: "Answer", main: true) { chat.answer(form, answers) }.disabled(!form.isComplete(answers)).opacity(form.isComplete(answers) ? 1 : 0.5)
        }
        .card()
        .onAppear { for field in form.fields where !field.preset.isNull { answers[field.key] = field.preset } }
    }

    @ViewBuilder
    private func field(_ field: AskForm.Field) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = field.title, title != form.title { Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text) }
            if let about = field.about { Text(about).font(.footnote).foregroundStyle(Theme.soft) }
            switch field.kind {
            case .text: words(field, "Your answer")
            case let .number(whole):
                TextField("Number", text: Binding(get: { number(answers[field.key]) }, set: { text in
                    let value = Double(text.replacingOccurrences(of: ",", with: "."))
                    answers[field.key] = value.map { .number(whole ? $0.rounded() : $0) }
                }))
                .keyboardType(whole ? .numberPad : .decimalPad)
                .modifier(InputBox())
            case .yesNo:
                Toggle(isOn: Binding(get: { answers[field.key]?.bool ?? false }, set: { answers[field.key] = .bool($0) })) { Text("Yes").foregroundStyle(Theme.text) }
            case let .link(url): Link(destination: url) { Label(url.host() ?? "Open", systemImage: "arrow.up.right.square") }
            case .one, .many:
                ForEach(field.options) { option(field, $0) }
                if field.custom { words(field, "Something else") }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func number(_ answer: JSON?) -> String { answer?.double.map { $0.formatted(.number.grouping(.never)) } ?? "" }

    private func option(_ field: AskForm.Field, _ option: AskForm.Option) -> some View {
        let picked = field.kind == .many ? answers[field.key]?.array.contains(.string(option.value)) == true : answers[field.key] == .string(option.value)
        return Button {
            if field.kind == .many {
                var all = answers[field.key]?.array ?? []
                if picked { all.removeAll { $0 == .string(option.value) } } else { all.append(.string(option.value)) }
                answers[field.key] = .array(all)
            } else {
                answers[field.key] = .string(option.value)
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle").foregroundStyle(picked ? Theme.accent : Theme.soft)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).font(.subheadline).foregroundStyle(Theme.text)
                    if let about = option.about { Text(about).font(.caption).foregroundStyle(Theme.soft) }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Theme.code, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    /// Own words. Next to ready-made answers they count as one more answer.
    private func words(_ field: AskForm.Field, _ hint: String) -> some View {
        let known = Set(field.options.map(\.value))
        let read = { () -> String in
            if field.kind == .many { return answers[field.key]?.array.compactMap(\.string).first { !known.contains($0) } ?? "" }
            return answers[field.key]?.string.flatMap { known.contains($0) ? nil : $0 } ?? ""
        }
        return TextField(hint, text: Binding(get: read, set: { text in
            if field.kind == .many {
                let ready = answers[field.key]?.array.filter { known.contains($0.string ?? "") } ?? []
                answers[field.key] = .array(ready + (text.isEmpty ? [] : [.string(text)]))
            } else if !text.isEmpty || !read().isEmpty {
                answers[field.key] = text.isEmpty ? nil : .string(text)
            }
        }), axis: .vertical)
        .lineLimit(1...5)
        .modifier(InputBox())
    }
}

private struct InputBox: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.subheadline).foregroundStyle(Theme.text).padding(12).background(Theme.code, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct CardButton: View {
    let title: String
    var main = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(main ? .white : Theme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(main ? Theme.accent : Theme.bubble, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    func card() -> some View {
        padding(16)
            .background(Theme.box, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).stroke(Theme.line, lineWidth: 1) }
    }
}
