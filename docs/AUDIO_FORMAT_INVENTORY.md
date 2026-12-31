# Audio Format Inventory (U1 / Phase 0.3)

This note records the audio-buffer formats ToneTap's DSP path is required to
handle, together with the source-derived CoreAudio contract and the runtime
checks that enforce it. Hardware capture of every tap/aggregate stream format
still belongs to the manual macOS validation matrix (`U3`), because the CI
environment has no audio devices or System Audio Recording permission.

## Signal paths

| Path | Source / destination | Format contract |
|---|---|---|
| Per-app tap | `CATapDescription(stereoMixdownOfProcesses:)` → private aggregate (`AudioTapEngine+Taps.swift`) | Stereo mixdown tap; sample rate follows target output device, fallback `48_000` when unreported |
| Global software-volume tap | `CATapDescription(stereoGlobalTapButExcludeProcesses:)` → private aggregate (`AudioTapEngine+Volume.swift`) | Stereo global tap; sample rate follows target output device, fallback `48_000` when unreported |
| Aggregate output | Target output subdevice (`kAudioAggregateDeviceMainSubDeviceKey`) | Device-provided channel count/format; ToneTap writes only the first two channels and leaves any extra output channels silent |
| Aggregate input | Tap appended after subdevice input streams | Tap stream is validated with `kAudioTapPropertyFormat`; if the target is a bidirectional device, earlier input buffers are skipped with `inputBufferOffset` |

## Supported stream/ASBD contract

Validated by `EQProcessor.isSupportedTapFormat` before any tap IOProc is
installed (`EQProcessor.tapFormatValidationError`):

- `mFormatID == kAudioFormatLinearPCM`
- `mFormatFlags & kAudioFormatFlagIsFloat != 0`
- `mBitsPerChannel == 32` (Float32 samples, native endian)
- `mChannelsPerFrame` is `1` or `2`
- `mSampleRate` is finite and `> 0`

Interleaved and non-interleaved flags are both accepted; the actual buffer
geometry supplied to `process` determines the layout:

| Input `AudioBufferList` | Output `AudioBufferList` | Result |
|---|---|---|
| 1 buffer, 1 channel (mono, layout-agnostic) | 1 buffer, 1 channel | Mono gain/balance/limiting |
| 1 buffer, 1 channel | 1 buffer, N ≥ 2 channels (interleaved) | Duplicated to channels 1–2; channels 3..N silent |
| 1 buffer, 1 channel | N ≥ 2 buffers, 1 channel each (planar) | Duplicated to buffers 1–2; buffers 3..N silent |
| 1 buffer, 2 channels (stereo interleaved) | 1 buffer, N ≥ 2 channels | Channels 1–2 processed; channels 3..N silent |
| 2 buffers, 1 channel each (stereo planar) | N ≥ 2 buffers, 1 channel each | Buffers 1–2 processed; buffers 3..N silent |
| Stereo input | Opposite stereo layout (interleaved ↔ planar) | Unsupported → all outputs zeroed |
| Any stereo input | Mono output (1 channel) | Unsupported → all outputs zeroed |
| Any other geometry (0 buffers, >2 input channels/buffers, multichannel buffers in planar list, null `mData`, zero-length buffers) | Any | Unsupported → all outputs zeroed |

## Defensive rules in `EQProcessor.process`

- Every output buffer is zeroed at entry, so unsupported/early-return paths
  always produce deterministic silence and never stale/partial audio.
- Frame counts are derived from `mDataByteSize / MemoryLayout<Float>.size` and
  reduced by `min` across participating buffers; output capacity is never
  exceeded.
- Inputs are indexed after `inputBufferOffset`; leading non-tap buffers are
  ignored and offsets outside the list fall back to silence.
- No allocation, locking wait, logging, or UI work is added to the render
  callback; the existing `trylock` behavior is unchanged.
- In-place aliasing is unsupported and yields silence rather than undefined
  output.

## Hardware verification still required

On a real macOS host, capture and record for per-app and global taps:
ASBD format ID/flags/sample rate/channels/bytes-per-frame, interleaved flag,
number of input buffers reported by `kAudioDevicePropertyStreamConfiguration`,
and whether a bidirectional target prepends subdevice input buffers. Update
this file if a real device reports a layout outside the table above.
