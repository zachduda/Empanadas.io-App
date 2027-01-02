import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ConversationView {
    @ViewBuilder
    var photoButton: some View {
        Group {
            if PhotoCamera.isAvailable || canPastePhoto {
                Menu {
                    Button { choosingPhotos = true } label: { Label("Choose Photos", systemImage: "photo.on.rectangle") }
                    if PhotoCamera.isAvailable {
                        Button(action: takePhoto) { Label("Take Photo", systemImage: "camera") }
                    }
                    if canPastePhoto {
                        Button(action: pastePhoto) { Label("Paste Photo", systemImage: "doc.on.clipboard") }
                    }
                } label: {
                    photoButtonLabel
                }
            } else {
                Button { choosingPhotos = true } label: { photoButtonLabel }
            }
        }
        .disabled(conversation.editing != nil || conversation.photos.room <= 0)
        .accessibilityLabel("Add Photos")
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { canPastePhoto = UIPasteboard.general.hasImages }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            canPastePhoto = UIPasteboard.general.hasImages
        }
    }

    private var photoButtonLabel: some View {
        Image(systemName: "photo.circle.fill")
            .font(.largeTitle)
            .symbolRenderingMode(.hierarchical)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            // Larger, the buttons squeeze the box.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// The ones picked, above the box.
    var photoStrip: some View {
        let items = conversation.photos.items
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    ZStack {
                        if let ready = item.ready {
                            PhotoPicture(photo: ready.preview)
                                .accessibilityLabel("Photo \(index + 1) of \(items.count)")
                        } else {
                            PhotoProgress(done: item.progress)
                        }
                    }
                    .frame(width: 84, height: 84)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        Button {
                            withAnimation(.snappy) { conversation.photos.remove(item) }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.65))
                                .padding(4)
                                .frame(width: 44, height: 44, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Don't Send This Photo")
                    }
                    // Larger, the button covers the photo.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var photoScreens: some View {
        alerts
        .closesOnNavigation($choosingPhotos)
        .photosPicker(isPresented: $choosingPhotos, selection: $chosenPhotos, maxSelectionCount: max(1, conversation.photos.room),
                      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .onChange(of: chosenPhotos) { _, chosen in
            guard !chosen.isEmpty else { return }
            chosenPhotos = []
            conversation.attach(chosen.map { item in { try await item.loadTransferable(type: Data.self) } })
        }
        .closesOnNavigation($takingPhoto)
        .fullScreenCover(isPresented: $takingPhoto) {
            PhotoCamera { image in
                takingPhoto = false
                if let image { conversation.attach([{ image.jpegData(compressionQuality: 0.95) }]) }
            }
            .ignoresSafeArea()
        }
        .alert("Camera Not Allowed", isPresented: $cameraNotAllowed) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow Empanadas.io to use the camera in Settings to take photos here.")
        }
        .closesOnNavigation(Binding(get: { viewingPhoto != nil }, set: { if !$0 { viewingPhoto = nil } }))
        .fullScreenCover(item: $viewingPhoto) { PhotoViewer(message: $0, sender: conversation.writer(of: $0)) }
        .onChange(of: viewingPhoto.flatMap { conversation.message($0.id)?.deleted } ?? false) { _, deleted in
            if deleted { viewingPhoto = nil }
        }
        .dropDestination(for: DroppedPhoto.self) { dropped, _ in
            guard conversation.takesPhotos, conversation.editing == nil, !dropped.isEmpty else { return false }
            conversation.attach(dropped.map { photo in { photo.data } })
            return true
        }
    }

    private func takePhoto() {
        Task {
            if await PhotoCamera.isAllowed() { takingPhoto = true } else { cameraNotAllowed = true }
        }
    }

    /// As it was copied, else as the system draws it. A GIF is often copied with a still picture beside it.
    private func pastePhoto() {
        let board = UIPasteboard.general
        for type in [UTType.gif, .heic, .heif, .jpeg, .png, .webP, .tiff, .bmp] {
            guard let data = board.data(forPasteboardType: type.identifier) else { continue }
            conversation.attach([{ data }])
            return
        }
        if let image = board.image { conversation.attach([{ image.pngData() }]) }
    }

    func sharePhoto(_ message: DirectMessage) {
        Task {
            do {
                ShareSheet.present([try await MessagePhotos.shared.whole(message, account: model.account).shareable()])
            } catch {
                conversation.actionError = (error as? MessagePhotos.Trouble)?.text ?? error.localizedDescription
            }
        }
    }
}

/// How far a photo's compressing has got.
struct PhotoProgress: View {
    let done: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: 4)
            Circle()
                .trim(from: 0, to: done)
                .stroke(.tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.2), value: done)
            Text(done, format: .percent.precision(.fractionLength(0)))
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(7)
        }
        .frame(width: 48, height: 48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Compressing the photo")
        .accessibilityValue(Text(done, format: .percent.precision(.fractionLength(0))))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
