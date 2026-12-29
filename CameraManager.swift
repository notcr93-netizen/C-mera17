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

    @Published var isRunning = false
    @Published var isPreparing = true
    @Published var errorMessage: String?
    @Published var audioMode: AudioInputMode = .bluetooth {
        didSet { Task { await configureAudioMode() } }
    }
    @Published var cameraPosition: AVCaptureDevice.Position = .back
    @Published var isRecording = false
    @Published var bluetoothInputAvailable = false

    private let sessionQueue = DispatchQueue(label: "Camera17.session")
    private let movieOutput = AVCaptureMovieFileOutput()
    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?
    private var configured = false
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?

    init() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshBluetoothAvailability() }
        }
    }

    deinit {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }

    func prepareAndStart() {
        isPreparing = true
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                if !self.configured { try self.configureSession() }
                if !self.session.isRunning { self.session.startRunning() }
                DispatchQueue.main.async {
                    self.isRunning = self.session.isRunning
                    self.isPreparing = false
                    self.refreshBluetoothAvailability()
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.isPreparing = false
                }
            }
        }
    }

    private func configureSession() throws {
        session.beginConfiguration()
        session.sessionPreset = .high

        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: cameraPosition) else {
            throw NSError(domain: "Camera17", code: 1, userInfo: [NSLocalizedDescriptionKey: "Câmera não disponível."])
        }
        let videoInput = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(videoInput) else {
            throw NSError(domain: "Camera17", code: 2, userInfo: [NSLocalizedDescriptionKey: "Não foi possível adicionar a câmera."])
        }
        session.addInput(videoInput)
        currentVideoInput = videoInput

        if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
        session.commitConfiguration()
        configured = true
        try configureAudioSessionAndInput()
    }

    private func configureAudioSessionAndInput() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetooth, .defaultToSpeaker])
        try audio.setActive(true)
        refreshBluetoothAvailability()
        try applyAudioInput()
    }

    func configureAudioMode() async {
        do {
            try configureAudioSessionAndInput()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func applyAudioInput() throws {
        session.beginConfiguration()
        if let currentAudioInput {
            session.removeInput(currentAudioInput)
            self.currentAudioInput = nil
        }

        guard audioMode != .muted else {
            session.commitConfiguration()
            return
        }

        let audioSession = AVAudioSession.sharedInstance()
        let selectedPort: AVAudioSessionPortDescription?
        switch audioMode {
        case .bluetooth:
            selectedPort = audioSession.availableInputs?.first(where: {
                $0.portType == .bluetoothHFP
            })
            guard let selectedPort else {
                session.commitConfiguration()
                throw NSError(domain: "Camera17", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Nenhum microfone Bluetooth compatível (HFP) está disponível."
                ])
            }
            try audioSession.setPreferredInput(selectedPort)
        case .iphone:
            selectedPort = audioSession.availableInputs?.first(where: {
                $0.portType == .builtInMic
            })
            if let selectedPort { try audioSession.setPreferredInput(selectedPort) }
        case .muted:
            selectedPort = nil
        }

        guard let device = AVCaptureDevice.default(for: .audio) else {
            session.commitConfiguration()
            throw NSError(domain: "Camera17", code: 4, userInfo: [NSLocalizedDescriptionKey: "Entrada de áudio indisponível."])
        }
        let input = try AVCaptureDeviceInput(device: device)
        if session.canAddInput(input) {
            session.addInput(input)
            currentAudioInput = input
        }
        session.commitConfiguration()
    }

    func refreshBluetoothAvailability() {
        let inputs = AVAudioSession.sharedInstance().availableInputs ?? []
        bluetoothInputAvailable = inputs.contains { $0.portType == .bluetoothHFP }
    }

    func switchCamera() {
        guard !isRecording else { return }
        let newPosition: AVCaptureDevice.Position = cameraPosition == .back ? .front : .back
        sessionQueue.async { [weak self] in
            guard let self,
                  let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: newPosition),
                  let newInput = try? AVCaptureDeviceInput(device: camera) else { return }
            self.session.beginConfiguration()
            if let old = self.currentVideoInput { self.session.removeInput(old) }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.currentVideoInput = newInput
                DispatchQueue.main.async { self.cameraPosition = newPosition }
            } else if let old = self.currentVideoInput, self.session.canAddInput(old) {
                self.session.addInput(old)
            }
            self.session.commitConfiguration()
        }
    }

    func startRecording() {
        guard !movieOutput.isRecording else { return }
        if audioMode == .bluetooth && !bluetoothInputAvailable {
            errorMessage = "Conecte um microfone Bluetooth compatível antes de gravar."
            return
        }
        if audioMode == .muted, let currentAudioInput {
            session.beginConfiguration()
            session.removeInput(currentAudioInput)
            self.currentAudioInput = nil
            session.commitConfiguration()
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Camera17-\(UUID().uuidString).mov")
        movieOutput.startRecording(to: url, recordingDelegate: RecordingDelegate.shared)
        isRecording = true
    }

    func stopRecording() {
        guard movieOutput.isRecording else { return }
        movieOutput.stopRecording()
        isRecording = false
    }
}

final class RecordingDelegate: NSObject, AVCaptureFileOutputRecordingDelegate {
    static let shared = RecordingDelegate()
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        // Próxima etapa: salvar em Fotos usando PHPhotoLibrary após solicitar autorização.
        if let error { print("Camera17 recording error: \(error.localizedDescription)") }
        else { print("Camera17 recording saved temporarily: \(outputFileURL)") }
    }
}
