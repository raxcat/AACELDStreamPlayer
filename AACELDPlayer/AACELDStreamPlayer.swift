import SwiftUI
import AVFoundation
import AudioToolbox
import Combine
import OSLog

// MARK: - 1. Stream Parser (資料流解析)

class StreamParser {
    // 分隔符號：根據你的描述是 FF AA CC DD
    private let magicHeader: [UInt8] = [0xFF, 0xAA, 0xCC, 0xDD]
    
    // 新增：允許跳過 payload 前面幾個 bytes (排除潛在的 header)
    func extractFrames(from fileData: Data, skipBytes: Int = 0) -> [Data] {
        var frames: [Data] = []
        let delimiter = Data(magicHeader)
        
        var searchRange = 0..<fileData.count
        var lastDelimiterEndIndex: Int? = nil
        
        while let range = fileData.range(of: delimiter, options: [], in: searchRange) {
            if let lastEnd = lastDelimiterEndIndex {
                let frameStart = lastEnd + skipBytes // 套用 offset
                let frameEnd = range.lowerBound
                
                if frameEnd > frameStart {
                    let payload = fileData.subdata(in: frameStart..<frameEnd)
                    frames.append(payload)
                }
            }
            
            lastDelimiterEndIndex = range.upperBound
            searchRange = range.upperBound..<fileData.count
        }
        
        if let lastEnd = lastDelimiterEndIndex {
            let frameStart = lastEnd + skipBytes
            if frameStart < fileData.count {
                let payload = fileData.subdata(in: frameStart..<fileData.count)
                frames.append(payload)
            }
        }
        
        return frames
    }
}

// MARK: - 2. Audio Configuration (音訊配置定義)

struct AACConfiguration: Identifiable, Equatable, Hashable {
    let id = UUID()
    let name: String
    let sampleRate: Double
    let channels: UInt32
    let framesPerPacket: UInt32
    let cookie: [UInt8]? // 重新加入 cookie
    
    // 實作 Hashable 以便在 Picker 中使用
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
    
    static func == (lhs: AACConfiguration, rhs: AACConfiguration) -> Bool {
        return lhs.id == rhs.id
    }
    
    static let allConfigs: [AACConfiguration] = [
        // 1. 44.1kHz / Stereo / 480 frames (無 Cookie - 預設)
        AACConfiguration(
            name: "44.1k / 2ch / 480 (No Cookie)",
            sampleRate: 44100,
            channels: 2,
            framesPerPacket: 480,
            cookie: nil // 不使用 Magic Cookie
        ),
        // 2. 44.1kHz / Stereo / 480 frames (含 Cookie)
        AACConfiguration(
            name: "44.1k / 2ch / 480 (Cookie: F8E85000)",
            sampleRate: 44100,
            channels: 2,
            framesPerPacket: 480,
            cookie: [0xF8, 0xE8, 0x50, 0x00] // AAC-ELD 44.1kHz Stereo
        ),
        // 3. 嘗試其他 Cookie 值
        AACConfiguration(
            name: "44.1k / 2ch / 480 (Cookie: F8E04800)",
            sampleRate: 44100,
            channels: 2,
            framesPerPacket: 480,
            cookie: [0xF8, 0xE0, 0x48, 0x00] // 另一種可能的配置
        )
    ]
}

// MARK: - 3. PCM Dumper Logic (內嵌)

enum DumpMode {
    case sizeBased(sizeThresholdMB: Int)
    case append
}

// MARK: - 4. Audio Decoder & Dumper

class NakedStreamPlayer: ObservableObject {
    // 移除 Engine 與 PlayerNode，只保留 Converter
    private var audioConverter: AudioConverterRef?
    
    @Published var status = "Idle"
    @Published var isPlaying = false // 這裡指 "Processing"
    @Published var successRate = "0%"
    
    // Config
    @Published var activeConfig: AACConfiguration = AACConfiguration.allConfigs[0]
    @Published var payloadOffset: Int = 0
    
    // PCM Dumper Properties
    private var recordedData = Data()
    private let dumpMode: DumpMode = .sizeBased(sizeThresholdMB: 5) // 預設 5MB 寫一次
    private var dumpFileCount = 0
    private var fileURL: URL? // For append mode
    
    // Converter Properties
    private var bytesPerFrame: Int = 0
    
    init() {
        // 初始設定
    }
    
    deinit {
        cleanupDecoder()
    }
    
    private func cleanupDecoder() {
        if let converter = audioConverter {
            AudioConverterDispose(converter)
            audioConverter = nil
        }
    }
    
    // MARK: - PCM Dumper Methods
    
