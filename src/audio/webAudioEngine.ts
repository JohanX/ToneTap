import { EQ_BAND_FREQUENCIES, type AudioAppChannel, type AuditionSignal } from '../types/audio';
import { dbToGain, volumePercentToGain } from '../utils/audioMath';

/**
 * Real-time browser Web Audio API DSP engine so users can genuinely audition
 * per-app volume, overdrive (+12 dB), 10-band peaking EQ, preamp gain,
 * high-pass filter, Magic Boost compression, stereo panning, and soft limiting.
 */
class WebAudioAuditionEngine {
  private ctx: AudioContext | null = null;
  private sourceTimer: number | null = null;
  private noiseNode: AudioBufferSourceNode | null = null;
  private activeAppId: string | null = null;
  private signalGain: GainNode | null = null;
  private hpfNode: BiquadFilterNode | null = null;
  private eqNodes: BiquadFilterNode[] = [];
  private preampNode: GainNode | null = null;
  private compressorNode: DynamicsCompressorNode | null = null;
  private pannerNode: StereoPannerNode | null = null;
  private appGainNode: GainNode | null = null;
  private limiterNode: DynamicsCompressorNode | null = null;
  private analyser: AnalyserNode | null = null;
  private masterGain: GainNode | null = null;
  private masterBalanceNode: StereoPannerNode | null = null;
  private frequencyData: Uint8Array<ArrayBuffer> = new Uint8Array(new ArrayBuffer(64));

  private ensureGraph(): AudioContext {
    if (this.ctx) return this.ctx;
    const AudioCtx = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
    const ctx = new AudioCtx();
    this.ctx = ctx;

    const signalGain = ctx.createGain();
    signalGain.gain.value = 0.28;

    const hpfNode = ctx.createBiquadFilter();
    hpfNode.type = 'highpass';
    hpfNode.frequency.value = 20;
    hpfNode.Q.value = 0.707;

    const preampNode = ctx.createGain();
    preampNode.gain.value = 1;

    const eqNodes = EQ_BAND_FREQUENCIES.map((freq, index) => {
      const node = ctx.createBiquadFilter();
      node.type = index === 0 ? 'lowshelf' : index === EQ_BAND_FREQUENCIES.length - 1 ? 'highshelf' : 'peaking';
      node.frequency.value = freq;
      node.Q.value = 1.4;
      node.gain.value = 0;
      return node;
    });

    const compressorNode = ctx.createDynamicsCompressor();
    compressorNode.threshold.value = -24;
    compressorNode.knee.value = 18;
    compressorNode.ratio.value = 1;
    compressorNode.attack.value = 0.008;
    compressorNode.release.value = 0.16;

    const pannerNode = ctx.createStereoPanner();
    pannerNode.pan.value = 0;

    const appGainNode = ctx.createGain();
    appGainNode.gain.value = 0.8;

    const limiterNode = ctx.createDynamicsCompressor();
    limiterNode.threshold.value = -1.5;
    limiterNode.knee.value = 0;
    limiterNode.ratio.value = 20;
    limiterNode.attack.value = 0.002;
    limiterNode.release.value = 0.08;

    const masterGain = ctx.createGain();
    masterGain.gain.value = 0.7;

    const masterBalanceNode = ctx.createStereoPanner();
    masterBalanceNode.pan.value = 0;

    const analyser = ctx.createAnalyser();
    analyser.fftSize = 256;
    analyser.smoothingTimeConstant = 0.78;
    this.frequencyData = new Uint8Array(new ArrayBuffer(analyser.frequencyBinCount));

    // Wire DSP chain: signal -> HPF -> Preamp -> 10-band EQ -> Magic Boost -> App Pan -> App Gain -> Limiter -> Master Gain -> Master Balance -> Analyser -> Out
    signalGain.connect(hpfNode);
    hpfNode.connect(preampNode);
    let prev: AudioNode = preampNode;
    for (const eq of eqNodes) {
      prev.connect(eq);
      prev = eq;
    }
    prev.connect(compressorNode);
    compressorNode.connect(pannerNode);
    pannerNode.connect(appGainNode);
    appGainNode.connect(limiterNode);
    limiterNode.connect(masterGain);
    masterGain.connect(masterBalanceNode);
    masterBalanceNode.connect(analyser);
    analyser.connect(ctx.destination);

    this.signalGain = signalGain;
    this.hpfNode = hpfNode;
    this.preampNode = preampNode;
    this.eqNodes = eqNodes;
    this.compressorNode = compressorNode;
    this.pannerNode = pannerNode;
    this.appGainNode = appGainNode;
    this.limiterNode = limiterNode;
    this.masterGain = masterGain;
    this.masterBalanceNode = masterBalanceNode;
    this.analyser = analyser;

    return ctx;
  }

