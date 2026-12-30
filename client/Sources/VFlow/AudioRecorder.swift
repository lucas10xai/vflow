import AVFoundation
import CoreAudio
import VFlowCore

/// Ghi micro bằng AVAudioEngine, đổi sang 16 kHz mono Int16 ngay trong RAM. Không bao giờ ghi đĩa.
///
/// KHÔNG BAO GIỜ huỷ lượt ghi vì một thông báo cấu hình (Q2). `AVAudioEngineConfigurationChange` bắn rất
/// thường và, đo thật, khi bắn thì engine ĐÃ TỰ DỪNG: nên mỗi thông báo/nhịp kiểm tra đều đi qua
/// `VFlowCore.MicRecoverySession` (kiểm trạng thái thật, dựng lại êm, giữ nguyên mẫu đã thu) —
/// chỉ khi mọi bước khôi phục đều hỏng mới báo `.failed` cho `AppController` quyết định gửi/báo lỗi.
///
/// MỞ MICRO KHÔNG BAO GIỜ CHẶN LUỒNG CHÍNH. Đo thật: coreaudiod kẹt ⇒ `AVAudioEngine.inputNode` chờ mach_msg
/// vô hạn ⇒ treo UI + phím nóng + timer. Nên MỌI lời gọi có thể chặn (tạo engine, `inputNode`, `outputFormat`,
/// ghim thiết bị, `installTap`, `prepare`, `start`, `stop`) chạy trên hàng đợi nền RIÊNG CỦA TỪNG engine
/// (`EngineHost`); luồng chính chỉ phát lệnh và nhận kết quả qua `MicLaunchRunner` với hạn chót
/// `MicOpenPolicy.deadlineSeconds`. Hết hạn ⇒ engine bị BỎ (đóng cổng tap, dọn nền khi nó thoát kẹt — không
/// ai chờ nó) và đi vào đường `.failed` hiện có. Mỗi lượt/lần dựng có token (`runID` + `MicLaunchTracker`) nên
/// kết quả trễ của lượt cũ không thể ghi đè lượt sau. `start()` trả về NGAY; thất bại báo qua `onEvent`/`onInterrupted`.
final class AudioRecorder: @unchecked Sendable {
    enum Event: Sendable {
        /// Đã khôi phục, ghi tiếp. `fellBackFromUID` != nil ⇒ micro đã chọn không dùng lại được, đã rơi về mặc định hệ thống.
        case recovered(fellBackFromUID: String?)
        /// Khôi phục/mở micro thất bại. `neverStarted`: chưa từng nhận khung âm thanh nào trong lượt.
        case failed(detail: String, deviceName: String?, collectedSeconds: Double, neverStarted: Bool)
    }

    /// Kết quả một lần mở/dựng lại engine (tính trên hàng đợi nền của engine).
    fileprivate enum Launch: Sendable {
        case started
        /// `hasInputDevice`: hệ thống còn micro mặc định không (không có ⇒ báo lỗi ngay, không khôi phục).
        case failed(String, hasInputDevice: Bool)
        case timedOut
        case cancelled
    }