    /// Process incoming PCM data and save to file based on mode
    private func processPCMData(_ data: Data) {
        switch dumpMode {
        case .sizeBased(let sizeThresholdMB):
            let dataSizeThreshold = sizeThresholdMB * 1_000_000
            
            // Accumulate data
            recordedData.append(data)
            
            // Check if threshold reached
            if recordedData.count >= dataSizeThreshold {
                saveToDownloads(data: recordedData)
                recordedData.removeAll()
            }
            
        case .append:
            // Append data directly to file
            appendToFile(data)
        }
    }
    
    /// Save accumulated PCM data to Downloads directory (Size Based)
    private func saveToDownloads(data: Data) {
        do {
            let downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyyMMdd_HHmmss"
            let timestamp = dateFormatter.string(from: Date())
            let filename = "pcm_dump_\(timestamp)_\(dumpFileCount).pcm"
            dumpFileCount += 1
            
            let fileURL = downloadsDirectory.appendingPathComponent(filename)
            
            try data.write(to: fileURL)
            print("💾 Successfully dumped \(data.count / 1_000_000)MB to \(fileURL.lastPathComponent)")
            
            DispatchQueue.main.async {
                self.status = "Dumped: \(filename)"
            }
        } catch {
            print("❌ Failed to dump PCM data: \(error.localizedDescription)")
        }
    }
    
