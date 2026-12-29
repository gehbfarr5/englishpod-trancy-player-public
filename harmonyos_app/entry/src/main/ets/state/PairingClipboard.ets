import { url } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

// The ArkWeb allowlist matches path prefixes. Check the full path as well.
export const PAIRING_PERMISSION =
  '{"javascriptProxyPermission":{"urlPermissionList":[{"scheme":"https","host":"app.englishpod.local","port":"","path":"/index.html"}]}}';
const PAGE = 'https://app.englishpod.local/index.html';
const CODE = /^[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{8}$/;
const DISPLAY_CODE = /^[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{4}-[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{4}$/;
// Never a numeric request ID. A display-only slot owns no paste session.
const DISPLAY_ONLY = 'display';
const REQUEST = /^[0-9]{1,20}$/;

export interface PasteBounds {
  id: string;
  left: number;
  top: number;
  width: number;
  height: number;
  dark: boolean;
}

export function isPlayerPage(value: string): boolean {
  return value === PAGE || value.startsWith(PAGE + '?') || value.startsWith(PAGE + '#');
}

// Mirror sync_models.dart. Only a canonical eight-character code may leave ArkTS.
function pairingCode(text: string): string {
  let raw = text.trim();
  if (raw.toLowerCase().startsWith('epsync://')) {
    const base = 'epsync://v1';
    if (raw.slice(0, base.length).toLowerCase() !== base || !raw.slice(base.length).startsWith('/pair?')) {
      return '';
    }
    const query = raw.slice(base.length + '/pair?'.length).split('#')[0];
    const codes = new url.URLParams(query).getAll('c');
    if (codes.length !== 1) return '';
    raw = codes[0].trim();
  }
  const code = raw.replace(/[- \t\r\n]/g, '');
  if (!/^[a-zA-Z0-9]{8}$/.test(code)) return '';
  const upper = code.toUpperCase();
  return CODE.test(upper) ? upper : '';
}

export class PairingClipboard {
  private readonly controller: webview.WebviewController;
  private readonly showBounds: (value: PasteBounds | null) => void;
  private opened: boolean = false;
  private sheetSession: number = 0;
  private pasteSession: number = 0;
  private pasteId: string = '';
  private reading: boolean = false;
  private writing: boolean = false;

  constructor(controller: webview.WebviewController, showBounds: (value: PasteBounds | null) => void) {
    this.controller = controller;
    this.showBounds = showBounds;
  }

  setSheetVisible(visible: boolean): void {
    this.opened = visible;
    if (!visible) {
      this.sheetSession++;
      this.writing = false;
      this.hidePaste();
    }
  }

  private hidePaste(): void {
    this.pasteSession++;
    this.reading = false;
    this.pasteId = '';
    this.showBounds(null);
  }

  // Synchronous proxy methods must capture the calling frame before any await.
  private isLocalPlayer(checkCaller: boolean): boolean {
    if (!this.opened) return false;
    try {
      if (checkCaller && !isPlayerPage(this.controller.getLastJavascriptProxyCallingFrameUrl())) return false;
      return isPlayerPage(this.controller.getUrl());
    } catch (_) {
      this.setSheetVisible(false);
      hilog.warn(0xE001, 'EpFlutterHost', 'Pairing clipboard could not verify the active Web view');
      return false;
    }
  }

  copyPairingCode(id: string, value: string): void {
    if (!this.isLocalPlayer(true) || typeof id !== 'string' || !REQUEST.test(id)) return;
    if (this.writing || typeof value !== 'string' || !DISPLAY_CODE.test(value)) {
      void this.reply(id, 'error', '');
      return;
    }
    this.writing = true;
    void this.writeCode(this.sheetSession, id, value);
  }

  private async writeCode(session: number, id: string, value: string): Promise<void> {
    let status = 'copied';
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, value);
      await pasteboard.getSystemPasteboard().setData(data);
    } catch (_) {
      status = 'error';
    }
    if (session !== this.sheetSession) return;
    this.writing = false;
    await this.reply(id, status, '');
  }

  setPasteBounds(id: string, left: number, top: number, width: number, height: number, dark: boolean,
    probe: boolean = false): boolean {
    if (!this.isLocalPlayer(true)) return false;
    if (typeof id !== 'string' || (id !== DISPLAY_ONLY && !REQUEST.test(id)) || typeof dark !== 'boolean' ||
      !Number.isFinite(left) || !Number.isFinite(top) || !Number.isFinite(width) || !Number.isFinite(height) ||
      left < 0 || top < 0 || width <= 0 || height <= 0 || left + width > 1 || top + height > 1) {
      this.hidePaste();
      return false;
    }
    if (probe) return true;
    const activeId = id === DISPLAY_ONLY ? '' : id;
    if (activeId !== this.pasteId) {
      this.pasteSession++;
      this.reading = false;
      this.pasteId = activeId;
    }
    this.showBounds({ id: activeId, left, top, width, height, dark });
    return true;
  }

  // Deliberately excluded from the JavaScript proxy. Only the visible system
  // security component can grant a read, and only for the current input view.
  async onNativePaste(id: string, result: PasteButtonOnClickResult): Promise<void> {
    if (!id || id !== this.pasteId || this.reading || !this.isLocalPlayer(false)) return;
    if (result !== PasteButtonOnClickResult.SUCCESS) {
      await this.reply(id, 'denied', '');
      return;
    }
    this.reading = true;
    const session = this.pasteSession;
    let status = 'empty';
    let code = '';
    try {
      // PasteButton grants temporary access on SUCCESS. Read once immediately
      // in its click handler, without a separate permission prompt or probe.
      const data = await pasteboard.getSystemPasteboard().getData();
      if (session !== this.pasteSession) return;
      const text = data.getPrimaryText();
      if (text && text.trim().length > 0) {
        code = pairingCode(text);
        status = code ? 'pasted' : 'invalid';
      }
    } catch (error) {
      status = (error as BusinessError).code === 201 ? 'denied' : 'error';
    }
    if (session !== this.pasteSession) return;
    this.reading = false;
    await this.reply(id, status, code);
  }

  private async reply(id: string, status: string, code: string): Promise<void> {
    if (!this.isLocalPlayer(false)) return;
    // Never route codes through the console or playback metadata bridge.
    const args = [id, status, code].map((item: string) => JSON.stringify(item)).join(',');
    try {
      await this.controller.runJavaScript(
        "if(location.origin==='https://app.englishpod.local' && location.pathname==='/index.html' && " +
        "typeof window.__epClipboardResult==='function') { window.__epClipboardResult(" + args + "); }"
      );
    } catch (_) {
      hilog.warn(0xE001, 'EpFlutterHost', 'Pairing clipboard callback could not be delivered');
    }
  }
}
