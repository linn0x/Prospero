import AVFoundation
import ProsperoKit
import Speech
import SwiftUI

/// Hold to speak; let go and the words are put in the message, never sent. Slide up to cancel.
struct VoiceButton: View {
  var spoken: (String) -> Void
  @Environment(AppModel.self) private var model
  @State private var voice = Dictation()
  @State private var cancelling = false
  @State private var needsMicrophone = false

  var body: some View {
    let recording = voice.phase == .recording, hearing = voice.phase == .transcribing
    // Chinese and English at once where the system can; Mandarin alone where it cannot.
    let mixed = Dictation.mixed, language = mixed ? "中英混合" : "中文（普通话）"
    ZStack {
      if voice.phase == .starting { ProgressView().controlSize(.small).tint(Theme.textDim) }
      else { Image(systemName: hearing ? "xmark" : "mic.fill").font(.system(size: 16.5, weight: .semibold)).foregroundStyle(recording || hearing ? Theme.onAccent : Theme.textDim) }
    }
    .frame(width: 36, height: 36)
    .background(recording ? Theme.danger : hearing ? Theme.accent : Theme.surfaceRaised, in: Circle())
    .overlay(alignment: .topTrailing) {
      Text(mixed ? "中EN" : "中").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.text).padding(.horizontal, 3).frame(minWidth: 24, minHeight: 16)
        .background(Theme.surfaceRaised, in: Capsule()).overlay { Capsule().strokeBorder(Theme.border, lineWidth: Theme.hairline) }
        .offset(x: 7, y: -5).allowsHitTesting(false)
    }
    .contentShape(Circle().inset(by: -6))
    .gesture(
      LongPressGesture(minimumDuration: 0.18).sequenced(before: DragGesture(minimumDistance: 0))
        .onChanged { value in
          guard case .second(true, let drag) = value else { return }
          if voice.phase == .idle { begin() }
          let away = (drag?.translation.height ?? 0) < -64
          if away != cancelling { cancelling = away; Haptics.select() }
        }
        .onEnded { _ in end() }
    )
    .simultaneousGesture(TapGesture().onEnded {
      if hearing { voice.cancel() } else if voice.phase == .idle { model.say(mixed ? "中英文可以直接混说；松开后会在设备端合并转写。" : "请按住麦克风说话，松开后转写到草稿。") }
    })
    .overlay(alignment: .bottomTrailing) {
      if voice.phase != .idle {
        HStack(spacing: 11) {
          if recording {
            HStack(spacing: 3) {
              ForEach(Array([0.35, 0.65, 1, 0.65, 0.35].enumerated()), id: \.offset) { _, weight in
                Capsule().fill(cancelling ? Theme.danger : Theme.accent).frame(width: 3, height: 5 + voice.level * weight * 17)
              }
            }.frame(width: 38, height: 24).animation(.snappy(duration: 0.12), value: voice.level)
          } else { ProgressView().controlSize(.small).tint(Theme.accent) }
          VStack(alignment: .leading, spacing: 3) {
            Text(voice.phase == .starting ? "正在启动\(language)离线识别…" : recording ? (cancelling ? "松开取消" : "正在聆听 · \(language)") : "转写中 · 点按取消")
              .font(.system(size: 14.5, weight: .semibold)).foregroundStyle(cancelling ? Theme.danger : Theme.text)
            if recording { Text("松开转写 · 上滑取消").font(.system(size: 12.5)).foregroundStyle(Theme.textDim) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 13).padding(.vertical, 10).frame(width: 238).frame(minHeight: 56)
        .background(cancelling ? Theme.dangerBg : Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(cancelling ? Theme.danger : Theme.border, lineWidth: Theme.hairline) }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 5)
        .offset(y: -45).transition(.opacity).allowsHitTesting(false).accessibilityHidden(true)
      }
    }
    .accessibilityLabel(hearing ? "取消语音转写" : "\(language)语音输入").accessibilityHint("中英文可以混合说，按住录音，松开后把文字加入草稿").accessibilityAddTraits(.isButton)
    .alert("需要麦克风权限", isPresented: $needsMicrophone) {
      Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
      Button("取消", role: .cancel) {}
    } message: { Text("Prospero 只在按住按钮时录音，并且只在这台设备上转写。") }
    .onDisappear { voice.cancel() }
  }

