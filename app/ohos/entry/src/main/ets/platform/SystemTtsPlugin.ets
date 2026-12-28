import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult,
  EventChannel, StreamHandler, EventSink } from '@ohos/flutter_ohos';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { PcmSpeechPlayback } from './PcmSpeechPlayback';

const DEFAULT_PERSON: number = 13;
const ENGINE: string = 'harmony.system.zhCN';

export class SystemTtsPlugin implements FlutterPlugin, MethodCallHandler, StreamHandler {
  private channel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private sink: EventSink | null = null;
  private engine: textToSpeech.TextToSpeechEngine | null = null;
  private previewEngine: textToSpeech.TextToSpeechEngine | null = null;
  private rate: number = 1;
  private pitch: number = 1;
  private person: number = DEFAULT_PERSON;
  private serial: number = 0;
  private current: string = '';
  private requests: Map<string, string> = new Map();
  private queue: Promise<void> = Promise.resolve();
  private generation: number = 0;
  private pcms: Map<string, PcmSpeechPlayback> = new Map();
  private pcmOrder: string[] = [];
  private pcmReady: Set<string> = new Set();
  private playbackQueue: Promise<void> = Promise.resolve();
  private attached: boolean = true;
  getUniqueClassName(): string { return 'FqSystemTtsPlugin'; }
  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.attached = true;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'fqapp/system_tts'); this.channel.setMethodCallHandler(this);
    this.eventChannel = new EventChannel(binding.getBinaryMessenger(), 'fqapp/system_tts_events'); this.eventChannel.setStreamHandler(this);
  }
  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.attached = false;
    this.channel?.setMethodCallHandler(null); this.eventChannel?.setStreamHandler(null); this.sink = null; this.close().catch(() => {});
    this.previewEngine?.shutdown(); this.previewEngine = null;
  }
  onListen(_args: Object, events: EventSink): void { this.sink = events; }
  onCancel(_args: Object): void { this.sink = null; }
  onMethodCall(call: MethodCall, result: MethodResult): void {
    this.queue = this.queue.then(async () => {
      try {
        if (!this.attached) { throw new Error('DETACHED'); }
        switch (call.method) {
          case 'engines': {
            // Only advertise an engine after the system confirms Chinese voice availability.
            const voices = await this.chineseVoices();
            const engines: Map<string, Object>[] = [];
            if (voices.length > 0) { const item = new Map<string, Object>(); item.set('package', ENGINE); item.set('label', '鸿蒙系统中文朗读'); engines.push(item); }
            const reply = new Map<string, Object>(); reply.set('engines', engines);
            if (engines.length > 0) { reply.set('defaultEngine', ENGINE); } result.success(reply); break;
          }
          case 'voices': {
            const voices: Map<string, Object>[] = [];
            for (const voice of (await this.chineseVoices()).filter(item => !item.status || item.status === 'INSTALLED')) {
              const item = new Map<string, Object>(); item.set('name', String(voice.person)); item.set('locale', 'zh-CN');
              item.set('label', voice.description || `音色 ${voice.person}`); voices.push(item);
            }
            result.success(voices); break;
          }
          case 'setRate': this.rate = this.bounded(call.argument('rate') as number, 0.5, 3); result.success(null); break;
          case 'setPitch': this.pitch = this.bounded(call.argument('pitch') as number, 0.5, 2); result.success(null); break;
          case 'setVoice': {
            const person = this.voicePerson(call.argument('voice') as string | null);
            // The voice belongs to the engine instance, so a change needs a new one.
            if (this.engine && person !== this.person) { await this.close(); await this.open(person); }
            this.person = person; result.success(null); break;
          }
          case 'preview': await this.preview(call); result.success(null); break;
          case 'initialize': {
            const selected = call.argument('engine') as string | null;
            if (selected !== null && selected !== undefined && selected !== '' && selected !== ENGINE) { throw new Error('ENGINE'); }
            this.rate = this.bounded(call.argument('rate') as number, 0.5, 3);
            this.pitch = this.bounded((call.argument('pitch') as number | null) ?? 1, 0.5, 2);
            const person = this.voicePerson(call.argument('voice') as string | null);
            await this.close(); await this.open(person); result.success(300); break;
          }
          case 'speak': {
            const text = call.argument('text') as string; const id = call.argument('id') as string;
            if (!this.engine || typeof text !== 'string' || text.length < 1 || text.length > 300 || typeof id !== 'string' || id.length > 128) { throw new Error('SPEAK'); }
            const queued = call.argument('queue') === true;
            if (!queued) { this.requests.clear(); this.current = ''; await this.stopPcm(); this.engine.stop(); }
            if (this.requests.size >= 8) { throw new Error('QUEUE_FULL'); }
            const request = 'fqSpeak' + Date.now() + (++this.serial); this.requests.set(request, id);
            if (this.rate > 2) {
              this.pcms.set(request, new PcmSpeechPlayback(this.rate, (type: string): void => this.emit(request, type)));
              this.pcmOrder.push(request);
            }
            this.engine.speak(text, { requestId: request, extraParams: { speed: this.rate > 2 ? 1 : this.rate,
              volume: 1, pitch: this.pitch, languageContext: 'zh-CN', audioType: 'pcm',
              playType: this.rate > 2 ? 0 : 1, soundChannel: 3, queueMode: queued ? 1 : 0 } }); result.success(null); break;
          }
          case 'pause':
          case 'stop': this.requests.clear(); this.current = ''; this.engine?.stop(); await this.stopPcm(); result.success(null); break;
          case 'shutdown': await this.close(); result.success(null); break;
          case 'settings': result.error('TTS_SETTINGS_UNAVAILABLE', '鸿蒙系统音色由系统管理，请在系统设置中调整', null); break;
          default: result.notImplemented();
        }
      } catch (_) {
        if (call.method === 'speak') { this.requests.clear(); this.current = ''; this.engine?.stop(); await this.stopPcm(); }
        result.error('SYSTEM_TTS_UNAVAILABLE', '系统中文朗读不可用，请检查系统音色是否已安装', null);
      }
    });
  }
  private bounded(value: number, low: number, high: number): number {
    if (!Number.isFinite(value) || value < low || value > high) { throw new Error('RANGE'); } return value;
  }
  private voicePerson(voice: string | null | undefined): number {
    const person = Number(voice); return voice && Number.isInteger(person) && person >= 0 ? person : DEFAULT_PERSON;
  }
  private async chineseVoices(): Promise<textToSpeech.VoiceInfo[]> {
    const voices = await textToSpeech.listVoices({ requestId: 'fqVoices' + (++this.serial), online: 1 });
    return voices.filter(item => /^zh[-_]CN$/.test(item.language));
  }
  private async create(person: number, name: string): Promise<textToSpeech.TextToSpeechEngine> {
    const build = (value: number): Promise<textToSpeech.TextToSpeechEngine> => textToSpeech.createEngine({ language: 'zh-CN', person: value, online: 1,
      extraParams: { name: name, isBackStage: true } });
    try { return await build(person); }
    catch (error) {
      // A voice removed in system settings must not silence the whole reader.
      if (person === DEFAULT_PERSON) { throw error as Error; } return build(DEFAULT_PERSON);
    }
  }
  private async open(person: number): Promise<void> {
    if (!this.attached) { throw new Error('DETACHED'); }
    const generation = this.generation;
    const engine = await this.create(person, '番茄OH');
    if (generation !== this.generation) { engine.shutdown(); throw new Error('CANCELLED'); }
    this.person = person; this.engine = engine;
    engine.setListener({
      onStart: (id: string, response: textToSpeech.StartResponse) => {
        if (!this.requests.has(id)) { return; }
        const pcm = this.pcms.get(id);
        if (pcm) { pcm.start(response); } else { this.emit(id, 'start'); }
      },
      onComplete: (id: string, response: textToSpeech.CompleteResponse) => {
        // type=0 only finishes synthesis. Advancing Dart's queue here
        // stops audio that is still playing and truncates each chunk.
        if (!this.requests.has(id)) { return; }
        if (this.pcms.has(id)) {
          if (response.type === 0) { this.pcmReady.add(id); this.drainPcm(); }
        } else if (response.type === 1) { this.emit(id, 'done'); }
      },
      onStop: (id: string, _response: textToSpeech.StopResponse) => this.emit(id, 'interrupted'),
      onError: (id: string, _code: number, _message: string) => this.emit(id, 'error'),
      onData: (id: string, data: ArrayBuffer, response: textToSpeech.SynthesisResponse) => {
        if (this.requests.has(id)) { this.pcms.get(id)?.append(data, response); }
      }
    });
  }
  // A separate engine keeps an active narration session untouched.
  private async preview(call: MethodCall): Promise<void> {
    const text = call.argument('text') as string;
    if (typeof text !== 'string' || text.length < 1 || text.length > 300) { throw new Error('PREVIEW'); }
    const speed = Math.min(2, this.bounded(call.argument('rate') as number, 0.5, 3));
    const pitch = this.bounded((call.argument('pitch') as number | null) ?? 1, 0.5, 2);
    this.previewEngine?.shutdown(); this.previewEngine = null;
    const engine = await this.create(this.voicePerson(call.argument('voice') as string | null), '番茄OH试听');
    this.previewEngine = engine;
    const release = (): void => { if (this.previewEngine === engine) { this.previewEngine = null; engine.shutdown(); } };
    engine.setListener({
      onStart: (_id: string, _response: textToSpeech.StartResponse) => {},
      onComplete: (_id: string, response: textToSpeech.CompleteResponse) => { if (response.type === 1) { release(); } },
      onStop: (_id: string, _response: textToSpeech.StopResponse) => release(),
      onError: (_id: string, _code: number, _message: string) => release()
    });
    engine.speak(text, { requestId: 'fqPreview' + Date.now(), extraParams: { speed: speed, volume: 1, pitch: pitch,
      languageContext: 'zh-CN', audioType: 'pcm', playType: 1, soundChannel: 3, queueMode: 0 } });
  }
  private emit(request: string, type: string): void {
    const id = this.requests.get(request); if (!id) { return; }
    if (type === 'start') { this.current = request; }
    const event = new Map<string, Object>(); event.set('id', id); event.set('type', type); this.sink?.success(event);
    if (type !== 'start') {
      this.requests.delete(request);
      if (this.current === request) { this.current = ''; }
      if (type !== 'done') { this.pcms.get(request)?.stop().catch(() => {}); }
    }
  }
  private close(): Promise<void> {
    ++this.generation; this.requests.clear(); this.current = '';
    const stopped = this.stopPcm();
    this.engine?.shutdown(); this.engine = null;
    return stopped;
  }
  private drainPcm(): void {
    this.playbackQueue = this.playbackQueue.then(async () => {
      while (this.pcmOrder.length > 0) {
        const request = this.pcmOrder[0];
        if (!this.pcmReady.has(request)) { return; }
        this.pcmOrder.shift(); this.pcmReady.delete(request);
        const pcm = this.pcms.get(request);
        if (pcm && this.requests.has(request)) { await pcm.finish(); }
        this.pcms.delete(request);
      }
    }).catch(() => {});
  }
  private async stopPcm(): Promise<void> {
    const retired = Array.from(this.pcms.values());
    this.pcms.clear(); this.pcmOrder = []; this.pcmReady.clear();
    await Promise.all(retired.map(pcm => pcm.stop()));
  }
}
