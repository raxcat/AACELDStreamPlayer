# AAC-ELD Stream Player

一個用於解碼 AAC-ELD 音訊串流並轉換為 PCM 格式的 macOS 應用程式。

**注意**：此應用程式也可以在 iOS 平台上使用，請自行測試 iOS 相容性。

## 專案簡介

此專案能夠：
- 解析包含自定義分隔符號的 AAC-ELD 音訊串流檔案
- 將 AAC-ELD 封包解碼為 PCM (Pulse-Code Modulation) 格式
- 將解碼後的音訊數據儲存為 `.pcm` 檔案供後續播放或分析

## 技術架構

### 核心組件

1. **StreamParser**
   - 負責解析音訊串流，根據自定義分隔符號 (`FF AA CC DD`) 切割封包
   - 支援可調整的 payload offset，可跳過封包前的 header 資訊

2. **NakedStreamPlayer**
   - 主要的解碼器類別，使用 Apple 的 AudioToolbox 框架
   - 管理 `AudioConverter` 進行 AAC-ELD → PCM 轉換
   - 實作 PCM 數據的累積與儲存邏輯

3. **AACConfiguration**
   - 定義音訊配置參數（採樣率、聲道數、每個封包的幀數）
   - 可選的 Magic Cookie (AudioSpecificConfig) 配置

## 關鍵技術細節

### AAC-ELD 格式規格

AAC-ELD (Enhanced Low Delay) 是一種低延遲的音訊編碼格式，具有以下特性：

- **標準配置**：每個 packet 包含 **480 frames**
- **採樣率**：44100 Hz (本專案使用)
- **聲道配置**：2 聲道 (立體聲)
- **輸出格式**：Int16 Packed PCM

### AudioConverter 配置

#### 輸入格式 (AAC-ELD)

```swift
var inDesc = AudioStreamBasicDescription()
inDesc.mSampleRate       = 44100
inDesc.mFormatID         = kAudioFormatMPEG4AAC_ELD
inDesc.mFormatFlags      = 0
inDesc.mBytesPerPacket   = 0
inDesc.mFramesPerPacket  = 480     // ⚠️ 關鍵：AAC-ELD 標準值
inDesc.mBytesPerFrame    = 0
inDesc.mChannelsPerFrame = 2
inDesc.mBitsPerChannel   = 0
```

#### 輸出格式 (PCM)

```swift
var outDesc = AudioStreamBasicDescription()
outDesc.mSampleRate       = 44100
outDesc.mFormatID         = kAudioFormatLinearPCM
outDesc.mFormatFlags      = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
outDesc.mChannelsPerFrame = 2
outDesc.mBitsPerChannel   = 16
outDesc.mFramesPerPacket  = 1
outDesc.mBytesPerFrame    = 4      // 2 channels × 2 bytes (Int16)
outDesc.mBytesPerPacket   = 4
```

### 解碼流程

```
原始檔案
    ↓
StreamParser 切割封包 (根據 FF AA CC DD 分隔符)
    ↓
逐個 AAC-ELD Packet (每個約 480 frames)
    ↓
AudioConverterFillComplexBuffer 解碼
    ↓
PCM Data (Int16 Stereo, 每個 packet → 1920 bytes)
    ↓
累積至閾值 (預設 5MB)
    ↓
寫入 ~/Downloads/pcm_dump_*.pcm
```

## 🐛 重要問題記錄與修正

### 問題：解碼輸出電子噪音

#### 現象
解碼後的 PCM 檔案播放時聽起來像電子音/噪音，而非正常的音訊內容。

#### 根本原因
**`maxOutputFrames` 參數設定錯誤**

原始錯誤代碼：
```swift
let maxOutputFrames: UInt32 = 2048  // ❌ 錯誤！
let outputByteCount = 2048 * 4      // 8192 bytes
```

#### 問題分析

1. **輸入輸出不匹配**
   - AudioConverter 被告知輸入格式每個 packet 包含 **480 frames** (`mFramesPerPacket = 480`)
   - 但解碼時卻要求產生 **2048 frames**
   - 比例差異：2048 ÷ 480 = **4.27 倍**

2. **記憶體與數據錯誤**
   - 解碼器收到一個只包含 480 frames 數據的 AAC packet
   - 被要求產生 2048 frames 的 PCM 輸出
   - 不足的 1568 frames (2048 - 480) 無法從輸入數據中獲得
   - 解碼器可能：
     - 重複使用部分音訊數據
     - 讀取到未初始化的記憶體
     - 錯誤解析 AAC 數據結構

3. **結果**
   - PCM 輸出包含大量噪音、失真、或重複的音訊片段
   - 聽起來像電子音

#### 修正方案

```swift
let maxOutputFrames: UInt32 = 480   // ✅ 正確！與 AAC-ELD 規格一致
let outputByteCount = 480 * 4       // 1920 bytes
```

**計算說明：**
```
480 frames × 4 bytes per frame = 1920 bytes

其中：
4 bytes per frame = 2 channels × 2 bytes (Int16)
```

#### 修正後的效果

- 輸入：AAC packet 包含 480 frames
- 輸出：解碼產生 480 frames 的 PCM
- ✅ **完美 1:1 對應**
- ✅ **音訊品質正常**

### 關鍵教訓

> **在音訊編解碼中，數字必須精確匹配格式規格。**
> 
> AAC-ELD 標準規定每個 packet = 480 frames，解碼時的 `maxOutputFrames` 必須也設為 480，任何不一致都會導致音訊失真。