    /// Cổng cho callback tap của MỘT engine: đóng khi engine bị bỏ/lượt kết thúc ⇒ khung muộn không lọt vào lượt sau.
    fileprivate final class TapGate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = true
        var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return open }
        func close() { lock.lock(); open = false; lock.unlock() }
    }

    /// Một engine + hàng đợi nền riêng. `engine` CHỈ được đụng trên `queue`. Bỏ host = bỏ cả hàng đợi (kể cả khi đang kẹt).
    fileprivate final class EngineHost: @unchecked Sendable {
        let queue = DispatchQueue(label: "org.aios.vflow.audio.engine", qos: .userInitiated)
        let gate = TapGate()
        var engine: AVAudioEngine? // chỉ trên `queue`
        private let lock = NSLock()
        private var _running = false
        private var _format = MicInputFormat(sampleRate: 0, channels: 0)
        private var _engineID: ObjectIdentifier?
        private var probing = false

        var running: Bool { lock.lock(); defer { lock.unlock() }; return _running }
        var format: MicInputFormat { lock.lock(); defer { lock.unlock() }; return _format }
        var engineID: ObjectIdentifier? { lock.lock(); defer { lock.unlock() }; return _engineID }

        func setEngine(_ e: AVAudioEngine) {
            engine = e
            lock.lock(); _engineID = ObjectIdentifier(e); lock.unlock()
        }

        /// Trên `queue`: đọc trạng thái thật rồi lưu đệm cho luồng chính.
        func refresh() {
            guard let e = engine else { return }
            let r = e.isRunning
            let f = e.inputNode.outputFormat(forBus: 0)
            lock.lock()
            _running = r
            _format = MicInputFormat(sampleRate: f.sampleRate, channels: Int(f.channelCount))
            lock.unlock()
        }

        /// Trên `queue`: dừng + gỡ engine.
        func discard() {
            if let e = engine {
                e.inputNode.removeTap(onBus: 0)
                e.stop()
            }
            engine = nil
            lock.lock(); _running = false; lock.unlock()
        }

        /// Một lần thăm dò tại một thời điểm (hàng đợi kẹt không bị chất đống).
        func beginProbe() -> Bool { lock.lock(); defer { lock.unlock() }; if probing { return false }; probing = true; return true }
        func endProbe() { lock.lock(); probing = false; lock.unlock() }
    }

    /// Tên micro tra cứu nền (AVCaptureDevice cũng có thể chậm); mỗi lượt một hộp riêng.
    private final class NameBox: @unchecked Sendable {
        private let lock = NSLock()
        private var name: String?
        var value: String? { lock.lock(); defer { lock.unlock() }; return name }
        func set(_ n: String?) { lock.lock(); name = n; lock.unlock() }
    }

    /// Hàng đợi chỉ cho bộ đệm PCM (không bao giờ chạm CoreAudio ⇒ `sync` ở đây luôn nhanh).
    private let queue = DispatchQueue(label: "org.aios.vflow.audio")
    private var host: EngineHost?
    private let buffer = RecordingBuffer()
    private var configObserver: NSObjectProtocol?
    private var session: MicRecoverySession?
    private var watchdog: Timer?
    private var deviceNameBox = NameBox()
    private var runID = 0
    @MainActor private lazy var runner = MicLaunchRunner<Launch>()
    private let frameClock = FrameClock()
    /// Mức âm 0…1 (gọi trên luồng chính).
    var onLevel: (@MainActor (Float) -> Void)?
    /// Sự kiện khôi phục/thất bại giữa lượt, kể cả MỞ MICRO THẤT BẠI/HẾT HẠN (gọi trên luồng chính).
    var onEvent: (@MainActor (Event) -> Void)?
    /// Chỉ bắn khi khôi phục THẤT BẠI hẳn (không còn thu được nữa), kèm thông điệp đúng nguyên nhân.
    /// Dùng cho nơi chỉ cần "đã hỏng" (sheet Dạy từ); `AppController` dùng `onEvent` để quyết định gửi/báo lỗi.
    var onInterrupted: (@MainActor (String) -> Void)?
    /// Gọi MỘT lần cho mỗi lần `start()` khi khung âm thanh ĐẦU TIÊN của lượt đó tới tap (mốc đơn điệu
    /// `systemUptime` lấy ngay đầu callback tap) — dùng đo độ trễ bắt đầu ghi (`RecordingLatencyStore`).
    /// Đặt MỘT lần trước khi ghi; không đặt (vd. sheet Dạy từ) thì không đo. Khung đến muộn của một
    /// lượt đã `stop()`/`cancel()` bị `FirstBufferGate` chặn, không lọt vào lượt kế tiếp.
    var onFirstBuffer: (@Sendable (TimeInterval) -> Void)?
    private var firstBufferGate: FirstBufferGate?

    private final class FirstBufferGate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = true
        func fireOnce() -> Bool { lock.lock(); defer { lock.unlock() }; guard open else { return false }; open = false; return true }
        func invalidate() { lock.lock(); open = false; lock.unlock() }
    }

    /// Mốc khung cuối nhận được (ghi từ luồng audio, đọc từ luồng chính).
    private final class FrameClock: @unchecked Sendable {
        private let lock = NSLock()
        private var last: TimeInterval?
        var lastFrame: TimeInterval? { lock.lock(); defer { lock.unlock() }; return last }
        func mark(_ t: TimeInterval) { lock.lock(); last = t; lock.unlock() }
        func reset() { lock.lock(); last = nil; lock.unlock() }
    }

    static func permission() -> AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    static func requestPermission() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    /// Danh sách micro thật (Cài đặt › Chung) — `AVCaptureDevice.DiscoverySession`, không cần quyền
    /// Micro để CHỈ liệt kê (tên/UID), chỉ cần quyền để ghi thật.
    static func availableDevices() -> [MicrophoneSelection.Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { MicrophoneSelection.Device(uid: $0.uniqueID, name: $0.localizedName) }
    }

    /// Số giây (16 kHz) đã thu được tới lúc này.
    var collectedSeconds: Double { queue.sync { buffer.seconds } }

    /// `deviceUID` nil = mặc định hệ thống (hành vi CŨ, không đổi gì — xem `MicrophoneSelection`).
    /// Có UID ⇒ cố gắng ghim micro đó vào `AVAudioEngine` bằng CoreAudio TRƯỚC khi đọc định dạng vào;
    /// không tìm được thiết bị/ghim lỗi ⇒ bỏ qua ÊM, dùng mặc định hệ thống (không chặn ghi âm vì lỗi
    /// chọn thiết bị — xem contract mục 7a).
    ///
    /// TRẢ VỀ NGAY (không chặn): mic được mở nền. Mở micro thất bại ngay từ đầu (định dạng 0 Hz khi hệ thống
    /// đổi tuyến âm thanh, `engine.start()` ném lỗi tạm thời): nếu hệ thống CÓ micro mặc định thì KHÔNG báo
    /// đỏ ngay mà đi vào khôi phục êm; không có thiết bị vào, hoặc CoreAudio không phản hồi trong
    /// `MicOpenPolicy.deadlineSeconds` ⇒ báo `.failed` (neverStarted) qua `onEvent`/`onInterrupted`.
    /// `stop()`/`cancel()` trước khi mic lên huỷ lần mở đang chờ.
    @MainActor
    func start(deviceUID: String? = nil) {
        teardown() // dọn dấu vết lượt trước (nếu có); tăng `runID`
        queue.sync { buffer.clear() }
        frameClock.reset()
        let gate = FirstBufferGate()
        firstBufferGate = gate
        refreshDeviceName(forUID: deviceUID)
        let run = runID
        // Nhịp kiểm tra được đặt TRƯỚC khi chờ CoreAudio; chỉ có việc khi đã có `session` (sau khi mở xong).
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchdogTick() }
        }
        Task { @MainActor [weak self] in await self?.open(run: run, deviceUID: deviceUID) }
    }

    @MainActor
    private func open(run: Int, deviceUID: String?) async {
        let launched = await launch(run: run, pinUID: deviceUID, requirePin: false)
        guard run == runID else { return } // đã stop/cancel/start lại trong lúc chờ
        if case .cancelled = launched { return }
        let s = MicRecoverySession(backend: self, chosenUID: deviceUID, startedAtUptime: ProcessInfo.processInfo.systemUptime) { [weak self] event in
            MainActor.assumeIsolated { self?.sessionEvent(event) }
        }
        session = s
        switch launched {
        case .started, .cancelled:
            break
        case .timedOut:
            sessionEvent(.failed(reason: MicOpenPolicy.timeoutDetail))
        case .failed(let why, let hasInputDevice):
            if hasInputDevice { s.recoverAfterStartFailure() } else { sessionEvent(.failed(reason: "không có thiết bị vào (\(why))")) }
        }
    }

    /// Dựng engine mới (đã bỏ engine cũ nếu có), nối tap, `start()` — TRÊN HÀNG ĐỢI NỀN, có hạn chót. Không đụng vào mẫu đã thu.
    @MainActor
    private func launch(run: Int, pinUID: String?, requirePin: Bool) async -> Launch {
        discardEngine()
        let h = EngineHost()
        let first = firstBufferGate
        let outcome = await runner.run(on: h.queue, work: { [self] in
            openOnQueue(h, pinUID: pinUID, requirePin: requirePin, first: first)
        }, onTimeout: { [weak self] in self?.abandon(h) })
        switch outcome {
        case .timedOut:
            return .timedOut
        case .cancelled:
            abandon(h)
            return .cancelled
        case .value(let result):
            guard run == runID else { abandon(h); return .cancelled } // lượt đã đổi trong lúc kết quả đang về
            if case .started = result {
                host = h
                observeConfigurationChange(of: h)
            } else {
                abandon(h)
            }
            return result
        }
    }

    /// TRÊN hàng đợi của `h` (có thể kẹt vô hạn — không ai chờ).
    private func openOnQueue(_ h: EngineHost, pinUID: String?, requirePin: Bool, first: FirstBufferGate?) -> Launch {
        let e = AVAudioEngine() // mới mỗi lần: theo kịp đổi thiết bị
        h.setEngine(e)
        if let uid = pinUID {
            let pinned = Self.setPreferredInputDevice(uid: uid, on: e)
            if requirePin && !pinned { return failed(h, "không ghim được micro đã chọn") }
        }
        guard installTap(on: e, host: h, first: first) else {
            let f = e.inputNode.outputFormat(forBus: 0)
            return failed(h, "định dạng \(f.sampleRate) Hz, \(f.channelCount) kênh")
        }
        e.prepare()
        do { try e.start() } catch { return failed(h, error.localizedDescription) }
        h.refresh()
        return .started
    }

    private func failed(_ h: EngineHost, _ why: String) -> Launch {
        h.discard()
        return .failed(why, hasInputDevice: AVCaptureDevice.default(for: .audio) != nil)
    }

    /// TRÊN hàng đợi của `h`: dừng, cấu hình lại tap theo định dạng mới, `start()` lại CÙNG engine.
    private func restartOnQueue(_ h: EngineHost, first: FirstBufferGate?) -> Launch {
        guard let e = h.engine else { return .failed("engine đã bị bỏ", hasInputDevice: true) }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        guard installTap(on: e, host: h, first: first) else {
            h.refresh()
            return .failed("định dạng không dùng được", hasInputDevice: true)
        }
        e.prepare()
        do { try e.start() } catch { return .failed(error.localizedDescription, hasInputDevice: true) }
        h.refresh()
        return .started
    }

    /// Bỏ một host: đóng cổng tap ngay (đồng bộ, luồng chính) rồi dọn engine trên hàng đợi của nó — hàng đợi
    /// có kẹt thì cũng chẳng ai chờ, và việc dọn chạy sau khi lời gọi kẹt (nếu có) thoát.
    @MainActor
    private func abandon(_ h: EngineHost) {
        h.gate.close()
        if host === h {
            host = nil
            if let o = configObserver { NotificationCenter.default.removeObserver(o) }
            configObserver = nil
        }
        h.queue.async { h.discard() }
    }

    /// Nối tap theo định dạng HIỆN TẠI của đầu vào; false nếu định dạng chưa dùng được. TRÊN hàng đợi của `host`.
    private func installTap(on e: AVAudioEngine, host: EngineHost, first: FirstBufferGate?) -> Bool {
        let input = e.inputNode
        let format = input.outputFormat(forBus: 0)
        guard MicInputFormat(sampleRate: format.sampleRate, channels: Int(format.channelCount)).isUsable else { return false }
        input.removeTap(onBus: 0)
        let tapGate = host.gate
        // format: nil = dùng đúng định dạng hiện tại của nút vào. TUYỆT ĐỐI không truyền định dạng đọc từ
        // trước: nếu tuyến âm thanh vừa đổi (Bluetooth 16 kHz ↔ 48 kHz) thì `installTap` ném NSException
        // "Failed to create tap due to format mismatch" — Swift không bắt được, app sẽ sập (đo thật khi thử khôi phục).
        // @Sendable: chạy trên LUỒNG ÂM THANH, không được kế thừa @MainActor của hàm bao quanh.
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { @Sendable [weak self] buffer, _ in
            let arrivedAt = ProcessInfo.processInfo.systemUptime
            guard tapGate.isOpen, let self, let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            let chans = Int(buffer.format.channelCount)
            var planar: [[Float]] = []
            planar.reserveCapacity(chans)
            for c in 0..<chans { planar.append(Array(UnsafeBufferPointer(start: data[c], count: n))) }
            let mono = AudioMath.downmix(planar: planar)
            let level = AudioMath.level(mono)
            let rate = Int(buffer.format.sampleRate.rounded())
            self.frameClock.mark(arrivedAt)
            self.queue.async {
                // Kiểm lại TRONG hàng đợi: teardown đóng cổng rồi `queue.sync {}` ⇒ khối đến muộn không lọt vào lượt sau.
                guard tapGate.isOpen else { return }
                self.buffer.append(mono: mono, inputRate: rate) // đổi tần số giữa chừng: giữ nguyên mẫu cũ
                if let first, first.fireOnce() { self.onFirstBuffer?(arrivedAt) }
            }
            Task { @MainActor in if tapGate.isOpen { self.onLevel?(level) } }
        }
        return true
    }

    @MainActor
    private func observeConfigurationChange(of h: EngineHost) {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        // `object: nil` + lọc theo định danh engine: không đọc `h.engine` (chỉ an toàn trên hàng đợi nền).
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self, weak h] note in
            guard let obj = note.object, let h, h.engineID == ObjectIdentifier(obj as AnyObject) else { return }
            MainActor.assumeIsolated { self?.engineConfigurationChanged(h) }
        }
    }

    /// KHÔNG phải lỗi: làm tươi trạng thái thật (nền, có hạn chót) rồi mới để `MicRecoverySession` quyết định.
    @MainActor
    private func engineConfigurationChanged(_ h: EngineHost) {
        let run = runID
        Task { @MainActor [weak self] in
            await Self.refresh(h, timeout: 1.0)
            guard let self, self.runID == run, self.host === h else { return }
            self.session?.configurationChanged()
        }
    }

    @MainActor
    private func watchdogTick() {
        guard let s = session else { return }
        if let h = host, h.beginProbe() {
            h.queue.async { h.refresh(); h.endProbe() } // trạng thái tươi cho nhịp sau; không chờ
        }
        s.watchdogTick()
    }

    /// Làm tươi trạng thái lưu đệm của `h` trên hàng đợi nền; chờ tối đa `timeout` giây rồi bỏ cuộc (không chặn).
    private static func refresh(_ h: EngineHost, timeout: TimeInterval) async {
        final class Once: @unchecked Sendable {
            private let lock = NSLock(); private var taken = false
            func take() -> Bool { lock.lock(); defer { lock.unlock() }; if taken { return false }; taken = true; return true }
        }
        let once = Once()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            h.queue.async { h.refresh(); if once.take() { c.resume() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { if once.take() { c.resume() } }
        }
    }

    /// Dừng + bỏ engine hiện tại (không đụng mẫu đã thu); việc dừng thật chạy nền.
    @MainActor
    private func discardEngine() {
        if let o = configObserver { NotificationCenter.default.removeObserver(o) }
        configObserver = nil
        if let h = host { abandon(h) }
    }

    @MainActor
    private func sessionEvent(_ event: MicRecoverySession.Event) {
        switch event {
        case .recovered(let fell):
            if fell != nil { refreshDeviceName(forUID: nil) }
            onEvent?(.recovered(fellBackFromUID: fell))
        case .failed(let detail):
            session?.cancel() // một lần thất bại là đủ, không bắn lặp
            let secs = collectedSeconds
            let neverStarted = frameClock.lastFrame == nil && secs == 0
            let deviceName = deviceNameBox.value
            onEvent?(.failed(detail: detail, deviceName: deviceName, collectedSeconds: secs, neverStarted: neverStarted))
            // Người dùng khác (sheet Dạy từ) chỉ cần biết "đã hỏng hẳn" + thông điệp đúng nguyên nhân.
            if case .error(let message) = MicRecoveryPolicy.outcome(collectedSeconds: 0, deviceName: deviceName, neverStarted: neverStarted, detail: detail) {
                onInterrupted?(message)
            }
        }
    }

    /// Tra tên micro nền (không chặn luồng chính); chưa có kịp thì thông điệp lỗi chỉ thiếu tên.
    @MainActor
    private func refreshDeviceName(forUID uid: String?) {
        let box = NameBox()
        deviceNameBox = box
        DispatchQueue.global(qos: .userInitiated).async { box.set(Self.deviceName(forUID: uid)) }
    }

    /// Chụp nhanh PCM 16 kHz LE đã ghi ĐƯỢC TỚI LÚC NÀY mà KHÔNG dừng ghi — dùng cho "Xem chữ chạy
    /// trực tiếp" (`POST /v1/partial`, gọi mỗi ~1 giây trong lúc vẫn đang ghi). An toàn gọi nhiều
    /// lần; không xoá/làm mất mẫu nào (khác `stop()`).
    func snapshotPCM(lastSeconds: Int) -> Data {
        queue.sync { buffer.snapshotData(lastSeconds: lastSeconds) }
    }

    /// Dừng và trả PCM 16 kHz LE (rỗng nếu mic chưa kịp lên).
    @MainActor
    func stop() -> Data {
        teardown()
        return queue.sync { buffer.finish() }
    }

    /// Huỷ: bỏ toàn bộ âm thanh.
    @MainActor
    func cancel() {
        teardown()
        queue.sync { buffer.clear() }
    }

    @MainActor
    private func teardown() {
        runID += 1 // mọi kết quả mở/dựng lại đang bay của lượt cũ sẽ bị bỏ
        runner.cancel()
        watchdog?.invalidate()
        watchdog = nil
        session?.cancel()
        session = nil
        firstBufferGate?.invalidate() // khung muộn của lượt này không được tính cho lượt sau
        firstBufferGate = nil
        discardEngine() // đóng cổng tap đồng bộ; dừng engine chạy nền
        // Hàng đợi bộ đệm xử lý xong các khối đã nhận (cổng đã đóng ⇒ khối đến sau bị bỏ) trước khi đọc kết quả.
        queue.sync {}
    }

    /// Tên hiển thị của micro (để thông điệp lỗi nói đúng thiết bị); nil nếu không biết.
    private static func deviceName(forUID uid: String?) -> String? {
        if let uid, let d = AVCaptureDevice(uniqueID: uid) { return d.localizedName }
        return AVCaptureDevice.default(for: .audio)?.localizedName
    }

    /// Ghim `engine.inputNode` vào đúng `AudioDeviceID` của `uid` qua CoreAudio
    /// (`kAudioOutputUnitProperty_CurrentDevice`) — PHẢI gọi trước khi đọc `outputFormat`/tạo tap.
    /// Trả false nếu không tìm được thiết bị hoặc ghim lỗi (người gọi quyết định có coi là thất bại không).
    @discardableResult
    private static func setPreferredInputDevice(uid: String, on engine: AVAudioEngine) -> Bool {
        guard let deviceID = audioDeviceID(forUID: uid), let audioUnit = engine.inputNode.audioUnit else { return false }
        var devID = deviceID
        let status = AudioUnitSetProperty(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &devID, UInt32(MemoryLayout<AudioDeviceID>.size))
        return status == noErr
    }

    /// Dùng `withUnsafeMutablePointer` tường minh: con trỏ trong `AudioValueTranslation` phải CÒN
    /// SỐNG đến hết lúc `AudioObjectGetPropertyData` chạy, không chỉ lúc khởi tạo struct (cảnh báo
    /// "temporary pointer" của Swift nếu viết `&cfUID` trực tiếp trong initializer).
    static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var cfUID = uid as CFString
        var deviceID = AudioDeviceID(0)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDeviceForUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { cfUIDPtr in
            withUnsafeMutablePointer(to: &deviceID) { deviceIDPtr in
                var translation = AudioValueTranslation(
                    mInputData: cfUIDPtr, mInputDataSize: UInt32(MemoryLayout<CFString>.size),
                    mOutputData: deviceIDPtr, mOutputDataSize: UInt32(MemoryLayout<AudioDeviceID>.size))
                return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &translation)
            }
        }
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }
}

// MARK: cầu nối cho MicRecoverySession

@MainActor
extension AudioRecorder: MicBackend {
    var isEngineRunning: Bool { host?.running ?? false }

    var inputFormat: MicInputFormat { host?.format ?? MicInputFormat(sampleRate: 0, channels: 0) }

    var lastFrameUptime: TimeInterval? { frameClock.lastFrame }
    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func restartSameEngine() async -> Bool {
        guard let h = host else { return false }
        let first = firstBufferGate
        let outcome = await runner.run(on: h.queue, work: { [self] in restartOnQueue(h, first: first) },
                                       onTimeout: { [weak self] in self?.abandon(h) })
        if case .value(.started) = outcome { return true }
        return false
    }

    func rebuildEngine(pinUID: String?) async -> Bool {
        if case .started = await launch(run: runID, pinUID: pinUID, requirePin: pinUID != nil) { return true }
        return false
    }
}
