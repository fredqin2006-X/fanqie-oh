import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';

/** An error whose message is safe to show to the user unchanged. */
export class HostError extends Error {
  code: string;
  constructor(code: string, message: string) { super(message); this.code = code; }
}

export function fileName(uri: string): string { return decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1)); }

/** Suffix filters look like `说明|.txt,.epub`; an empty list shows every file. */
export async function selectDocuments(context: common.UIAbilityContext, filters: string[], limit: number = 1): Promise<string[]> {
  const options = new picker.DocumentSelectOptions(); options.maxSelectNumber = limit;
  if (filters.length > 0) { options.fileSuffixFilters = filters; }
  return new picker.DocumentViewPicker(context).select(options);
}

/** Returns null when the user cancels or this device has no folder picker. */
export async function selectFolder(context: common.UIAbilityContext): Promise<string | null> {
  if (!canIUse('SystemCapability.FileManagement.UserFileService.FolderSelection')) {
    throw new HostError('FOLDER_UNSUPPORTED', '当前设备不支持选择文件夹');
  }
  const uris = await new picker.DocumentViewPicker(context).select({ maxSelectNumber: 1, selectMode: picker.DocumentSelectMode.FOLDER });
  return uris.length > 0 ? uris[0] : null;
}

export async function readFile(uri: string, limit: number): Promise<Uint8Array> {
  const file = await fs.open(uri, fs.OpenMode.READ_ONLY);
  try {
    const size = (await fs.stat(file.fd)).size;
    if (size < 1) { throw new HostError('FILE_EMPTY', '所选文件为空'); }
    if (size > limit) { throw new HostError('FILE_SIZE', `文件超过 ${Math.floor(limit / 1024 / 1024)} MB 上限`); }
    const bytes = new Uint8Array(size); let offset = 0;
    while (offset < size) {
      const part = new ArrayBuffer(Math.min(65536, size - offset));
      const count = await fs.read(file.fd, part, { length: part.byteLength });
      if (count <= 0) { throw new Error('SHORT_READ'); } bytes.set(new Uint8Array(part, 0, count), offset); offset += count;
    }
    return bytes;
  } finally { await fs.close(file); }
}

export async function writeFile(uri: string, bytes: Uint8Array): Promise<void> {
  const file = await fs.open(uri, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
  try {
    let offset = 0;
    while (offset < bytes.length) {
      const part = bytes.slice(offset, Math.min(offset + 65536, bytes.length));
      const count = await fs.write(file.fd, part.buffer, { length: part.length });
      if (count <= 0) { throw new Error('SHORT_WRITE'); } offset += count;
    }
    await fs.fsync(file.fd);
  } finally { await fs.close(file); }
}