  public getAuditioningAppId(): string | null {
    return this.activeAppId;
  }

  public startAudition(
    app: AudioAppChannel,
    systemVolumePercent: number,
    systemMuted: boolean,
    globalBalance = 0,
  ): void {
    const ctx = this.ensureGraph();
    if (ctx.state === 'suspended') {
      void ctx.resume();
    }
    this.stopSourceOnly();
    this.activeAppId = app.id;
    this.syncParams(app, systemVolumePercent, systemMuted, globalBalance);
    this.startSignal(app.auditionSignal, ctx);
  }

  public stop(): void {
    this.stopSourceOnly();
    this.activeAppId = null;
  }

  private stopSourceOnly(): void {
    if (this.sourceTimer !== null) {
      window.clearInterval(this.sourceTimer);
      this.sourceTimer = null;
    }
    if (this.noiseNode) {
      try {
        this.noiseNode.stop();
        this.noiseNode.disconnect();
      } catch {
        // node may already have stopped
      }
      this.noiseNode = null;
    }
  }

  private startSignal(signal: AuditionSignal, ctx: AudioContext): void {
    if (!this.signalGain) return;
    const target = this.signalGain;

    if (signal === 'pink') {
      const length = ctx.sampleRate * 3;
      const buffer = ctx.createBuffer(2, length, ctx.sampleRate);
      for (let ch = 0; ch < 2; ch++) {
        const data = buffer.getChannelData(ch);
        let b0 = 0, b1 = 0, b2 = 0, b3 = 0, b4 = 0, b5 = 0, b6 = 0;
        for (let i = 0; i < length; i++) {
          const white = Math.random() * 2 - 1;
          b0 = 0.99886 * b0 + white * 0.0555179;
          b1 = 0.99332 * b1 + white * 0.0750759;
          b2 = 0.96900 * b2 + white * 0.1538520;
          b3 = 0.86650 * b3 + white * 0.3104856;
          b4 = 0.55000 * b4 + white * 0.5329522;
          b5 = -0.7616 * b5 - white * 0.0168980;
          data[i] = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362) * 0.06;
          b6 = white * 0.115926;
        }
      }
      const src = ctx.createBufferSource();
      src.buffer = buffer;
      src.loop = true;
      src.connect(target);
      src.start();
      this.noiseNode = src;
      return;
    }

    const chordProgressions: Record<Exclude<AuditionSignal, 'pink'>, number[][]> = {
      music: [
        [110, 220, 261.63, 329.63, 493.88],
        [87.31, 174.61, 220, 261.63, 392.0],
        [130.81, 196.0, 261.63, 329.63, 392.0],
        [98.0, 196.0, 246.94, 293.66, 440.0],
      ],
      ambient: [
        [130.81, 196.0, 246.94, 293.66, 523.25],
        [146.83, 220.0, 261.63, 329.63, 440.0],
      ],
      voice: [
        [185, 370, 555, 740, 1480],
        [165, 330, 660, 1100, 2200],
        [205, 410, 820, 1230, 2460],
      ],
    };

    const chords = chordProgressions[signal];
    let step = 0;

    const triggerChord = () => {
      if (!this.ctx || !this.signalGain) return;
      const now = this.ctx.currentTime;
      const notes = chords[step % chords.length];
      step += 1;

      if (signal === 'music') {
        // Gentle kick pulse for sub/bass band testing
        const kick = this.ctx.createOscillator();
        const kickGain = this.ctx.createGain();
        kick.type = 'sine';
        kick.frequency.setValueAtTime(118, now);
        kick.frequency.exponentialRampToValueAtTime(42, now + 0.16);
        kickGain.gain.setValueAtTime(0.45, now);
        kickGain.gain.exponentialRampToValueAtTime(0.001, now + 0.34);
        kick.connect(kickGain);
        kickGain.connect(target);
        kick.start(now);
        kick.stop(now + 0.36);
      }

      notes.forEach((freq, idx) => {
        if (!this.ctx) return;
        const osc = this.ctx.createOscillator();
        const env = this.ctx.createGain();
        const filter = this.ctx.createBiquadFilter();
        osc.type = signal === 'voice' ? 'sawtooth' : idx === 0 ? 'triangle' : 'sine';
        osc.frequency.setValueAtTime(freq, now);

        filter.type = signal === 'voice' ? 'bandpass' : 'lowpass';
        filter.frequency.setValueAtTime(signal === 'voice' ? freq * 1.4 : 2600 + idx * 450, now);
        filter.Q.value = signal === 'voice' ? 2.4 : 0.8;

        const dur = signal === 'ambient' ? 1.85 : signal === 'voice' ? 0.55 : 0.95;
        const peak = signal === 'voice' ? 0.08 : 0.13 / (idx * 0.35 + 1);
        env.gain.setValueAtTime(0.0001, now);
        env.gain.linearRampToValueAtTime(peak, now + (signal === 'ambient' ? 0.45 : 0.06));
        env.gain.exponentialRampToValueAtTime(0.0001, now + dur);

        osc.connect(filter);
        filter.connect(env);
        env.connect(target);
        osc.start(now);
        osc.stop(now + dur + 0.05);
      });
    };

