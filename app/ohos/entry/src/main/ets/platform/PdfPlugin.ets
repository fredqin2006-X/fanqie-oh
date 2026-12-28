import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { taskpool } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { pdfService } from '@kit.PDFKit';

interface PdfReply { error: string; count: number; width: number; height: number; bytes: ArrayBuffer | null; }

// Each call opens the document itself, off the UI thread: a PdfDocument cannot
// be shared between threads and imported books are at most 32 MB.
@Concurrent
async function renderPdf(path: string, index: number, targetWidth: number): Promise<PdfReply> {
  const reply: PdfReply = { error: '', count: 0, width: 0, height: 0, bytes: null };
  const document = new pdfService.PdfDocument();
  const state = document.loadDocument(path);
  if (state !== pdfService.ParseResult.PARSE_SUCCESS) {
    reply.error = state === pdfService.ParseResult.PARSE_ERROR_PASSWORD ? 'PDF_ENCRYPTED' : 'PDF_INVALID'; return reply;
  }
  try {
    reply.count = document.getPageCount();
    if (index < 0) { return reply; }
    if (index >= reply.count) { reply.error = 'PDF_PAGE'; return reply; }
    const page = document.getPage(index);
    const ratio = page.getHeight() / page.getWidth();
    reply.width = Math.max(1, Math.round(Math.min(targetWidth, 4096, 4096 / ratio)));
    reply.height = Math.max(1, Math.round(reply.width * ratio));
    const matrix = new pdfService.PdfMatrix();
    matrix.x = 0; matrix.y = 0; matrix.width = page.getWidth(); matrix.height = page.getHeight(); matrix.rotate = 0;
    const pixels = page.getAreaPixelMap(matrix, reply.width, reply.height, false, true);
    const packer = image.createImagePacker();
    try { reply.bytes = await packer.packToData(pixels, { format: 'image/jpeg', quality: 95 }); }
    finally { await packer.release(); await pixels.release(); }
    return reply;
  } finally { document.releaseDocument(); }
}

export class PdfPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  getUniqueClassName(): string { return 'FqPdfPlugin'; }
  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'fqapp/pdf_renderer'); this.channel.setMethodCallHandler(this);
  }
  onDetachedFromEngine(_binding: FlutterPluginBinding): void { this.channel?.setMethodCallHandler(null); this.channel = null; }
  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'closePdf') { result.success(null); return; }
    const render = call.method === 'renderPage';
    if (!render && call.method !== 'inspectPdf') { result.notImplemented(); return; }
    if (!canIUse('SystemCapability.OfficeService.PDFService.Core')) { result.error('PDF_UNSUPPORTED_PLATFORM', '当前设备不支持 PDF 阅读', null); return; }
    const path = call.argument('path') as string; const index = render ? call.argument('pageIndex') as number : -1;
    const width = render ? call.argument('targetWidth') as number : 1;
    if (typeof path !== 'string' || !Number.isInteger(index) || !Number.isInteger(width) || width < 1 || (render && index < 0)) {
      result.error('PDF_INVALID', 'PDF 请求无效', null); return;
    }
    taskpool.execute(renderPdf, path, index, width).then((value: Object) => {
      const reply = value as PdfReply;
      if (reply.error) {
        result.error(reply.error, reply.error === 'PDF_ENCRYPTED' ? '此 PDF 已加密，暂不支持阅读' : 'PDF 文件损坏或格式不受支持', null); return;
      }
      const data = new Map<string, Object>(); data.set('pageCount', reply.count);
      if (render) { data.set('width', reply.width); data.set('height', reply.height); data.set('bytes', new Uint8Array(reply.bytes as ArrayBuffer)); }
      result.success(data);
    }).catch(() => { result.error('PDF_RENDER_FAILED', 'PDF 页面渲染失败，请重试', null); });
  }
}