    /// Append data to file (Append Mode)
    private func appendToFile(_ data: Data) {
        do {
            // Initialize file URL on first write
            if fileURL == nil {
                let downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                let dateFormatter = DateFormatter()
                dateFormatter.dateFormat = "yyyyMMdd_HHmmss"
                let timestamp = dateFormatter.string(from: Date())
                let filename = "pcm_dump_append_\(timestamp).pcm"
                fileURL = downloadsDirectory.appendingPathComponent(filename)
                
                // Create new file
                FileManager.default.createFile(atPath: fileURL!.path, contents: nil, attributes: nil)
                print("💾 Created append file: \(fileURL!.lastPathComponent)")
            }
            
            guard let fileURL = fileURL else { return }
            
            let fileHandle = try FileHandle(forWritingTo: fileURL)
            fileHandle.seekToEndOfFile()
            fileHandle.write(data)
            fileHandle.closeFile()
            
        } catch {
            print("❌ Failed to append PCM data: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Decoder Setup
    
    // 初始化解碼器 (完全參照 AACELDPlayer(2).swift 的 configureDecoder)
    private func setupDecoder(with config: AACConfiguration) -> Bool {
        print("🔧 套用配置: \(config.name)")
        cleanupDecoder()
        
        // 1. 輸入參數 (AAC-ELD)
        var inDesc = AudioStreamBasicDescription()
        inDesc.mSampleRate       = config.sampleRate
        inDesc.mFormatID         = kAudioFormatMPEG4AAC_ELD
        inDesc.mFormatFlags      = 0
        inDesc.mBytesPerPacket   = 0
        inDesc.mFramesPerPacket  = config.framesPerPacket // 480
        inDesc.mBytesPerFrame    = 0
        inDesc.mChannelsPerFrame = config.channels
        inDesc.mBitsPerChannel   = 0
        inDesc.mReserved         = 0
        
        // 2. 輸出參數 (Int16, 參照參考檔案)
        var outDesc = AudioStreamBasicDescription()
        outDesc.mSampleRate       = 44100 // 參考檔案寫死 44100，這裡我們用 config 值
        outDesc.mFormatID         = kAudioFormatLinearPCM
        outDesc.mFormatFlags      = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        outDesc.mChannelsPerFrame = 2 // 參考檔案寫死 2，這裡我們用 config 值
        outDesc.mBitsPerChannel   = 16
        outDesc.mFramesPerPacket  = 1
        // 計算 BytesPerFrame: 2 * (16/8) = 4
        outDesc.mBytesPerFrame    = UInt32(outDesc.mChannelsPerFrame) * UInt32(outDesc.mBitsPerChannel / 8)
        outDesc.mBytesPerPacket   = outDesc.mBytesPerFrame * outDesc.mFramesPerPacket
        outDesc.mReserved         = 0
        
        self.bytesPerFrame = Int(outDesc.mBytesPerFrame)
        
        // 3. 建立 Converter
        var converter: AudioConverterRef?
        let result = AudioConverterNew(&inDesc, &outDesc, &converter)
        
        if result != noErr {
            print("❌ Converter New Failed: \(result)")
            return false
        }
        
        guard let validConverter = converter else { return false }
        self.audioConverter = validConverter
        
        // 4. 設定 Magic Cookie (AudioSpecificConfig)
        if let cookie = config.cookie, !cookie.isEmpty {
            let cookieData = Data(cookie)
            let cookieStatus = cookieData.withUnsafeBytes { rawBuffer -> OSStatus in
                guard let baseAddress = rawBuffer.baseAddress else { return -1 }
                return AudioConverterSetProperty(
                    validConverter,
                    kAudioConverterDecompressionMagicCookie,
                    UInt32(cookieData.count),
                    baseAddress
                )
            }
            
            if cookieStatus != noErr {
                print("⚠️ Magic Cookie 設定失敗: \(cookieStatus) - 嘗試不使用 Cookie 繼續")
                // 不返回 false，繼續嘗試解碼
            } else {
                print("✅ Magic Cookie 設定成功")
            }
        } else {
            print("ℹ️ 沒有提供 Magic Cookie，直接使用預設配置")
        }
        
        return true
    }
    
    // MARK: - Process Flow
    
    // 開始轉檔流程
    func startConverting(fileData: Data) {
        isPlaying = true // 代表正在轉檔
        
        // 重置 Buffer
        recordedData.removeAll()
        fileURL = nil
        dumpFileCount = 0
        
        // 初始化解碼器
        if !setupDecoder(with: activeConfig) {
            status = "Decoder Init Failed"
            isPlaying = false
            return
        }
        
        let parser = StreamParser()
        let frames = parser.extractFrames(from: fileData, skipBytes: payloadOffset)
        
        if frames.isEmpty {
            status = "❌ 找不到 Frames (Offset?)"
            isPlaying = false
            return
        }
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            
            var successCount = 0
            var failCount = 0
            
            for (index, frameData) in frames.enumerated() {
                if !self.isPlaying { break } // 允許中斷
                
                // 呼叫參照參考檔案邏輯的解碼函式
                let success = self.decodeAndDump(aacFrame: frameData)
                
                if success {
                    successCount += 1
                } else {
                    failCount += 1
                }
                
                // 更新 UI 進度
                if index % 100 == 0 {
                    let total = successCount + failCount
                    let rate = total > 0 ? Double(successCount) / Double(total) * 100 : 0
                    DispatchQueue.main.async {
                        self.status = "轉換中: \(index)/\(frames.count)"
                        self.successRate = String(format: "%.1f%% (✅%d ❌%d)", rate, successCount, failCount)
                    }
                }
            }
            
            // 處理剩餘的 Buffer (Size Based Mode)
            if !self.recordedData.isEmpty {
                self.saveToDownloads(data: self.recordedData)
                self.recordedData.removeAll()
            }
            
            DispatchQueue.main.async {
                self.status = "轉換完成 / 已停止"
                self.isPlaying = false
            }
        }
    }
    
    func stop() {
        isPlaying = false
    }
    
    // 核心解碼函式：參照 AACELDPlayer(2).swift，但只做存檔
    private func decodeAndDump(aacFrame: Data) -> Bool {
        guard let converter = audioConverter else { return false }
        
        // 參考檔案設定：AAC-ELD 標準是 480 frames per packet
        let channels: UInt32 = 2
        let bytesPerFrame = 4 // Int16 Stereo: 2 channels * 2 bytes
        let maxOutputFrames: UInt32 = 480 // ✅ AAC-ELD 標準 frames per packet
        let outputByteCount = Int(maxOutputFrames) * bytesPerFrame // 480 * 4 = 1920 bytes
        
        var decodeStatus: OSStatus = noErr
        var decodeSuccess = false
        
        aacFrame.withUnsafeBytes { inRawBuffer in
            guard let inBaseAddress = inRawBuffer.baseAddress else {
                return
            }
            
            // Allocate temporary PCM output buffer
            var pcmData = Data(count: outputByteCount)
            
            pcmData.withUnsafeMutableBytes { outRawBuffer in
                guard let outBaseAddress = outRawBuffer.baseAddress else {
                    return
                }
                
                // Prepare AudioBufferList for output PCM
                var outBufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: channels,
                        mDataByteSize: UInt32(outputByteCount),
                        mData: outBaseAddress
                    )
                )
                
                var ioOutputDataPackets: UInt32 = maxOutputFrames
                
                // 準備 UserData (PacketContext)
                var packetDesc = AudioStreamPacketDescription(
                    mStartOffset: 0,
                    mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(aacFrame.count)
                )
                
                withUnsafeMutablePointer(to: &packetDesc) { packetDescPtr in
                    var packetInfo = PacketContext(
                        data: inBaseAddress,
                        size: UInt32(aacFrame.count),
                        channelCount: channels,
                        packetDescPtr: packetDescPtr
                    )
                    
                    // Perform decode
                    decodeStatus = AudioConverterFillComplexBuffer(
                        converter,
                        converterInputCallback, // 使用全域 callback
                        &packetInfo,
                        &ioOutputDataPackets,
                        &outBufferList,
                        nil
                    )
                    
                    if decodeStatus == noErr && ioOutputDataPackets > 0 {
                        // Calculate actual bytes produced (參照參考檔案)
                        let framesDecoded = ioOutputDataPackets
                        let bytesProduced = Int(framesDecoded) * bytesPerFrame
                        
                        // 寫入 PCM Dumper
                        let dumpData = Data(bytes: outBaseAddress, count: bytesProduced)
                        self.processPCMData(dumpData)
                        
                        decodeSuccess = true
                    }
                }
            }
        }
        
        return decodeSuccess
    }
}