### 類比理解

```
❌ 錯誤情況（2048 frames）：
盒子裡裝了 480 顆糖果
卻要求拿出 2048 顆糖果
→ 只能拿到灰塵和雜質（噪音）

✅ 正確情況（480 frames）：
盒子裡裝了 480 顆糖果
要求拿出 480 顆糖果
→ 剛好拿到正確的糖果（正常音訊）
```

## Magic Cookie 說明

### 什麼是 Magic Cookie？

Magic Cookie (也稱為 AudioSpecificConfig) 包含解碼器需要的額外配置資訊：
- 音訊對象類型 (Audio Object Type)
- 採樣率索引 (Sampling Frequency Index)
- 聲道配置 (Channel Configuration)

### 本專案的處理

**結論：本專案的 AAC-ELD 串流不需要 Magic Cookie**

測試結果顯示：
- 使用 Magic Cookie → 設定失敗 (錯誤碼: 560226676)
- 不使用 Magic Cookie → 解碼成功

這表示串流本身已包含足夠的資訊，或使用的是標準配置，不需要額外的 AudioSpecificConfig。

常見的 AAC-ELD Magic Cookie 值（供參考）：
```swift
[0xF8, 0xE8, 0x50, 0x00]  // 44.1kHz, Stereo
[0xF8, 0xE0, 0x50, 0x00]  // 48kHz, Stereo
[0xF8, 0xE8, 0x48, 0x00]  // 44.1kHz, Mono
```

## 使用方式

### 1. 準備音訊檔案

將 AAC-ELD 音訊串流檔案 (`.aeld`) 放置到：
```
~/Downloads/audioDump-XX-XX-XX.aeld
```

或更新 `ContentView` 中的 `realFileURL` 路徑。

### 2. 執行應用程式

1. 在 Xcode 中開啟專案
2. 編譯並執行 (⌘R)
3. 選擇音訊配置（建議使用 "No Cookie"）
4. 調整 Skip Bytes 參數（如果封包前有 header）
5. 點擊 "Start Convert" 開始轉換

### 3. 播放 PCM 檔案

轉換完成後，PCM 檔案會儲存在 `~/Downloads/`

使用 ffplay 播放：
```bash
ffplay -f s16le -ar 44100 -ac 2 ~/Downloads/pcm_dump_*.pcm
```

參數說明：
- `-f s16le`: Signed 16-bit little-endian PCM 格式
- `-ar 44100`: 採樣率 44.1kHz
- `-ac 2`: 2 聲道（立體聲）

使用 Ocenaudio 播放：
1. 開啟 Ocenaudio
2. File → Open
3. 選擇 `.pcm` 檔案
4. 設定匯入參數：
   - Sample Rate: 44100 Hz
   - Channels: 2 (Stereo)
   - Encoding: Signed 16-bit PCM
   - Byte Order: Little Endian

## 專案結構

```
AACELDPlayer/
├── AACELDPlayer/
│   ├── AACELDPlayerApp.swift          # App 入口
│   ├── AACELDStreamPlayer.swift       # 主要實作
│   └── Assets.xcassets/
├── AACELDPlayer.xcodeproj/
├── LICENSE                            # MIT License 授權文件
├── README.md                          # 英文版說明文件
└── README-zhTW.md                     # 繁體中文版說明文件
```

## 核心類別與函式

### `StreamParser`
- `extractFrames(from:skipBytes:)` - 根據分隔符號切割封包

### `NakedStreamPlayer`
- `setupDecoder(with:)` - 初始化 AudioConverter
- `startConverting(fileData:)` - 開始轉換流程
- `decodeAndDump(aacFrame:)` - 解碼單個封包
- `processPCMData(_:)` - 累積與儲存 PCM 數據

### `PacketContext`
提供給 AudioConverter callback 的上下文資訊

### `converterInputCallback`
AudioConverter 的輸入數據回調函式

## 技術規格總結

| 項目 | 值 |
|------|-----|
| 輸入格式 | AAC-ELD |
| 輸出格式 | Int16 Stereo PCM |
| 採樣率 | 44100 Hz |
| 聲道數 | 2 (Stereo) |
| 每個 Packet 的 Frames | 480 |
| 每個 Frame 的 Bytes | 4 (2ch × 2bytes) |
| 每個 Packet 的 PCM 輸出 | 1920 bytes |
| 分隔符號 | `FF AA CC DD` |
| PCM 儲存模式 | Size-based (5MB per file) |

## 系統需求

### macOS
- macOS 10.15 或更新版本
- Xcode 14.0 或更新版本
- Swift 5.5 或更新版本

### iOS (實驗性質)
- iOS 13.0 或更新版本
- 核心功能應可正常運作，但 UI 可能需要調整
- 正式使用前請自行充分測試

## 參考資料

- [Audio Converter Services - Apple Documentation](https://developer.apple.com/documentation/audiotoolbox/audio_converter_services)
- [AAC-ELD Specification](https://en.wikipedia.org/wiki/High-Efficiency_Advanced_Audio_Coding#AAC-ELD)
- [Core Audio Data Types](https://developer.apple.com/documentation/coreaudio/core_audio_data_types)

## 授權

此專案採用 MIT License 授權 - 詳見 [LICENSE](LICENSE) 文件。

## 作者

Brian

---

**最後更新**：2025-12-03

**版本**：1.0.0 - 修正 maxOutputFrames 錯誤，成功解碼 AAC-ELD 串流

