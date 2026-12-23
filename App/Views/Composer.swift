import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The message box: text, attachments, the model, and send or stop.
struct Composer: View {
    @Bindable var chat: ChatModel
    var typing: FocusState<Bool>.Binding
    @Environment(AppModel.self) private var app
    @State private var picking = false
    @State private var photos = false
    @State private var photo: [PhotosPickerItem] = []
    @State private var camera = false
    @State private var files = false

    var body: some View {
        VStack(spacing: 8) {
            if !suggestions.isEmpty { commandList }
            VStack(alignment: .leading, spacing: 4) {
                if !chat.uploads.isEmpty { uploads }
                TextField("Ask OpenCode", text: $chat.draft, axis: .vertical)
                    .lineLimit(1...8)
                    .font(.body)
                    .foregroundStyle(Theme.text)
                    .focused(typing)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                    .accessibilityIdentifier("message")
                HStack(spacing: 4) {
                    addMenu
                    modelButton
                    Spacer(minLength: 4)
                    if chat.isRunning, !chat.canSend { stopButton } else { sendButton }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .background(Theme.box, in: RoundedRectangle(cornerRadius: 26))
            .overlay { RoundedRectangle(cornerRadius: 26).stroke(Theme.line, lineWidth: 1) }
            .contentShape(RoundedRectangle(cornerRadius: 26))
            .onTapGesture { typing.wrappedValue = true }
        }
        .sheet(isPresented: $picking) { ModelPicker(chat: chat).environment(app) }
        .photosPicker(isPresented: $photos, selection: $photo, maxSelectionCount: 8, matching: .images)
        .onChange(of: photo) { addPhotos() }
        .fileImporter(isPresented: $files, allowedContentTypes: [.item], allowsMultipleSelection: true, onCompletion: addFiles)
        .fullScreenCover(isPresented: $camera) { Camera { add(picture: $0) }.ignoresSafeArea() }
    }

    private var addMenu: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { photos = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) { Button("Camera", systemImage: "camera") { camera = true } }
            Button("Files", systemImage: "folder") { files = true }
            Button("Paste picture", systemImage: "doc.on.clipboard") {
                if let image = UIPasteboard.general.image { add(picture: image) } else { app.problem = "There is no picture to paste." }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text).frame(width: 40, height: 40).contentShape(Circle())
        }
        .accessibilityLabel("Add")
        .accessibilityIdentifier("add")
    }

    private var modelButton: some View {
        Button { picking = true } label: {
            HStack(spacing: 5) {
                Text(app.model(chat.model)?.name ?? chat.model?.id ?? "Choose a model").foregroundStyle(Theme.text).lineLimit(1)
                if let effort = chat.model?.effort { Text(effort.capitalizedFirst).foregroundStyle(Theme.soft).lineLimit(1).fixedSize() }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Theme.soft)
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model: " + (app.model(chat.model)?.name ?? "none"))
        .accessibilityIdentifier("model")
    }

    private var sendButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            chat.send()
        } label: {
            Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(.white).frame(width: 38, height: 38)
                .background(chat.canSend ? Theme.accent : Theme.accent.opacity(0.35), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!chat.canSend)
        .accessibilityLabel("Send")
        .accessibilityIdentifier("send")
    }

    private var stopButton: some View {
        Button { chat.stop() } label: {
            Image(systemName: "stop.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.page).frame(width: 38, height: 38).background(Theme.text, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
        .accessibilityIdentifier("stop")
    }

    // MARK: Commands

    private var suggestions: [Command] {
        guard chat.draft.hasPrefix("/"), !chat.draft.contains(where: \.isWhitespace) else { return [] }
        let typed = chat.draft.dropFirst().lowercased()
        return app.commands.filter { $0.name.lowercased().hasPrefix(typed) }
    }

    private var commandList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(suggestions) { command in
                    Button { chat.draft = "/\(command.name) " } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("/" + command.name).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                            if let about = command.about { Text(about).font(.caption).foregroundStyle(Theme.soft).lineLimit(1) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: min(CGFloat(suggestions.count) * 56 + 12, 240))
        .background(Theme.box, in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).stroke(Theme.line, lineWidth: 1) }
    }

    // MARK: Attachments

    private var uploads: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(chat.uploads) { file in
                    Group {
                        if file.isPicture, let image = UIImage(data: file.data) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64)
                        } else {
                            VStack(spacing: 4) { Image(systemName: "doc.text"); Text(file.name).font(.caption2).lineLimit(1) }
                                .foregroundStyle(Theme.soft).padding(6).frame(width: 90, height: 64).background(Theme.bubble)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        Button { chat.uploads.removeAll { $0.id == file.id } } label: {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.7)).font(.system(size: 20)).padding(3)
                        }
                        .accessibilityLabel("Remove \(file.name)")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
        }
    }

    private func add(picture: UIImage) {
        guard let upload = Upload(picture: picture) else { return app.problem = "The picture could not be read." }
        chat.uploads.append(upload)
    }

    private func addPhotos() {
        let items = photo
        guard !items.isEmpty else { return }
        photo = []
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { add(picture: image) } else { app.problem = "A photo could not be read." }
            }
        }
    }

    private func addFiles(_ result: Result<[URL], any Error>) {
        do {
            for url in try result.get() { chat.uploads.append(try Upload(file: url)) }
        } catch {
            app.problem = error.localizedDescription
        }
    }
}

extension Upload {
    /// Small enough for mobile data, large enough to read a screenshot.
    init?(picture: UIImage, longest: CGFloat = 2000) {
        let wide = max(picture.size.width, picture.size.height) * picture.scale
        guard wide > 0 else { return nil }
        let factor = min(1, longest / wide) * picture.scale
        let size = CGSize(width: picture.size.width * factor, height: picture.size.height * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { canvas in
            UIColor.white.setFill()
            canvas.fill(CGRect(origin: .zero, size: size))
            picture.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = small.jpegData(compressionQuality: 0.85) else { return nil }
        self.init(name: "photo.jpg", mime: "image/jpeg", data: data)
    }

    struct Problem: LocalizedError { var errorDescription: String? }

    init(file: URL) throws {
        let allowed = file.startAccessingSecurityScopedResource()
        defer { if allowed { file.stopAccessingSecurityScopedResource() } }
        let name = file.lastPathComponent
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 10_000_000 else { throw Problem(errorDescription: "\(name) is larger than 10 MB.") }
        let data = try Data(contentsOf: file)
        let type = UTType(filenameExtension: file.pathExtension)
        if type?.conforms(to: .image) == true, let image = UIImage(data: data), var upload = Upload(picture: image) {
            upload.name = file.deletingPathExtension().lastPathComponent + ".jpg"
            self = upload
        } else if type?.conforms(to: .pdf) == true {
            self.init(name: name, mime: "application/pdf", data: data)
        } else if String(data: data, encoding: .utf8) != nil {
            self.init(name: name, mime: "text/plain", data: data)
        } else {
            throw Problem(errorDescription: "\(name) can't be sent. Pictures, PDFs and text files work.")
        }
    }
}

private struct Camera: UIViewControllerRepresentable {
    let done: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: Camera
        init(_ parent: Camera) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.done(image) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