    triggerChord();
    const intervalMs = signal === 'ambient' ? 1600 : signal === 'voice' ? 680 : 1050;
    this.sourceTimer = window.setInterval(triggerChord, intervalMs);
  }

  public syncParams(
    app: AudioAppChannel,
    systemVolumePercent: number,
    systemMuted: boolean,
    globalBalance = 0,
  ): void {
    if (!this.ctx || !this.hpfNode || !this.preampNode || !this.compressorNode || !this.pannerNode || !this.appGainNode || !this.limiterNode || !this.masterGain || !this.masterBalanceNode) {
      return;
    }
    const now = this.ctx.currentTime;
    const smooth = 0.03;

    this.hpfNode.frequency.setTargetAtTime(
      app.effects.eqEnabled ? Math.max(20, app.effects.highPassHz) : 20,
      now,
      smooth,
    );
    this.preampNode.gain.setTargetAtTime(
      app.effects.eqEnabled ? dbToGain(app.preampDb) : 1,
      now,
      smooth,
    );

    this.eqNodes.forEach((node, idx) => {
      node.gain.setTargetAtTime(app.effects.eqEnabled ? app.bands[idx] : 0, now, smooth);
    });

    if (app.effects.magicBoost) {
      this.compressorNode.threshold.setTargetAtTime(-26, now, smooth);
      this.compressorNode.ratio.setTargetAtTime(4.2, now, smooth);
    } else {
      this.compressorNode.threshold.setTargetAtTime(-2, now, smooth);
      this.compressorNode.ratio.setTargetAtTime(1, now, smooth);
    }

    this.pannerNode.pan.setTargetAtTime(app.effects.stereoPan, now, smooth);

    const appLinear = volumePercentToGain(app.volume, app.muted);
    this.appGainNode.gain.setTargetAtTime(appLinear, now, smooth);

    this.limiterNode.ratio.setTargetAtTime(app.effects.softLimiter ? 20 : 1, now, smooth);

    const masterLinear = volumePercentToGain(systemVolumePercent, systemMuted);
    this.masterGain.gain.setTargetAtTime(masterLinear, now, smooth);
    this.masterBalanceNode.pan.setTargetAtTime(Math.max(-1, Math.min(1, globalBalance)), now, smooth);
  }

  public getSpectrumBars(barCount = 24): number[] {
    if (!this.analyser || !this.activeAppId) return new Array(barCount).fill(0);
    this.analyser.getByteFrequencyData(this.frequencyData);
    const out: number[] = [];
    const maxBin = this.frequencyData.length;
    for (let i = 0; i < barCount; i++) {
      // Log-spaced bin mapping for musical visual distribution
      const start = Math.floor(Math.pow(i / barCount, 1.8) * (maxBin - 1));
      const end = Math.max(start + 1, Math.floor(Math.pow((i + 1) / barCount, 1.8) * maxBin));
      let sum = 0;
      for (let b = start; b < Math.min(end, maxBin); b++) {
        sum += this.frequencyData[b];
      }
      out.push(sum / ((end - start) * 255));
    }
    return out;
  }

  public getLevelRms(): number {
    if (!this.analyser || !this.activeAppId) return 0;
    this.analyser.getByteFrequencyData(this.frequencyData);
    let sum = 0;
    for (let i = 0; i < this.frequencyData.length; i++) {
      sum += this.frequencyData[i];
    }
    return Math.min(1, (sum / (this.frequencyData.length * 255)) * 1.9);
  }
}

export const audioEngine = new WebAudioAuditionEngine();
