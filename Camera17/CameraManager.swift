import AVFoundation
import Combine
import Foundation

enum AudioInputMode: String, CaseIterable, Identifiable {
    case bluetooth = "Bluetooth"
    case muted = "Sem microfone"
    case iphone = "iPhone"
    var id: String { rawValue }
}

@MainActor
final class CameraManager: ObservableObject {
    let session = AVCaptureSession()
    @Published var isPreparing = true
    @Published var errorMessage: String?
    @Published var audioMode: AudioInputMode = .bluetooth
    @Published var cameraPosition: AVCaptureDevice.Position = .back
    @Published var isRecording = false
    @Published var bluetoothInputAvailable = false
    private let queue = DispatchQueue(label: "Camera17.capture")
    private let movieOutput = AVCaptureMovieFileOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var configured = false
    private var routeObserver: NSObjectProtocol?

    init() {
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshBluetoothAvailability()
                if self.audioMode == .bluetooth && !self.bluetoothInputAvailable && self.isRecording {
                    self.stopRecording()
                    self.errorMessage = "O microfone Bluetooth foi desconectado. A gravação foi interrompida."
                }
            }
        }
    }
    deinit { if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) } }

    func prepareAndStart() {
        isPreparing = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                if !self.configured { try self.configureSession() }
                if !self.session.isRunning { self.session.startRunning() }
                Task { @MainActor in self.isPreparing = false; self.refreshBluetoothAvailability() }
            } catch {
                Task { @MainActor in self.errorMessage = error.localizedDescription; self.isPreparing = false }
            }
        }
    }
    private func configureSession() throws {
        session.beginConfiguration()
        session.sessionPreset = .high
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            session.commitConfiguration(); throw makeError(1, "Câmera não disponível.")
        }
        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input) else { session.commitConfiguration(); throw makeError(2, "Não foi possível adicionar a câmera.") }
        session.addInput(input); videoInput = input
        guard session.canAddOutput(movieOutput) else { session.commitConfiguration(); throw makeError(5, "Não foi possível iniciar a gravação.") }
        session.addOutput(movieOutput); session.commitConfiguration(); configured = true
        try configureAudio()
    }
    private func makeError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "Camera17", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private func configureAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetooth, .defaultToSpeaker])
        try audio.setActive(true)
        refreshBluetoothAvailability()
        try applyAudioInput()
    }
    func audioModeChanged() {
        queue.async { [weak self] in
            guard let self else { return }
            do { try self.configureAudio() }
            catch { Task { @MainActor in self.errorMessage = error.localizedDescription } }
        }
    }
    private func applyAudioInput() throws {
        session.beginConfiguration()
        if let audioInput { session.removeInput(audioInput); self.audioInput = nil }
        if audioMode == .muted { session.commitConfiguration(); return }
        let audioSession = AVAudioSession.sharedInstance()
        if audioMode == .bluetooth {
            guard let port = audioSession.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) else {
                session.commitConfiguration(); throw makeError(3, "Conecte um microfone Bluetooth compatível (HFP).")
            }
            try audioSession.setPreferredInput(port)
        } else if let builtIn = audioSession.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try audioSession.setPreferredInput(builtIn)
        }
        guard let device = AVCaptureDevice.default(for: .audio) else {
            session.commitConfiguration(); throw makeError(4, "Entrada de áudio indisponível.")
        }
        let input = try AVCaptureDeviceInput(device: device)
        if session.canAddInput(input) { session.addInput(input); audioInput = input }
        session.commitConfiguration()
    }
    func refreshBluetoothAvailability() {
        bluetoothInputAvailable = (AVAudioSession.sharedInstance().availableInputs ?? []).contains { $0.portType == .bluetoothHFP }
    }
    func switchCamera() {
        guard !isRecording else { return }
        let next: AVCaptureDevice.Position = cameraPosition == .back ? .front : .back
        queue.async { [weak self] in
            guard let self, let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: next),
                  let input = try? AVCaptureDeviceInput(device: camera) else { return }
            self.session.beginConfiguration()
            let old = self.videoInput
            if let old { self.session.removeInput(old) }
            if self.session.canAddInput(input) {
                self.session.addInput(input); self.videoInput = input
                Task { @MainActor in self.cameraPosition = next }
            } else if let old, self.session.canAddInput(old) { self.session.addInput(old) }
            self.session.commitConfiguration()
        }
    }
    func startRecording() {
        guard !movieOutput.isRecording else { return }
        if audioMode == .bluetooth && !bluetoothInputAvailable { errorMessage = "Conecte um microfone Bluetooth compatível antes de gravar."; return }
        queue.async { [weak self] in
            guard let self else { return }
            if self.audioMode == .muted, let input = self.audioInput {
                self.session.beginConfiguration(); self.session.removeInput(input); self.audioInput = nil; self.session.commitConfiguration()
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Camera17-\(UUID().uuidString).mov")
            self.movieOutput.startRecording(to: url, recordingDelegate: RecordingDelegate.shared)
            Task { @MainActor in self.isRecording = true }
        }
    }
    func stopRecording() {
        queue.async { [weak self] in
            guard let self, self.movieOutput.isRecording else { return }
            self.movieOutput.stopRecording()
            Task { @MainActor in self.isRecording = false }
        }
    }
}

final class RecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate {
    static let shared = RecordingDelegate()
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        if let error { print("Camera17 recording error: \(error.localizedDescription)") }
        else { print("Camera17 recording saved temporarily: \(outputFileURL)") }
    }
}