// MARK: - 4. Callback Helpers (保持不變)

struct PacketContext {
    let data: UnsafeRawPointer
    let size: UInt32
    let channelCount: UInt32
    let packetDescPtr: UnsafeMutablePointer<AudioStreamPacketDescription>
}

func converterInputCallback(
    _ inAudioConverter: AudioConverterRef,
    _ ioNumberDataPackets: UnsafeMutablePointer<UInt32>,
    _ ioData: UnsafeMutablePointer<AudioBufferList>,
    _ outDataPacketDescription: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?,
    _ inUserData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData = inUserData else {
        ioNumberDataPackets.pointee = 0
        return noErr
    }
    
    let context = userData.assumingMemoryBound(to: PacketContext.self)
    
    if ioNumberDataPackets.pointee == 0 { return noErr }
    
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = context.pointee.channelCount
    ioData.pointee.mBuffers.mDataByteSize = context.pointee.size
    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: context.pointee.data)
    
    ioNumberDataPackets.pointee = 1
    
    if let outDesc = outDataPacketDescription {
        outDesc.pointee = context.pointee.packetDescPtr
    }
    
    return noErr
}

// MARK: - 5. UI Implementation

struct ContentView: View {
    @StateObject private var player = NakedStreamPlayer()
    @State private var useRealData = true
    
    let testFileURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("raw_stream.data")
    
    let realFileURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("audioDump-13-53-50.aeld")
    
    var body: some View {
        VStack(spacing: 20) {
            Text("AAC-ELD to PCM Dumper")
                .font(.title2)
                .bold()
            
            // 狀態面板
            VStack(spacing: 10) {
                Text(player.status)
                    .font(.headline)
                    .foregroundColor(player.isPlaying ? .orange : .gray)
                
                HStack {
                    Text("Config:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    
                    Picker("Config", selection: $player.activeConfig) {
                        ForEach(AACConfiguration.allConfigs) { config in
                            Text(config.name).tag(config)
                        }
                    }
                    .pickerStyle(.menu)
                }
                
                // Offset 滑桿 (0 ~ 10 bytes)
                HStack {
                    Text("Skip Bytes: \(player.payloadOffset)")
                        .font(.caption)
                        .frame(width: 80, alignment: .leading)
                    Slider(value: Binding(
                        get: { Double(player.payloadOffset) },
                        set: { player.payloadOffset = Int($0) }
                    ), in: 0...10, step: 1)
                }
                
                Text("Success Rate: " + player.successRate)
                    .font(.caption2)
                    .monospaced()
                
                Text("Output: ~/Downloads/pcm_dump_xxxx.pcm")
                    .font(.caption2)
                    .foregroundColor(.blue)
            }
            .padding()
            .background(Color.secondary.opacity(0.1))
            .cornerRadius(8)
            
            // 檔案選擇與操作
            VStack(spacing: 15) {
                Picker("Source", selection: $useRealData) {
                    Text("Test Noise").tag(false)
                    Text("Real File").tag(true)
                }
                .pickerStyle(.segmented)
                
                if useRealData {
                    Text(realFileURL.lastPathComponent)
                        .font(.caption)
                        .foregroundColor(.blue)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                
                Button(action: {
                    if player.isPlaying {
                        player.stop()
                    } else {
                        startConversion()
                    }
                }) {
                    HStack {
                        Image(systemName: player.isPlaying ? "stop.fill" : "arrow.triangle.2.circlepath")
                        Text(player.isPlaying ? "Stop" : "Start Convert")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(player.isPlaying ? Color.red : Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(10)
                }
                
                // 說明
                Text("轉檔完成後，請至 Downloads 資料夾查看 pcm_dump_*.pcm 檔案。\n可以使用 Ocenaudio 或 ffplay 播放。")
                    .font(.caption2)
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
        .padding()
    }
    
    func startConversion() {
        let fileURL = useRealData ? realFileURL : testFileURL
        
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            player.status = "❌ 檔案不存在"
            return
        }
        
        do {
            let data = try Data(contentsOf: fileURL)
            player.startConverting(fileData: data)
        } catch {
            player.status = "讀取失敗: \(error.localizedDescription)"
        }
    }
}