  private func begin() {
    cancelling = false
    Task {
      do { try await voice.start(); Haptics.medium() } catch Dictation.Problem.microphone { needsMicrophone = true } catch Dictation.Problem.asked { model.say("麦克风已授权，请再次按住说话。") } catch { model.say(Words.error(error)) }
    }
  }
  private func end() {
    let cancelled = cancelling
    cancelling = false
    if cancelled { voice.cancel(); return }
    Task {
      do {
        let text = try await voice.finish()
        if text.isEmpty { model.say("没有听清") } else { Haptics.success(); spoken(text) }
      } catch is CancellationError {} catch { model.say(Words.error(error)) }
    }
  }
}

/// Records while held, then hears the recording as Chinese and as English at once, on the device.
@MainActor @Observable final class Dictation {
  enum Phase { case idle, starting, recording, transcribing }
  enum Problem: LocalizedError {
    case microphone, asked, unavailable, models, format
    var errorDescription: String? {
      switch self {
      case .microphone: "没有麦克风权限。"
      case .asked: "麦克风已授权，请再次按住说话。"
      case .unavailable: "这台设备不支持离线语音识别。"
      case .models: "中英文离线语音模型还没有准备好，请稍后再试。"
      case .format: "麦克风返回了无效的音频格式。"
      }
    }
  }
  private(set) var phase = Phase.idle
  /// How loud, from 0 to 1.
  private(set) var level = 0.0
  @ObservationIgnored private var recorder: Recorder?
  /// The finger left before recording began.
  @ObservationIgnored private var released = false
  @ObservationIgnored private var hearing: Task<String, Error>?
  @ObservationIgnored private static var prepared = false
  /// The system hears Chinese and English in one recording. Without it Mandarin alone is heard, by the older recognizer.
  static let mixed = SpeechTranscriber.isAvailable

