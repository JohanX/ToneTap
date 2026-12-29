import test from 'node:test';
import assert from 'node:assert/strict';
import {
  applyPresetToApp,
  clampBandGain,
  computeEqCurvePoints,
  computeEqResponseDb,
  computeStereoBalanceGains,
  countAppsRoutedToDevice,
  createCustomPreset,
  dbToGain,
  deviceUsesSoftwareVolume,
  formatBalance,
  formatDb,
  formatFrequency,
  formatVolumeDb,
  gainToDb,
  isEffectivelyAudible,
  isValidPresetName,
  sanitizeVolume,
  volumePercentToGain,
} from './audioMath';
import { BUILT_IN_PRESETS, DEFAULT_APPS, DEFAULT_DEVICES } from '../data/defaults';
import { generateSwiftPackageFiles } from './swiftExport';

test('volumePercentToGain handles mute, unity, and overdrive accurately', () => {
  assert.equal(volumePercentToGain(0, false), 0);
  assert.equal(volumePercentToGain(100, true), 0);
  assert.equal(volumePercentToGain(100, false), 1);
  assert.equal(volumePercentToGain(200, false), 2);
  assert.equal(volumePercentToGain(400, false), 4);
  // Clamps above 400%
  assert.equal(volumePercentToGain(600, false), 4);
});

test('gainToDb and dbToGain round-trip within floating-point tolerance', () => {
  assert.equal(gainToDb(0), -Infinity);
  assert.equal(Math.round(gainToDb(1)), 0);
  assert.ok(Math.abs(gainToDb(2) - 6.02) < 0.05);
  assert.ok(Math.abs(dbToGain(6) - 1.995) < 0.02);
  assert.equal(dbToGain(-96), 0);
});

test('formatDb and formatVolumeDb produce clean tabular labels', () => {
  assert.equal(formatDb(0), '0.0 dB');
  assert.equal(formatDb(-0.01), '0.0 dB');
  assert.equal(formatDb(3.5), '+3.5 dB');
  assert.equal(formatDb(-6.2), '-6.2 dB');
  assert.equal(formatDb(-Infinity), '-∞ dB');
  assert.equal(formatVolumeDb(100, true), 'Muted');
  assert.equal(formatVolumeDb(100, false), '0.0 dB');
  assert.equal(formatVolumeDb(200, false), '+6.0 dB');
});

test('formatFrequency formats Hz and kHz cleanly', () => {
  assert.equal(formatFrequency(32), '32 Hz');
  assert.equal(formatFrequency(500), '500 Hz');
  assert.equal(formatFrequency(1000), '1 kHz');
  assert.equal(formatFrequency(16000), '16 kHz');
});

test('computeEqResponseDb reflects bypass, boost, and high-pass rolloff', () => {
  const flat: [number, number, number, number, number, number, number, number, number, number] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ];
  assert.equal(computeEqResponseDb(1000, flat, 0, true, 20), 0);

  const bassBoost = BUILT_IN_PRESETS.find((p) => p.id === 'bass-boost')!;
  const bypassed = computeEqResponseDb(64, bassBoost.bands, bassBoost.preampDb, false, 20);
  assert.equal(bypassed, 0);

  const lowActive = computeEqResponseDb(64, bassBoost.bands, 0, true, 20);
  const midActive = computeEqResponseDb(1000, bassBoost.bands, 0, true, 20);
  assert.ok(lowActive > midActive + 3);

  const hpfAttenuated = computeEqResponseDb(32, flat, 0, true, 120);
  assert.ok(hpfAttenuated < -10);

  const points = computeEqCurvePoints(bassBoost.bands, bassBoost.preampDb, true, 20, 48);
  assert.equal(points.length, 49);
  assert.equal(points[0].x, 0);
  assert.equal(points[48].x, 1);
});

test('clampBandGain and sanitizeVolume enforce DSP bounds', () => {
  assert.equal(clampBandGain(18), 12);
  assert.equal(clampBandGain(-20), -12);
  assert.equal(clampBandGain(2.3), 2.5);
  assert.equal(sanitizeVolume(149.7, 400), 150);
  assert.equal(sanitizeVolume(350, 200), 200);
  assert.equal(sanitizeVolume(-10, 400), 0);
});

test('preset validation and custom creation work cleanly', () => {
  assert.equal(isValidPresetName('', BUILT_IN_PRESETS).valid, false);
  assert.equal(isValidPresetName('Flat', BUILT_IN_PRESETS).valid, false);
  assert.equal(isValidPresetName('A'.repeat(40), BUILT_IN_PRESETS).valid, false);
  assert.equal(isValidPresetName('Late Night Desk', BUILT_IN_PRESETS).valid, true);

  const created = createCustomPreset(
    'Late Night Desk',
    [3, 2, 0, 0, 1, 2, 2, 1, -1, -2],
    -1,
    BUILT_IN_PRESETS,
  );
  assert.equal(created.category, 'custom');
  assert.equal(created.id, 'custom-late-night-desk');

  const updatedApp = applyPresetToApp(DEFAULT_APPS[0], created);
  assert.equal(updatedApp.presetId, created.id);
  assert.equal(updatedApp.effects.eqEnabled, true);
  assert.deepEqual(updatedApp.bands, created.bands);
});

test('solo and mute audibility resolution matches mixer semantics', () => {
  const apps = DEFAULT_APPS.map((a) => ({ ...a, solo: false, muted: false, volume: 80 }));
  assert.equal(isEffectivelyAudible(apps[0], apps), true);

  apps[1].solo = true;
  assert.equal(isEffectivelyAudible(apps[0], apps), false);
  assert.equal(isEffectivelyAudible(apps[1], apps), true);

  apps[1].muted = true;
  assert.equal(isEffectivelyAudible(apps[1], apps), false);
});

