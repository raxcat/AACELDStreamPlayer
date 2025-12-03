# AAC-ELD Stream Player

A macOS application for decoding AAC-ELD audio streams and converting them to PCM format.

**Note**: This application can also be used on iOS platforms. Please test it yourself for iOS compatibility.

> [繁體中文版](README-zhTW.md)

## Overview

This project enables you to:
- Parse AAC-ELD audio stream files with custom delimiters
- Decode AAC-ELD packets into PCM (Pulse-Code Modulation) format
- Save decoded audio data as `.pcm` files for playback or analysis

## Architecture

### Core Components

1. **StreamParser**
   - Parses audio streams by splitting packets based on custom delimiter (`FF AA CC DD`)
   - Supports adjustable payload offset to skip packet headers

2. **NakedStreamPlayer**
   - Main decoder class using Apple's AudioToolbox framework
   - Manages `AudioConverter` for AAC-ELD → PCM conversion
   - Implements PCM data accumulation and storage logic

3. **AACConfiguration**
   - Defines audio configuration parameters (sample rate, channels, frames per packet)
   - Optional Magic Cookie (AudioSpecificConfig) configuration

## Technical Details

### AAC-ELD Format Specifications

AAC-ELD (Enhanced Low Delay) is a low-latency audio codec with the following characteristics:

- **Standard Configuration**: Each packet contains **480 frames**
- **Sample Rate**: 44100 Hz (used in this project)
- **Channel Configuration**: 2 channels (stereo)
- **Output Format**: Int16 Packed PCM

### AudioConverter Configuration

#### Input Format (AAC-ELD)

```swift
var inDesc = AudioStreamBasicDescription()
inDesc.mSampleRate       = 44100
inDesc.mFormatID         = kAudioFormatMPEG4AAC_ELD
inDesc.mFormatFlags      = 0
inDesc.mBytesPerPacket   = 0
inDesc.mFramesPerPacket  = 480     // ⚠️ Critical: AAC-ELD standard value
inDesc.mBytesPerFrame    = 0
inDesc.mChannelsPerFrame = 2
inDesc.mBitsPerChannel   = 0
```

#### Output Format (PCM)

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

### Decoding Pipeline

```
Raw File
    ↓
StreamParser splits packets (by FF AA CC DD delimiter)
    ↓
Individual AAC-ELD Packets (each ~480 frames)
    ↓
AudioConverterFillComplexBuffer decodes
    ↓
PCM Data (Int16 Stereo, each packet → 1920 bytes)
    ↓
Accumulate to threshold (default 5MB)
    ↓
Write to ~/Downloads/pcm_dump_*.pcm
```

## 🐛 Critical Issue & Fix

### Issue: Electronic Noise in Decoded Audio

#### Symptoms
The decoded PCM file plays with electronic noise/artifacts instead of clear audio.

#### Root Cause
**Incorrect `maxOutputFrames` parameter**

Original buggy code:
```swift
let maxOutputFrames: UInt32 = 2048  // ❌ Wrong!
let outputByteCount = 2048 * 4      // 8192 bytes
```

#### Problem Analysis

1. **Input/Output Mismatch**
   - AudioConverter was told the input format has **480 frames** per packet (`mFramesPerPacket = 480`)
   - But the decoder was asked to produce **2048 frames**
   - Ratio difference: 2048 ÷ 480 = **4.27x**

2. **Memory and Data Corruption**
   - Decoder receives an AAC packet containing only 480 frames of data
   - Is asked to produce 2048 frames of PCM output
   - The missing 1568 frames (2048 - 480) cannot be obtained from input data
   - Decoder may:
     - Reuse parts of audio data (echoing/repetition)
     - Read uninitialized memory (noise)
     - Incorrectly parse AAC data structure (distortion)

3. **Result**
   - PCM output contains noise, distortion, or repeated audio fragments
   - Sounds like electronic noise

#### Fix

```swift
let maxOutputFrames: UInt32 = 480   // ✅ Correct! Matches AAC-ELD spec
let outputByteCount = 480 * 4       // 1920 bytes
```

**Calculation:**
```
480 frames × 4 bytes per frame = 1920 bytes

Where:
4 bytes per frame = 2 channels × 2 bytes (Int16)
```

#### After Fix

- Input: AAC packet contains 480 frames
- Output: Decoder produces 480 frames of PCM
- ✅ **Perfect 1:1 correspondence**
- ✅ **Audio quality is correct**

### Key Lesson

> **In audio codec work, numbers must match format specifications exactly.**
> 
> AAC-ELD standard specifies each packet = 480 frames. The decoder's `maxOutputFrames` must also be 480. Any mismatch leads to audio distortion.

### Analogy