  func start() async throws {
    guard phase == .idle else { return }
    phase = .starting; released = false
    do {
      switch AVAudioApplication.shared.recordPermission {
      case .granted: break
      case .undetermined:
        // The system's question took the finger off the button: ask to hold again.
        if await AVAudioApplication.requestRecordPermission() { throw Problem.asked } else { throw Problem.microphone }
      default: throw Problem.microphone
      }
      if Self.mixed {
        if !Self.prepared { try await Self.prepare(); Self.prepared = true }
      } else {
        let allowed = await withCheckedContinuation { next in SFSpeechRecognizer.requestAuthorization { next.resume(returning: $0 == .authorized) } }
        guard allowed, let mandarin = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), mandarin.isAvailable, mandarin.supportsOnDeviceRecognition else { throw Problem.unavailable }
      }
      if released { phase = .idle; return }
      let next = Recorder()
      try next.start { [weak self] level in DispatchQueue.main.async { self?.level = level } }
      recorder = next
      phase = .recording
    } catch { phase = .idle; throw error }
  }

  func finish() async throws -> String {
    guard phase == .recording, let recorder else { released = true; throw CancellationError() }
    self.recorder = nil
    level = 0
    phase = .transcribing
    defer { phase = .idle; hearing = nil }
    let url = try recorder.stop()
    let task = Task.detached(priority: .userInitiated) { try await Self.mixed ? Self.hear(url) : Self.hearMandarin(url) }
    hearing = task
    return try await task.value
  }

  func cancel() {
    released = true
    recorder?.abort(); recorder = nil
    hearing?.cancel(); hearing = nil
    level = 0
    if phase != .starting { phase = .idle }
  }

  private nonisolated static func transcribers() async throws -> (SpeechTranscriber, SpeechTranscriber, Locale, Locale) {
    guard let zh = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")), let en = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else { throw Problem.models }
    let attributes: Set<SpeechTranscriber.ResultAttributeOption> = [.audioTimeRange, .transcriptionConfidence]
    return (SpeechTranscriber(locale: zh, transcriptionOptions: [], reportingOptions: [], attributeOptions: attributes), SpeechTranscriber(locale: en, transcriptionOptions: [], reportingOptions: [], attributeOptions: attributes), zh, en)
  }
  private nonisolated static func prepare() async throws {
    let (zh, en, zhLocale, enLocale) = try await transcribers()
    let modules: [any SpeechModule] = [zh, en]
    if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) { try await request.downloadAndInstall() }
    guard await AssetInventory.status(forModules: modules) == .installed else { throw Problem.models }
    // Reserved, so that the system does not take the models away between two holds.
    _ = try? await AssetInventory.reserve(locale: zhLocale)
    _ = try? await AssetInventory.reserve(locale: enLocale)
  }
  private nonisolated static func hear(_ url: URL) async throws -> String {
    defer { try? FileManager.default.removeItem(at: url) }
    let (zh, en, _, _) = try await transcribers()
    let context = AnalysisContext()
    context.contextualStrings[.general] = Speech.terms
    let analyzer = SpeechAnalyzer(modules: [zh, en])
    try await analyzer.setContext(context)
    let file = try AVAudioFile(forReading: url)
    return try await withTaskCancellationHandler {
      async let chinese = tokens(zh)
      async let english = tokens(en)
      if let last = try await analyzer.analyzeSequence(from: file) { try await analyzer.finalizeAndFinish(through: last) } else { await analyzer.cancelAndFinishNow() }
      try Task.checkCancellation()
      return try await Speech.merge(chinese: chinese, english: english)
    } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
  }
  /// Mandarin alone, heard on the device by the recognizer of systems that have no transcriber for two languages.
  private nonisolated static func hearMandarin(_ url: URL) async throws -> String {
    defer { try? FileManager.default.removeItem(at: url) }
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else { throw Problem.unavailable }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = false
    request.contextualStrings = Speech.terms
    let holder = TaskHolder()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (next: CheckedContinuation<String, any Error>) in
        let once = Once()
        holder.task = recognizer.recognitionTask(with: request) { result, error in
          if let result, result.isFinal { if once.first() { next.resume(returning: result.bestTranscription.formattedString) } }
          else if let error, once.first() { next.resume(throwing: error) }
        }
      }
    } onCancel: { holder.task?.cancel() }
  }
  private final class TaskHolder: @unchecked Sendable { var task: SFSpeechRecognitionTask? }
  private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func first() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
  }

  private nonisolated static func tokens(_ transcriber: SpeechTranscriber) async throws -> [Speech.Token] {
    var out: [Speech.Token] = []
    for try await result in transcriber.results where result.isFinal {
      for run in result.text.runs {
        let range = run.audioTimeRange ?? result.range
        let start = CMTimeGetSeconds(range.start), duration = CMTimeGetSeconds(range.duration)
        guard start.isFinite, duration.isFinite else { continue }
        out.append(Speech.Token(text: String(result.text[run.range].characters), start: max(0, start), duration: max(0, duration), confidence: min(1, max(0, run.transcriptionConfidence ?? 0.5))))
      }
    }
    return out
  }
}

/// The tap runs on the audio thread, so writing the file stays there; starting and stopping come from the main actor.
private final class Recorder: @unchecked Sendable {
  private let engine = AVAudioEngine()
  private let url = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-speech-\(UUID().uuidString).caf")
  private let lock = NSLock()
  private var failed: (any Error)?
  private var active = false
  private var leveled = 0.0

  func start(level: @escaping @Sendable (Double) -> Void) throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
    try session.setActive(true)
    let input = engine.inputNode, format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { try? session.setActive(false, options: .notifyOthersOnDeactivation); throw Dictation.Problem.format }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    active = true
    input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
      guard let self else { return }
      do { try file.write(from: buffer) } catch { self.lock.withLock { self.failed = error } }
      let now = ProcessInfo.processInfo.systemUptime
      guard now - self.leveled >= 0.1, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
      self.leveled = now
      var peak: Float = 0
      for index in 0..<Int(buffer.frameLength) { peak = max(peak, abs(samples[index])) }
      level(Double(min(max((20 * log10(max(peak, 0.000_001)) + 60) / 60, 0), 1)))
    }
    engine.prepare()
    do { try engine.start() } catch { abort(); throw error }
  }
  private func halt() {
    guard active else { return }
    active = false
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
  func stop() throws -> URL {
    halt()
    if let failed = lock.withLock({ failed }) { try? FileManager.default.removeItem(at: url); throw failed }
    return url
  }
  func abort() { halt(); try? FileManager.default.removeItem(at: url) }
}
