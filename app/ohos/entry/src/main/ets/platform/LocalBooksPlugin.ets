import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { HostError, fileName, readFile, selectDocuments } from './DocumentFiles';

const MAX_BYTES: number = 32 * 1024 * 1024;
const MAX_FILES: number = 500;
const SUFFIXES: string[] = ['.txt', '.epub', '.pdf', '.mobi', '.azw3'];

class PickedBook {
  uri: string; name: string;
  constructor(uri: string, name: string) { this.uri = uri; this.name = name; }
}

// Dart receives opaque tokens first and reads one book at a time, so a large
// batch never crosses the platform channel at once. Only files the user picked
// have a token.
export class LocalBooksPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private busy: boolean = false;
  private picked: Map<string, PickedBook> = new Map();
  private context: common.UIAbilityContext;
  constructor(context: common.UIAbilityContext) { this.context = context; }
  getUniqueClassName(): string { return 'FqLocalBooksPlugin'; }
  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'fqapp/local_books'); this.channel.setMethodCallHandler(this);
  }
  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null); this.channel = null; this.picked.clear();
  }
  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'releasePickedBooks') { this.picked.clear(); result.success(null); return; }
    if (call.method === 'readPickedBook') { this.reply(this.readPicked(call.argument('token') as string), result); return; }
    if (!['pickBookFile', 'pickBookFiles'].includes(call.method)) { result.notImplemented(); return; }
    if (this.busy) { result.error('PICKER_BUSY', '请先完成当前文件操作', null); return; }
    this.busy = true;
    this.reply(this.pick(call.method).finally(() => { this.busy = false; }), result);
  }
  private reply(task: Promise<Object | null>, result: MethodResult): void {
    task.then(value => result.success(value)).catch((error: Error) => {
      if (error instanceof HostError) { result.error(error.code, error.message, null); return; }
      result.error('BOOK_IMPORT_READ_FAILED', '读取书籍文件失败，请重新选择', null);
    });
  }
  private async pick(method: string): Promise<Object | null> {
    const uris = await selectDocuments(this.context, ['电子书|' + SUFFIXES.join(',')], method === 'pickBookFile' ? 1 : MAX_FILES);
    if (uris.length === 0) { return null; }
    if (method === 'pickBookFile') { return this.load(new PickedBook(uris[0], fileName(uris[0]))); }
    this.picked.clear();
    const books: Map<string, Object>[] = [];
    for (const uri of uris) { const name = fileName(uri); books.push(this.describe(uri, name, await this.size(uri))); }
    return books;
  }
  private describe(uri: string, name: string, size: number): Map<string, Object> {
    const token = util.generateRandomUUID(); this.picked.set(token, new PickedBook(uri, name));
    const item = new Map<string, Object>();
    item.set('token', token); item.set('name', name); item.set('relativePath', name); item.set('size', size); return item;
  }
  private async size(uri: string): Promise<number> {
    const file = await fs.open(uri, fs.OpenMode.READ_ONLY);
    try { return (await fs.stat(file.fd)).size; } finally { await fs.close(file); }
  }
  private async readPicked(token: string): Promise<Object | null> {
    const book = this.picked.get(token);
    if (!book) { throw new HostError('INVALID_TOKEN', '文件授权已过期，请重新选择'); }
    return this.load(book);
  }
  // Source bytes for TXT too: Dart owns encoding detection and asks when unsure.
  private async load(book: PickedBook): Promise<Map<string, Object>> {
    if (!SUFFIXES.some(suffix => book.name.toLowerCase().endsWith(suffix))) {
      throw new HostError('BOOK_FORMAT', '请选择 TXT、EPUB、PDF、MOBI 或 AZW3 文件');
    }
    const bytes = await readFile(book.uri, MAX_BYTES);
    const reply = new Map<string, Object>();
    reply.set('name', book.name); reply.set('byteLength', bytes.length); reply.set('bytes', bytes); return reply;
  }
}
