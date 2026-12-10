import SwiftUI
import AVFoundation
import Photos
import Observation
import PhotosUI

/// Full-screen camera, like Apple's: live view, a big shutter, and your latest photo
/// in the bottom-left corner that opens the photo library. One page for both ways in.
/// Needs "Privacy - Camera Usage Description" and "Privacy - Photo Library Usage Description" in Info.
struct CaptureView: View {
    var onPhoto: (UIImage) -> Void                   // a photo just taken
    var onLibraryItem: (PhotosPickerItem) -> Void    // a photo picked from the library (keeps its GPS)

    @Environment(\.dismiss) private var dismiss
    @State private var camera = CameraController()
    @State private var libraryItem: PhotosPickerItem?
    @State private var latest: UIImage?
    @State private var flash = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.session)
                .ignoresSafeArea()

            Color.white
                .opacity(flash ? 0.7 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    .accessibilityLabel("Close")
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                HStack {
                    // latest photo → the library
                    PhotosPicker(selection: $libraryItem, matching: .images, preferredItemEncoding: .current) {
                        Group {
                            if let latest {
                                Image(uiImage: latest)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.white.opacity(0.15))
                            }
                        }
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white, lineWidth: 2))
                    }
                    .accessibilityLabel("Choose from photos")

                    Spacer()

                    Button(action: shoot) {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                            Circle().fill(.white).frame(width: 64, height: 64)
                        }
                    }
                    .disabled(!camera.ready)
                    .opacity(camera.ready ? 1 : 0.4)
                    .accessibilityLabel("Take photo")

                    Spacer()

                    Color.clear.frame(width: 54, height: 54)
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 20)
            }
        }
        .statusBarHidden()
        .task {
            await camera.start()
            latest = await LatestPhoto.load()
        }
        .onDisappear { camera.stop() }
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            onLibraryItem(item)
            dismiss()
        }
    }

    private func shoot() {
        withAnimation(.easeOut(duration: 0.08)) { flash = true }
        withAnimation(.easeIn(duration: 0.25).delay(0.08)) { flash = false }
        camera.capture { image in
            onPhoto(image)
            dismiss()
        }
    }
}

// MARK: - Camera

/// Starts the back camera and takes photos. The session runs on its own queue.
@Observable
final class CameraController {
    private let box = CameraSessionBox()
    var ready = false

    var session: AVCaptureSession { box.session }

    func start() async {
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
        default: allowed = false
        }
        guard allowed else { return }
        ready = await box.start()
    }

    func stop() { box.stop() }

    func capture(_ done: @escaping @MainActor (UIImage) -> Void) {
        guard ready else { return }
        box.capture { image in
            Task { @MainActor in done(image) }
        }
    }
}

/// The AVFoundation parts, kept off the main actor.
nonisolated final class CameraSessionBox: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "letter.camera")
    private var completion: (@Sendable (UIImage) -> Void)?

    func start() async -> Bool {
        await withCheckedContinuation { cont in
            queue.async {
                cont.resume(returning: self.configureAndRun())
            }
        }
    }

    private func configureAndRun() -> Bool {
        if session.inputs.isEmpty {
            session.beginConfiguration()
            session.sessionPreset = .photo
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                return false   // no camera (Simulator): the library button still works
            }
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
        }
        if !session.isRunning { session.startRunning() }
        return true
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func capture(_ done: @escaping @Sendable (UIImage) -> Void) {
        queue.async {
            self.completion = done
            self.output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else { return }
        let done = completion
        completion = nil
        done?(image)
    }
}

/// Live camera picture.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

// MARK: - Latest photo for the corner thumbnail

enum LatestPhoto {
    /// The newest photo in the library, small. nil if access isn't given (the corner then shows an icon).
    static func load() async -> UIImage? {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { return nil }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        guard let asset = PHAsset.fetchAssets(with: .image, options: options).firstObject else { return nil }

        let request = PHImageRequestOptions()
        request.deliveryMode = .highQualityFormat
        request.isNetworkAccessAllowed = true
        return await withCheckedContinuation { cont in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 160, height: 160),
                                                  contentMode: .aspectFill, options: request) { image, _ in
                cont.resume(returning: image)
            }
        }
    }
}