test('countAppsRoutedToDevice resolves default routes properly', () => {
  const count = countAppsRoutedToDevice('mbp-speakers', DEFAULT_APPS, 'mbp-speakers');
  assert.ok(count >= 1); // Safari uses 'default' -> mbp-speakers
});

test('global balance math and external USB software volume detection work accurately', () => {
  assert.deepEqual(computeStereoBalanceGains(0), { left: 1, right: 1 });
  assert.deepEqual(computeStereoBalanceGains(-0.5), { left: 1, right: 0.5 });
  assert.deepEqual(computeStereoBalanceGains(0.6), { left: 0.4, right: 1 });
  assert.deepEqual(computeStereoBalanceGains(-2), { left: 1, right: 0 });
  assert.equal(formatBalance(0), 'Center');
  assert.equal(formatBalance(-0.35), 'L 35%');
  assert.equal(formatBalance(0.5), 'R 50%');

  const mAudio = DEFAULT_DEVICES.find((d) => d.id === 'm-audio-air-192-4')!;
  const speakers = DEFAULT_DEVICES.find((d) => d.id === 'mbp-speakers')!;
  assert.equal(deviceUsesSoftwareVolume(mAudio), true);
  assert.equal(deviceUsesSoftwareVolume(speakers), false);
});

test('generateSwiftPackageFiles targets macOS 26.0+ with live app/device discovery and real process taps', () => {
  const files = generateSwiftPackageFiles(DEFAULT_APPS, DEFAULT_DEVICES, BUILT_IN_PRESETS);
  assert.equal(files.length, 7);
  const pkg = files.find((f) => f.filename === 'Package.swift')!;
  assert.ok(pkg.content.includes('.macOS("26.0")'));
  assert.ok(pkg.content.includes('swift-tools-version: 6.0'));

  const tap = files.find((f) => f.filename === 'AudioTapEngine.swift')!;
  assert.ok(tap.content.includes('AudioHardwareCreateProcessTap'));
  assert.ok(tap.content.includes('deviceSupportsHardwareVolume'));
  assert.ok(tap.content.includes('AudioObjectIsPropertySettable'));
  assert.ok(tap.content.includes('startGlobalSoftwareVolumeTap'));
  assert.ok(tap.content.includes('kAudioHardwarePropertyProcessObjectList'));
  assert.ok(tap.content.includes('kAudioHardwarePropertyDevices'));
  assert.ok(tap.content.includes('NSWorkspace.shared.runningApplications'));
  assert.ok(tap.content.includes('setMasterBalance'));
  assert.ok(tap.content.includes('nonisolated(unsafe) private var pollTask'));
  // Regression: Swift key-path backslash must survive the TS template literal.
  assert.ok(tap.content.includes('sorted.map(\\.bundleID)'));
  assert.ok(!tap.content.includes('sorted.map(.bundleID)'));
  // Regression: CoreAudio IO blocks must be created in a nonisolated context so
  // Swift 6 does not insert a MainActor isolation check on the real-time IO thread.
  assert.ok(tap.content.includes('private nonisolated static func makeRealtimeIOBlock'));
  assert.ok(tap.content.includes('Self.makeRealtimeIOBlock(processor: processor)'));
  assert.ok(!tap.content.includes('AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) {'));
  assert.ok(!tap.content.includes('AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) {'));
  assert.ok(tap.content.includes('resolveOwningApplication'));
  assert.ok(tap.content.includes('proc_pidinfo'));
  assert.ok(tap.content.includes('outermostAppBundleURL'));
  assert.ok(tap.content.includes('cleanDisplayName'));
  assert.ok(!tap.content.includes('com.spotify.client'));

  const eq = files.find((f) => f.filename === 'EQProcessor.swift')!;
  assert.ok(eq.content.includes('vDSP_biquad'));
  assert.ok(eq.content.includes('setBalance'));
  assert.ok(eq.content.includes('highPassCoefficients'));
  assert.ok(eq.content.includes('os_unfair_lock_trylock'));
  assert.ok(eq.content.includes('consumePeakLevel'));

  const appFile = files.find((f) => f.filename === 'ToneTapApp.swift')!;
  assert.ok(appFile.content.includes('ToneTapAppDelegate'));
  assert.ok(appFile.content.includes('NSStatusBar.system.statusItem'));
  assert.ok(appFile.content.includes('NSPanel'));
  // Regression: panels must stay below system TCC permission dialogs.
  assert.ok(appFile.content.includes('panel.level = .floating'));
  assert.ok(!appFile.content.includes('panel.level = .statusBar'));
  assert.ok(appFile.content.includes('blendingMode: .behindWindow'));
  assert.ok(!appFile.content.includes('MenuBarExtra'));
  assert.ok(appFile.content.includes('displayedApps'));
  assert.ok(appFile.content.includes('Global Balance'));
  assert.ok(appFile.content.includes('SegmentedLevelMeter'));
  assert.ok(appFile.content.includes('SlimFaderSlider'));
  assert.ok(appFile.content.includes('EqCurveCanvas'));
  assert.ok(appFile.content.includes('VerticalEqFader'));
  assert.ok(appFile.content.includes('ThemeSegmentedControl'));
  assert.ok(appFile.content.includes('animationBehavior = .none'));
  assert.ok(!appFile.content.includes('com.spotify.client'));
  assert.ok(!appFile.content.includes('studio-monitors'));

  const plist = files.find((f) => f.filename === 'Info.plist')!;
  assert.ok(plist.content.includes('NSAudioCaptureUsageDescription'));
  assert.ok(plist.content.includes('<string>26.0</string>'));

  const buildScript = files.find((f) => f.filename === 'build-app.sh')!;
  assert.ok(buildScript.content.includes('codesign --force --deep --sign -'));
});