```
❌ Wrong (2048 frames):
Box contains 480 candies
Request to take out 2048 candies
→ Can only get dust and debris (noise)

✅ Correct (480 frames):
Box contains 480 candies
Request to take out 480 candies
→ Get exactly the right candies (correct audio)
```

## Magic Cookie Explanation

### What is a Magic Cookie?

Magic Cookie (also known as AudioSpecificConfig) contains additional configuration information for the decoder:
- Audio Object Type
- Sampling Frequency Index
- Channel Configuration

### Handling in This Project

**Conclusion: This project's AAC-ELD stream does not require a Magic Cookie**

Test results show:
- With Magic Cookie → Setup fails (error code: 560226676)
- Without Magic Cookie → Decoding succeeds

This indicates the stream already contains sufficient information, or uses standard configuration, not requiring additional AudioSpecificConfig.

Common AAC-ELD Magic Cookie values (for reference):
```swift
[0xF8, 0xE8, 0x50, 0x00]  // 44.1kHz, Stereo
[0xF8, 0xE0, 0x50, 0x00]  // 48kHz, Stereo
[0xF8, 0xE8, 0x48, 0x00]  // 44.1kHz, Mono
```

## Usage

### 1. Prepare Audio File

Place your AAC-ELD audio stream file (`.aeld`) at:
```
~/Downloads/audioDump-XX-XX-XX.aeld
```

Or update the `realFileURL` path in `ContentView`.

### 2. Run the Application

1. Open the project in Xcode
2. Build and run (⌘R)
3. Select audio configuration (recommend "No Cookie")
4. Adjust Skip Bytes parameter (if packets have headers)
5. Click "Start Convert" to begin conversion

### 3. Play PCM Files

After conversion, PCM files are saved to `~/Downloads/`

Using ffplay:
```bash
ffplay -f s16le -ar 44100 -ac 2 ~/Downloads/pcm_dump_*.pcm
```

Parameter explanation:
- `-f s16le`: Signed 16-bit little-endian PCM format
- `-ar 44100`: Sample rate 44.1kHz
- `-ac 2`: 2 channels (stereo)

Using Ocenaudio:
1. Open Ocenaudio
2. File → Open
3. Select the `.pcm` file
4. Set import parameters:
   - Sample Rate: 44100 Hz
   - Channels: 2 (Stereo)
   - Encoding: Signed 16-bit PCM
   - Byte Order: Little Endian

## Project Structure

```
AACELDPlayer/
├── AACELDPlayer/
│   ├── AACELDPlayerApp.swift          # App entry point
│   ├── AACELDStreamPlayer.swift       # Main implementation
│   └── Assets.xcassets/
├── AACELDPlayer.xcodeproj/
├── LICENSE                            # MIT License
├── README.md                          # English documentation
└── README-zhTW.md                     # Traditional Chinese documentation
```

## Core Classes & Functions

### `StreamParser`
- `extractFrames(from:skipBytes:)` - Splits packets by delimiter

### `NakedStreamPlayer`
- `setupDecoder(with:)` - Initialize AudioConverter
- `startConverting(fileData:)` - Start conversion process
- `decodeAndDump(aacFrame:)` - Decode a single packet
- `processPCMData(_:)` - Accumulate and save PCM data

### `PacketContext`
Context information provided to AudioConverter callback

### `converterInputCallback`
Input data callback function for AudioConverter

## Technical Specifications

| Item | Value |
|------|-------|
| Input Format | AAC-ELD |
| Output Format | Int16 Stereo PCM |
| Sample Rate | 44100 Hz |
| Channels | 2 (Stereo) |
| Frames per Packet | 480 |
| Bytes per Frame | 4 (2ch × 2bytes) |
| PCM Output per Packet | 1920 bytes |
| Delimiter | `FF AA CC DD` |
| PCM Storage Mode | Size-based (5MB per file) |

## System Requirements

### macOS
- macOS 10.15 or later
- Xcode 14.0 or later
- Swift 5.5 or later

### iOS (experimental)
- iOS 13.0 or later
- Core functionality should work, but UI may need adjustments
- Please test thoroughly before production use

## References

- [Audio Converter Services - Apple Documentation](https://developer.apple.com/documentation/audiotoolbox/audio_converter_services)
- [AAC-ELD Specification](https://en.wikipedia.org/wiki/High-Efficiency_Advanced_Audio_Coding#AAC-ELD)
- [Core Audio Data Types](https://developer.apple.com/documentation/coreaudio/core_audio_data_types)

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## Author

Brian

---

**Last Updated**: December 3, 2025

**Version**: 1.0.0 - Fixed maxOutputFrames bug, successfully decodes AAC-ELD streams
