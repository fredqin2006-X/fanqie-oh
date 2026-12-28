import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { HostError, fileName, readFile, selectDocuments, selectFolder } from './DocumentFiles';

const MAX_BYTES: number = 32 * 1024 * 1024;
const MAX_FILES: number = 500;
const MAX_DEPTH: number = 10;
const SUFFIXES: string[] = ['.txt', '.epub', '.pdf', '.mobi', '.azw3'];

class PickedBook {
  uri: string; name: string;
  constructor(uri: string, name: string) { this.uri = uri; this.name = name; }
}
class FolderTask {
  path: string; prefix: string; depth: number;
  constructor(path: string, prefix: string, depth: number) { this.path = path; this.prefix = prefix; this.depth = depth; }
}

// Dart receives opaque tokens first and reads one book at a time, so a large
// batch never crosses the platform channel at once. Only files the user picked
// (directly or through a picked folder) have a token.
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
    if (!['pickBookFile', 'pickBookFiles', 'pickBookFolder'].includes(call.method)) { result.notImplemented(); return; }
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
    if (method === 'pickBookFolder') { return this.pickFolder(); }
    const uris = await selectDocuments(this.context, ['电子书|' + SUFFIXES.join(',')], method === 'pickBookFile' ? 1 : MAX_FILES);
    if (uris.length === 0) { return null; }
    if (method === 'pickBookFile') { return this.load(new PickedBook(uris[0], fileName(uris[0]))); }
    this.picked.clear();
    const books: Map<string, Object>[] = [];
    for (const uri of uris) { const name = fileName(uri); books.push(this.describe(uri, name, name, await this.size(uri))); }
    return books;
  }
  private async pickFolder(): Promise<Object | null> {
    const uri = await selectFolder(this.context); if (!uri) { return null; }
    this.picked.clear();
    const queue: FolderTask[] = [new FolderTask(new fileUri.FileUri(uri).path, '', 0)];
    const books: Map<string, Object>[] = []; let truncated = false;
    while (queue.length > 0 && !truncated) {
      const task = queue.shift() as FolderTask;
      for (const name of (await fs.listFile(task.path)).sort()) {
        if (name.startsWith('.')) { continue; }
        const path = task.path + '/' + name; const relative = task.prefix + name;
        const stat = await fs.lstat(path);
        if (stat.isDirectory()) {
          if (task.depth < MAX_DEPTH) { queue.push(new FolderTask(path, relative + '/', task.depth + 1)); }
          continue;
        }
        if (!stat.isFile() || !SUFFIXES.some(suffix => name.toLowerCase().endsWith(suffix))) { continue; }
        if (books.length >= MAX_FILES) { truncated = true; break; }
        books.push(this.describe(path, name, relative, stat.size));
      }
    }
    const reply = new Map<string, Object>();
    reply.set('folderName', fileName(uri)); reply.set('truncated', truncated); reply.set('files', books); return reply;
  }
  private describe(uri: string, name: string, relative: string, size: number): Map<string, Object> {
    const token = util.generateRandomUUID(); this.picked.set(token, new PickedBook(uri, name));
    const item = new Map<string, Object>();
    item.set('token', token); item.set('name', name); item.set('relativePath', relative); item.set('size', size); return item;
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
