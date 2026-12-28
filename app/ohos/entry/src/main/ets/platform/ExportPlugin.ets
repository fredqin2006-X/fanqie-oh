import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common, wantConstant } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { util } from '@kit.ArkTS';
import { HostError, fileName, selectFolder, writeFile } from './DocumentFiles';

const METHODS: string[] = ['saveText', 'saveBytes', 'saveImage', 'saveMediaFile', 'openFile',
  'getDefaultExportDirectory', 'pickExportDirectory', 'releaseExportDirectory'];

// Exports go to Download/<bundle name>, which the system authorizes through the
// picker's DOWNLOAD mode without any storage permission. A folder chosen by the
// user is only authorized for this process, so Dart does not remember it.
export class ExportPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private queue: Promise<void> = Promise.resolve();
  private downloads: string = '';
  private context: common.UIAbilityContext;
  constructor(context: common.UIAbilityContext) { this.context = context; }
  getUniqueClassName(): string { return 'FqExportPlugin'; }
  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'fqapp/downloads'); this.channel.setMethodCallHandler(this);
  }
  onDetachedFromEngine(_binding: FlutterPluginBinding): void { this.channel?.setMethodCallHandler(null); this.channel = null; }
  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (!METHODS.includes(call.method)) { result.notImplemented(); return; }
    // One at a time: name reservation and the authorization prompt must not race.
    this.queue = this.queue.then(async () => {
      try { result.success(await this.handle(call)); }
      catch (error) {
        if (error instanceof HostError) { result.error(error.code, error.message, null); return; }
        const code = (error as BusinessError).code;
        result.error('write_failed', code === 13900025 ? '存储空间不足' : '写入失败，请检查存储空间后重试', null);
      }
    });
  }
  private async handle(call: MethodCall): Promise<Object | null> {
    switch (call.method) {
      case 'saveText': {
        const text = call.argument('text') as string;
        if (typeof text !== 'string') { throw new HostError('invalid_arguments', '导出内容无效'); }
        return this.saveBytes(call, new util.TextEncoder().encodeInto(text));
      }
      case 'saveBytes': return this.saveBytes(call, call.argument('bytes') as Uint8Array);
      case 'saveImage': return this.saveImage(call);
      case 'saveMediaFile': return this.saveMedia(call);
      case 'openFile': return this.open(call);
      case 'getDefaultExportDirectory': return this.label('');
      case 'pickExportDirectory': {
        const uri = await selectFolder(this.context); if (!uri) { return null; }
        const reply = new Map<string, Object>(); reply.set('uri', uri); reply.set('displayPath', fileName(uri)); return reply;
      }
    }
    return null;
  }
  private label(name: string): string { return `Download/${this.context.abilityInfo.bundleName}${name ? '/' + name : ''}`; }
  private async directory(custom: string | null | undefined): Promise<string> {
    if (custom) {
      const path = new fileUri.FileUri(custom).path;
      if (!fs.accessSync(path)) { throw new HostError('directory_unavailable', '导出文件夹的授权已失效，请重新选择'); }
      return path;
    }
    if (this.downloads && fs.accessSync(this.downloads)) { return this.downloads; }
    const options = new picker.DocumentSaveOptions(); options.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const uris = await new picker.DocumentViewPicker(this.context).save(options);
    if (uris.length === 0) { throw new HostError('cancelled', '已取消导出'); }
    this.downloads = new fileUri.FileUri(uris[0]).path;
    return this.downloads;
  }
  private checkedName(name: string): string {
    if (typeof name !== 'string' || !name || name.length > 240 || name.startsWith('.') || /[\\/\u0000-\u001f]/.test(name)) {
      throw new HostError('invalid_arguments', '导出文件名无效');
    }
    return name;
  }
  private freePath(dir: string, name: string): string {
    const dot = name.lastIndexOf('.'); const stem = dot > 0 ? name.substring(0, dot) : name; const suffix = dot > 0 ? name.substring(dot) : '';
    let path = dir + '/' + name;
    for (let n = 2; fs.accessSync(path); n++) { path = `${dir}/${stem} (${n})${suffix}`; }
    return path;
  }
  private saved(path: string, custom: boolean, folder: string): Map<string, Object> {
    const name = path.substring(path.lastIndexOf('/') + 1); const reply = new Map<string, Object>();
    const shown = folder ? folder + '/' + name : name;
    reply.set('path', custom ? shown : this.label(shown));
    reply.set('uri', fileUri.getUriFromPath(path)); reply.set('public', true); return reply;
  }
  private async saveBytes(call: MethodCall, bytes: Uint8Array): Promise<Map<string, Object>> {
    if (!(bytes instanceof Uint8Array) || bytes.length < 1) { throw new HostError('invalid_arguments', '导出内容为空'); }
    const name = this.checkedName(call.argument('fileName') as string);
    const custom = call.argument('directoryUri') as string | null;
    const path = this.freePath(await this.directory(custom), name);
    try { await writeFile(path, bytes); } catch (error) { this.discard(path); throw error as Error; }
    return this.saved(path, !!custom, '');
  }
  private async saveMedia(call: MethodCall): Promise<Map<string, Object>> {
    const source = call.argument('sourcePath') as string; const size = call.argument('size') as number;
    const name = this.checkedName(call.argument('fileName') as string);
    const custom = call.argument('directoryUri') as string | null; const folder = call.argument('folder') as string | null;
    if (typeof source !== 'string' || !fs.accessSync(source)) { throw new HostError('invalid_arguments', '缓存文件不存在'); }
    let dir = await this.directory(custom);
    if (folder) { dir += '/' + this.checkedName(folder); if (!fs.accessSync(dir)) { fs.mkdirSync(dir); } }
    const path = this.freePath(dir, name);
    try {
      await fs.copyFile(source, path);
      if ((await fs.stat(path)).size !== size) { throw new HostError('source_changed', '缓存文件已变更'); }
    } catch (error) { this.discard(path); throw error as Error; }
    return this.saved(path, !!custom, folder ?? '');
  }
  private discard(path: string): void { try { if (fs.accessSync(path)) { fs.unlinkSync(path); } } catch (_) { /* best effort */ } }
  // The system dialog grants write access to exactly one new gallery asset.
  private async saveImage(call: MethodCall): Promise<Map<string, Object>> {
    const name = this.checkedName(call.argument('fileName') as string); const bytes = call.argument('bytes') as Uint8Array;
    if (!(bytes instanceof Uint8Array) || bytes.length < 1) { throw new HostError('invalid_arguments', '图片内容为空'); }
    const dot = name.lastIndexOf('.'); const extension = name.substring(dot + 1).toLowerCase();
    if (!['jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'bmp'].includes(extension)) { return this.saveBytes(call, bytes); }
    const temporary = `${this.context.cacheDir}/${util.generateRandomUUID()}.${extension}`;
    try {
      await writeFile(temporary, bytes);
      const config: photoAccessHelper.PhotoCreationConfig = { title: name.substring(0, dot), fileNameExtension: extension, photoType: photoAccessHelper.PhotoType.IMAGE };
      const uris = await photoAccessHelper.getPhotoAccessHelper(this.context)
        .showAssetsCreationDialog([fileUri.getUriFromPath(temporary)], [config]);
      if (uris.length === 0) { throw new HostError('cancelled', '已取消保存'); }
      if (!uris[0].startsWith('file://')) { throw new HostError('write_failed', '系统相册未能保存此图片'); }
      const target = await fs.open(uris[0], fs.OpenMode.WRITE_ONLY);
      try { await fs.copyFile(temporary, target.fd); } finally { await fs.close(target); }
      const reply = new Map<string, Object>(); reply.set('path', '系统相册'); reply.set('uri', uris[0]); reply.set('public', true); return reply;
    } finally { this.discard(temporary); }
  }
  private async open(call: MethodCall): Promise<null> {
    const uri = call.argument('uri') as string | null;
    if (!uri) { throw new HostError('no_uri', '请在文件管理中打开此文件'); }
    try {
      await this.context.startAbility({ action: 'ohos.want.action.viewData', uri: uri, type: call.argument('mimeType') as string,
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION });
    } catch (_) { throw new HostError('no_app', '系统未安装可打开此类型文件的应用'); }
    return null;
  }
}
