import SwiftUI

struct CameraScreen: View {
    @StateObject private var camera = CameraManager()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: camera.session).ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomPanel
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)

            if camera.isPreparing {
                ProgressView("Abrindo câmera…")
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .onAppear { camera.prepareAndStart() }
        .alert("Câmera 17", isPresented: Binding(
            get: { camera.errorMessage != nil },
            set: { if !$0 { camera.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { camera.errorMessage = nil }
        } message: {
            Text(camera.errorMessage ?? "")
        }
    }

    private var topBar: some View {
        HStack {
            glassButton(system: "flashlight.off.fill") { }
            Spacer()
            Text("CÂMERA 17")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .tracking(1.8)
            Spacer()
            glassButton(system: "camera.rotate") { camera.switchCamera() }
        }
        .foregroundStyle(.white)
    }

    private var bottomPanel: some View {
        VStack(spacing: 16) {
            HStack {
                Menu {
                    ForEach(AudioInputMode.allCases) { mode in
                        Button {
                            camera.audioMode = mode
                        } label: {
                            if camera.audioMode == mode {
                                Label(mode.rawValue, systemImage: "checkmark")
                            } else {
                                Text(mode.rawValue)
                            }
                        }
                    }
                } label: {
                    Label(camera.audioMode.rawValue, systemImage: camera.audioMode == .muted ? "mic.slash" : "mic")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Spacer()
                Circle()
                    .fill(camera.isRecording ? Color.red : Color.white)
                    .frame(width: 10, height: 10)
                Text(camera.isRecording ? "REC" : "VÍDEO")
                    .font(.caption.weight(.semibold))
            }
            HStack {
                Spacer()
                Button {
                    camera.isRecording ? camera.stopRecording() : camera.startRecording()
                } label: {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 5).frame(width: 76, height: 76)
                        RoundedRectangle(cornerRadius: camera.isRecording ? 7 : 30)
                            .fill(.red)
                            .frame(width: camera.isRecording ? 28 : 60, height: camera.isRecording ? 28 : 60)
                    }
                }
                .accessibilityLabel(camera.isRecording ? "Parar gravação" : "Iniciar gravação")
                Spacer()
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
        .padding(.bottom, 18)
    }

    private func glassButton(system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 46, height: 46)
                .background(.ultraThinMaterial, in: Circle())
        }
    }
}
