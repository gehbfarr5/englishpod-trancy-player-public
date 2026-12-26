import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import deviceInfo from '@ohos.deviceInfo';
import { AvSessionController, BackgroundAudioKeeper } from '@englishpod/ep_audio';
import { HapticEngine } from '@englishpod/ep_design';
import { isPlayerPage, PairingClipboard, PasteBounds } from './PairingClipboard';

const LOG_DOMAIN = 0xE001;
const LOG_TAG = 'EpFlutterHost';
const LOCAL_ORIGIN = 'https://app.englishpod.local/';

interface BridgePayload {
  action?: string;
  scanId?: string;
  screen?: string;
  ready?: boolean;
  bootError?: string;
  isDark?: boolean;
  themePref?: string;
  isPlaying?: boolean;
  tab?: string;
  track?: string;
  lesson?: string;
  filter?: string;
  title?: string;
  subtitle?: string;
  sentence?: string;
  pos?: number;
  dur?: number;
  speed?: number;
}

interface AudioTickPayload {
  src?: string;
  time?: number;
  dur?: number;
  rate?: number;
  paused?: boolean;
}

interface ScanErrShape {
  code?: number;
}

@ObservedV2
export class PlayerStore {
  private static instance: PlayerStore;

  static getInstance(): PlayerStore {
    if (!PlayerStore.instance) {
      PlayerStore.instance = new PlayerStore();
    }
    return PlayerStore.instance;
  }

  @Trace isDark: boolean = true;
  @Trace activeScreen: string = 'library';
  @Trace syncModalVisible: boolean = false;
  @Trace isPlaying: boolean = false;
  @Trace topSafeInsetVp: number = 38;
  @Trace bottomSafeInsetVp: number = 18;
  @Trace insetsReady: boolean = false;
  @Trace flutterReady: boolean = false;
  @Trace splashDismissed: boolean = false;
  @Trace launchError: string = '';

  readonly webController: webview.WebviewController = new webview.WebviewController();
  @Trace pasteBounds: PasteBounds | null = null;
  readonly pairingClipboard: PairingClipboard = new PairingClipboard(this.webController,
    (bounds: PasteBounds | null) => {
      this.pasteBounds = bounds;
    });

  private abilityContext?: common.UIAbilityContext;
  private scanEpoch: number = 0;
  private mainWindow?: window.Window;
  private systemIsDark: boolean = true;
  private themePref: string = 'system';
  private hostPrefs?: preferences.Preferences;
  private bgKeeper: BackgroundAudioKeeper = new BackgroundAudioKeeper();
  private avSession: AvSessionController = new AvSessionController();
  private avSessionInitPromise?: Promise<void>;
  private avSessionDeferredTimer: number = -1;
  private lastAvMetaKey: string = '';
  private lastLessonId: string = '0001';
  private lastTrack: string = 'pb';
  private lastTitle: string = 'EnglishPod';
  private lastSubtitle: string = 'Elementary (Podcast)';
  private lastSentence: string = '';
  private lastDurationSec: number = 0;
  private lastSpeed: number = 1.0;
  private lastPosSec: number = 0;
  private testKeepScreenOn: boolean = false;
  private cachedAudioPath: string = '';
  private cachedAudioBuf?: ArrayBuffer;

  attachAbilityContext(context: common.UIAbilityContext): void {
    // The singleton can survive UIAbility recreation within the same process.
    this.flutterReady = false;
    this.splashDismissed = false;
    this.launchError = '';
    this.abilityContext = context;
    if (!this.hostPrefs) {
      try {
        this.hostPrefs = preferences.getPreferencesSync(context, { name: 'ep_host_prefs' });
        const savedPref = String(this.hostPrefs.getSync('theme_pref', 'system'));
        if (savedPref === 'dark' || savedPref === 'light' || savedPref === 'system') {
          this.themePref = savedPref;
        }
      } catch {
        // Fallback safely if preferences are unavailable
      }
      this.recomputeEffectiveTheme();
    }
    if (!this.avSessionInitPromise && this.avSessionDeferredTimer === -1) {
      // Defer AVSession creation until after the splash completes (with safety fallback)
      // so cold-start splash drawing never competes with media session IPC.
      this.avSessionDeferredTimer = setTimeout(() => {
        this.avSessionDeferredTimer = -1;
        this.ensureAvSessionInit();
      }, 4000);
    }
  }

  private ensureAvSessionInit(): Promise<void> | undefined {
    if (!this.avSessionInitPromise && this.abilityContext) {
      this.avSessionInitPromise = this.avSession.init(this.abilityContext, {
        onPlay: () => this.sendCommandToWeb('play'),
        onPause: () => this.sendCommandToWeb('pause'),
        onPlayNext: () => this.sendCommandToWeb('next'),
        onPlayPrevious: () => this.sendCommandToWeb('prev'),
        onSeek: (positionSec: number) => this.sendCommandToWeb(`seek:${positionSec.toFixed(2)}`)
      });
    }
    return this.avSessionInitPromise;
  }

  attachMainWindow(win: window.Window): void {
    this.mainWindow = win;
    this.updateSystemBarStyle();
    this.syncKeepScreenOn();
  }

  setTestKeepScreenOn(enable: boolean): void {
    this.testKeepScreenOn = enable;
    this.syncKeepScreenOn();
  }

  private recomputeEffectiveTheme(): void {
    const nextDark = this.themePref === 'dark'
      ? true
      : (this.themePref === 'light' ? false : this.systemIsDark);
    this.isDark = nextDark;
    this.updateSystemBarStyle();
  }

  updateSystemColorMode(systemIsDark: boolean): void {
    this.systemIsDark = systemIsDark;
    this.recomputeEffectiveTheme();
  }

  markSplashDismissed(): void {
    this.splashDismissed = true;
    if (this.avSessionDeferredTimer !== -1) {
      clearTimeout(this.avSessionDeferredTimer);
      this.avSessionDeferredTimer = -1;
    }
    this.ensureAvSessionInit();
  }

  updateSafeInsets(topVp: number, bottomVp: number): void {
    this.topSafeInsetVp = Math.max(24, Math.round(topVp));
    this.bottomSafeInsetVp = Math.max(12, Math.round(bottomVp));
    this.insetsReady = true;
    this.pushSafeInsetsToWeb();
  }

  pushSafeInsetsToWeb(): void {
    try {
      this.webController.runJavaScript(
        `window.__epUpdateSafeInsets && window.__epUpdateSafeInsets(${this.topSafeInsetVp}, ${this.bottomSafeInsetVp});`
      );
    } catch {
      // Ignore before WebView controller attaches
    }
  }

  buildInitialWebUrl(): string {
    // Only public product information crosses the ArkWeb bridge. Some
    // manufacturers leave the marketing name empty or supply a platform name.
    const market = deviceInfo.marketName.trim();
    const lower = market.toLowerCase();
    const usable = market.length > 0 && lower !== 'unknown' &&
      lower !== 'harmonyos' && lower !== 'harmonyos device';
    let name = usable ? market : '';
    if (!usable) {
      const modelNumber = deviceInfo.productModel.trim();
      if (modelNumber.length > 0 && modelNumber.toLowerCase() !== 'unknown') {
        const brand = deviceInfo.brand.trim();
        name = brand.length === 0 || brand.toLowerCase() === 'unknown' ||
          modelNumber.toLowerCase().startsWith(brand.toLowerCase())
          ? modelNumber : brand + ' ' + modelNumber;
      }
    }
    const model = encodeURIComponent(name);
    const qrBridge = canIUse('SystemCapability.Multimedia.Scan.ScanBarcode') ? 2 : 0;
    return `${LOCAL_ORIGIN}index.html?topInset=${this.topSafeInsetVp}&bottomInset=${this.bottomSafeInsetVp}&theme=${this.isDark ? 'dark' : 'light'}&epHost=harmonyos&epQrBridge=${qrBridge}&epDeviceName=${model}`;
  }

  private updateSystemBarStyle(): void {
    if (!this.mainWindow) {
      return;
    }
    try {
      this.mainWindow.setWindowBackgroundColor(this.isDark ? '#070709' : '#F2EDE2');
      const contentColor = this.isDark ? '#FFFFFF' : '#141413';
      void this.mainWindow.setWindowSystemBarProperties({
        statusBarContentColor: contentColor,
        navigationBarContentColor: contentColor
      });
    } catch {
      // Ignore on unsupported window states
    }
  }

  private syncKeepScreenOn(): void {
    if (!this.mainWindow) {
      return;
    }
    try {
      void this.mainWindow.setWindowKeepScreenOn(this.isPlaying || this.testKeepScreenOn);
    } catch {
      // Ignore on unsupported window states
    }
  }

  invalidateScan(): void {
    this.scanEpoch++;
  }

  reportLaunchError(reason: string, force: boolean = false): void {
    if (!force && this.flutterReady) {
      return;
    }
    const msg = reason.trim().length > 0 ? reason.trim() : 'Unable to load player.';
    this.launchError = msg;
    hilog.error(LOG_DOMAIN, LOG_TAG, '[EP_LAUNCH_ERROR]%{public}s', msg);
  }

  clearLaunchError(): void {
    this.launchError = '';
  }

  handleWebConsole(msg: string): void {
    // Flutter sends this only after a button action takes effect. Media state
    // updates also arrive for autoplay and OS controls and must stay silent.
    if (msg === '[EP_PLAYBACK_HAPTIC]tick') {
      try {
        if (isPlayerPage(this.webController.getUrl())) {
          void HapticEngine.pulseTick();
        }
      } catch {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Playback feedback could not verify the active Web view');
      }
      return;
    }
    if (msg === '[EP_SYNC_MODAL]open' || msg === '[EP_SYNC_MODAL]closed') {
      this.syncModalVisible = msg === '[EP_SYNC_MODAL]open';
      if (!this.syncModalVisible) this.invalidateScan();
      this.pairingClipboard.setSheetVisible(this.syncModalVisible);
      return;
    }
    if (msg.startsWith('[EP_BOOT_ERROR]') || msg.includes('EnglishPod bootstrap failed')) {
      const reason = msg.startsWith('[EP_BOOT_ERROR]')
        ? msg.substring('[EP_BOOT_ERROR]'.length)
        : msg;
      this.reportLaunchError(reason, true);
      return;
    }
    if (msg === '[EP_LIBRARY_PAINTED]') {
      this.flutterReady = true;
      this.launchError = '';
      this.pushSafeInsetsToWeb();
      return;
    }
    if (msg.startsWith('[EP_BRIDGE]')) {
      const rawJson = msg.substring('[EP_BRIDGE]'.length);
      hilog.info(LOG_DOMAIN, LOG_TAG, '[EP_BRIDGE]%{public}s', rawJson);
      try {
        const parsed = JSON.parse(rawJson) as BridgePayload;
        if (typeof parsed.bootError === 'string' && parsed.bootError.length > 0) {
          this.reportLaunchError(parsed.bootError, true);
          return;
        }
        if (parsed.action === 'scanQr') {
          if (parsed.scanId === undefined ||
            (typeof parsed.scanId === 'string' && /^[0-9]{1,18}-[0-9]{1,10}$/.test(parsed.scanId))) {
            void this.handleScanQrFromWeb(parsed.scanId);
          }
          return;
        }
        if (typeof parsed.themePref === 'string' && parsed.themePref !== this.themePref) {
          if (parsed.themePref === 'dark' || parsed.themePref === 'light' || parsed.themePref === 'system') {
            this.themePref = parsed.themePref;
            if (this.hostPrefs) {
              try {
                this.hostPrefs.putSync('theme_pref', this.themePref);
                void this.hostPrefs.flush();
              } catch {
                // Ignore persistence errors
              }
            }
          }
        }
        if (typeof parsed.screen === 'string') {
          this.activeScreen = parsed.screen;
        }
        if (typeof parsed.isDark === 'boolean' && parsed.isDark !== this.isDark) {
          this.isDark = parsed.isDark;
          this.updateSystemBarStyle();
        }
        if (typeof parsed.lesson === 'string' && parsed.lesson.length > 0) {
          this.lastLessonId = parsed.lesson;
        }
        if (typeof parsed.track === 'string' && parsed.track.length > 0) {
          this.lastTrack = parsed.track;
        }
        if (typeof parsed.title === 'string' && parsed.title.length > 0) {
          this.lastTitle = parsed.title;
        }
        if (typeof parsed.subtitle === 'string' && parsed.subtitle.length > 0) {
          this.lastSubtitle = parsed.subtitle;
        }
        if (typeof parsed.sentence === 'string') {
          this.lastSentence = parsed.sentence;
        }
        if (typeof parsed.dur === 'number' && parsed.dur > 0) {
          this.lastDurationSec = parsed.dur;
        }
        if (typeof parsed.pos === 'number' && parsed.pos >= 0) {
          this.lastPosSec = parsed.pos;
        }
        if (typeof parsed.speed === 'number' && parsed.speed > 0) {
          this.lastSpeed = parsed.speed;
        }
        const playingChanged = typeof parsed.isPlaying === 'boolean' && parsed.isPlaying !== this.isPlaying;
        if (playingChanged && typeof parsed.isPlaying === 'boolean') {
          this.isPlaying = parsed.isPlaying;
          this.syncKeepScreenOn();
          if (this.abilityContext) {
            if (this.isPlaying) {
              void this.bgKeeper.start(this.abilityContext);
            } else {
              void this.bgKeeper.stop(this.abilityContext);
            }
          }
        }
        void this.syncAvSessionFromBridge(playingChanged);
      } catch (e) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Bridge JSON parse failed: %{public}s', String(e));
      }
      return;
    }
    if (msg.startsWith('[EP_AUDIO_TICK]')) {
      hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s', msg);
      try {
        const tick = JSON.parse(msg.substring('[EP_AUDIO_TICK]'.length)) as AudioTickPayload;
        if (typeof tick.time === 'number' && tick.time >= 0) {
          this.lastPosSec = tick.time;
        }
        if (typeof tick.dur === 'number' && tick.dur > 0) {
          this.lastDurationSec = tick.dur;
        }
        if (typeof tick.rate === 'number' && tick.rate > 0) {
          this.lastSpeed = tick.rate;
        }
        const playingNow = typeof tick.paused === 'boolean' ? !tick.paused : this.isPlaying;
        void this.syncAvPlaybackState(playingNow, this.lastPosSec, this.lastSpeed);
      } catch {
        // Ignore malformed audio tick
      }
      return;
    }
    if (msg.startsWith('[EP_TEST_STATE]') || msg.startsWith('[EP_STATE_CHUNK:')) {
      hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s', msg);
      return;
    }
    if (msg.toLowerCase().includes('error') || msg.toLowerCase().includes('exception')) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'WebConsole: %{public}s', msg);
    } else {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'WebConsole: %{public}s', msg);
    }
  }

  private async syncAvSessionFromBridge(forceStateUpdate: boolean): Promise<void> {
    const initPromise = this.ensureAvSessionInit();
    if (initPromise) {
      await initPromise;
    }
    const metaKey = `${this.lastLessonId}|${this.lastTrack}|${this.isDark}|${this.lastTitle}|${this.lastSubtitle}|${this.lastSentence}|${this.lastDurationSec}`;
    if (metaKey !== this.lastAvMetaKey) {
      this.lastAvMetaKey = metaKey;
      await this.avSession.updateMetadata(
        `${this.lastLessonId}_${this.lastTrack}`,
        this.lastTitle,
        this.lastSubtitle,
        this.lastDurationSec,
        this.lastSentence,
        this.isDark
      );
      forceStateUpdate = true;
    }
    if (forceStateUpdate) {
      await this.avSession.updatePlaybackState(this.isPlaying, this.lastPosSec, this.lastSpeed);
    }
  }

  private async syncAvPlaybackState(isPlaying: boolean, posSec: number, speed: number): Promise<void> {
    const initPromise = this.ensureAvSessionInit();
    if (initPromise) {
      await initPromise;
    }
    await this.avSession.updatePlaybackState(isPlaying, posSec, speed);
  }

  sendCommandToWeb(cmd: string): void {
    try {
      const escaped = cmd.replace(/\\/g, '\\\\').replace(/'/g, "\\'");
      this.webController.runJavaScript(`window.epSendCommand && window.epSendCommand('${escaped}');`);
    } catch {
      // Ignore
    }
  }

  navigateBackInWeb(): void {
    this.sendCommandToWeb('back');
  }

  private async notifyWebQrScanResult(status: string, payload: string, scanId?: string): Promise<void> {
    try {
      // Older Flutter bundles send no scanId and expect exactly two arguments.
      const args: string[] = [status, payload];
      if (scanId !== undefined) args.push(scanId);
      const params = args.map((item: string) => JSON.stringify(item)).join(',');
      await this.webController.runJavaScript(
        "if(location.origin==='https://app.englishpod.local' && location.pathname==='/index.html' && " +
        "typeof window.__epOnQrScanResult==='function') { window.__epOnQrScanResult(" + params + "); }"
      );
    } catch (_) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'QR scan callback could not be delivered');
    }
  }

  private async handleScanQrFromWeb(scanId?: string): Promise<void> {
    const epoch = ++this.scanEpoch;
    try {
      if (canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
        if (!this.abilityContext) {
          await this.notifyWebQrScanResult('error', '', scanId);
          return;
        }
        const options: scanBarcode.ScanOptions = {
          scanTypes: [scanCore.ScanType.QR_CODE],
          enableMultiMode: false,
          enableAlbum: true
        };
        const res = await scanBarcode.startScanForResult(this.abilityContext, options);
        if (epoch !== this.scanEpoch) return;
        const val = res && typeof res.originalValue === 'string' ? res.originalValue.trim() : '';
        await this.notifyWebQrScanResult(val.length > 0 ? 'success' : 'error', val, scanId);
      } else {
        await this.notifyWebQrScanResult('error', '', scanId);
      }
    } catch (err) {
      if (epoch !== this.scanEpoch) return;
      const bizErr = err as ScanErrShape;
      const code = typeof bizErr?.code === 'number' ? bizErr.code : -1;
      const status = code === scanCore.ScanErrorCode.SCAN_SERVICE_CANCELED ? 'cancelled' :
        (code === 201 ? 'permission_denied' : 'error');
      await this.notifyWebQrScanResult(status, '', scanId);
    }
  }

  handleWebIntercept(request?: WebResourceRequest): WebResourceResponse | null {
    if (!request || !this.abilityContext) {
      return null;
    }
    const url = request.getRequestUrl();
    if (!url.startsWith(LOCAL_ORIGIN)) {
      return null;
    }

    let relPath = url.substring(LOCAL_ORIGIN.length);
    const qIdx = relPath.indexOf('?');
    if (qIdx >= 0) {
      relPath = relPath.substring(0, qIdx);
    }
    const hIdx = relPath.indexOf('#');
    if (hIdx >= 0) {
      relPath = relPath.substring(0, hIdx);
    }
    try {
      relPath = decodeURIComponent(relPath);
    } catch {
      // Keep original if malformed
    }
    while (relPath.startsWith('/')) {
      relPath = relPath.substring(1);
    }
    if (relPath.length === 0) {
      relPath = 'index.html';
    }

    const rawPath = relPath.startsWith('audio/') ? relPath : `flutter_web/${relPath}`;
    const rangeHeader = this.findHeader(request.getRequestHeader(), 'range');

    if (rawPath.startsWith('audio/') && rawPath === this.cachedAudioPath && this.cachedAudioBuf) {
      const response = new WebResourceResponse();
      this.populateWebResponse(response, rawPath, this.cachedAudioBuf, rangeHeader);
      response.setResponseIsReady(true);
      return response;
    }

    // Serve rawfiles asynchronously off the ArkUI main thread so multi-MB bundle
    // reads (main.dart.js / canvaskit.wasm / fonts) never stutter the UI or splash.
    const response = new WebResourceResponse();
    response.setResponseIsReady(false);
    this.abilityContext.resourceManager.getRawFileContent(rawPath)
      .then((bytes: Uint8Array) => {
        const buf: ArrayBuffer = (bytes.buffer instanceof ArrayBuffer &&
          bytes.byteOffset === 0 &&
          bytes.byteLength === bytes.buffer.byteLength)
          ? bytes.buffer
          : bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
        if (rawPath.startsWith('audio/')) {
          this.cachedAudioPath = rawPath;
          this.cachedAudioBuf = buf;
        }
        this.populateWebResponse(response, rawPath, buf, rangeHeader);
        response.setResponseIsReady(true);
      })
      .catch(() => {
        this.populateMissingResponse(response, url, relPath, rawPath);
        response.setResponseIsReady(true);
      });
    return response;
  }

  private populateMissingResponse(response: WebResourceResponse, url: string, relPath: string, rawPath: string): void {
    if (relPath.startsWith('audio/')) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Redirecting unbundled audio %{public}s to Seoul server', relPath);
      response.setResponseCode(307);
      response.setReasonMessage('Temporary Redirect');
      response.setResponseHeader([
        { headerKey: 'Location', headerValue: `https://43.155.232.185:8888/${relPath}` },
        { headerKey: 'Access-Control-Allow-Origin', headerValue: '*' }
      ]);
      return;
    }
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Missing rawfile for %{public}s -> %{public}s', url, rawPath);
    response.setResponseCode(404);
    response.setReasonMessage('Not Found');
    response.setResponseMimeType('text/plain');
    response.setResponseEncoding('utf-8');
    response.setResponseData('Not Found');
    response.setResponseHeader([
      { headerKey: 'Access-Control-Allow-Origin', headerValue: '*' }
    ]);
  }

  private populateWebResponse(response: WebResourceResponse, rawPath: string, fullBuf: ArrayBuffer, rangeHeader?: string): void {
    const mime = this.resolveMimeType(rawPath);
    const encoding = this.isTextMime(mime) ? 'utf-8' : '';
    response.setResponseMimeType(mime);
    response.setResponseEncoding(encoding);

    if (rangeHeader && rangeHeader.toLowerCase().startsWith('bytes=')) {
      const rangeSpec = rangeHeader.substring('bytes='.length).split(',')[0].trim();
      const dashIdx = rangeSpec.indexOf('-');
      const total = fullBuf.byteLength;
      if (dashIdx >= 0 && total > 0) {
        const startStr = rangeSpec.substring(0, dashIdx).trim();
        const endStr = rangeSpec.substring(dashIdx + 1).trim();
        let start = startStr.length > 0 ? parseInt(startStr, 10) : 0;
        let end = endStr.length > 0 ? parseInt(endStr, 10) : total - 1;
        if (isNaN(start) || start < 0) start = 0;
        if (isNaN(end) || end >= total) end = total - 1;
        if (start > end) start = Math.max(0, end);

        const slice = fullBuf.slice(start, end + 1);
        response.setResponseCode(206);
        response.setReasonMessage('Partial Content');
        response.setResponseData(slice);
        response.setResponseHeader([
          { headerKey: 'Accept-Ranges', headerValue: 'bytes' },
          { headerKey: 'Content-Range', headerValue: `bytes ${start}-${end}/${total}` },
          { headerKey: 'Content-Length', headerValue: `${slice.byteLength}` },
          { headerKey: 'Access-Control-Allow-Origin', headerValue: '*' },
          { headerKey: 'Cache-Control', headerValue: 'no-cache' }
        ]);
        return;
      }
    }

    response.setResponseCode(200);
    response.setReasonMessage('OK');
    response.setResponseData(fullBuf);
    const cacheHeader = this.resolveCacheControl(rawPath);
    response.setResponseHeader([
      { headerKey: 'Accept-Ranges', headerValue: 'bytes' },
      { headerKey: 'Content-Length', headerValue: `${fullBuf.byteLength}` },
      { headerKey: 'Access-Control-Allow-Origin', headerValue: '*' },
      { headerKey: 'Cache-Control', headerValue: cacheHeader }
    ]);
  }

  private resolveCacheControl(rawPath: string): string {
    if (rawPath.startsWith('audio/')) {
      return 'no-cache';
    }
    const lower = rawPath.toLowerCase();
    const slashIdx = lower.lastIndexOf('/');
    const fileName = slashIdx >= 0 ? lower.substring(slashIdx + 1) : lower;
    if (
      fileName === 'index.html' ||
      fileName === 'flutter_bootstrap.js' ||
      fileName === 'main.dart.js' ||
      lower.endsWith('.html') ||
      lower.endsWith('.json')
    ) {
      return 'no-cache, no-store, must-revalidate';
    }
    if (lower.endsWith('.js') || lower.endsWith('.mjs')) {
      return /[._-][a-f0-9]{8,}\.m?js$/.test(fileName)
        ? 'public, max-age=31536000, immutable'
        : 'no-cache, no-store, must-revalidate';
    }
    if (
      lower.endsWith('.otf') ||
      lower.endsWith('.ttf') ||
      lower.endsWith('.woff') ||
      lower.endsWith('.woff2') ||
      lower.endsWith('.png') ||
      lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.webp') ||
      lower.endsWith('.svg') ||
      lower.endsWith('.wasm')
    ) {
      return 'public, max-age=31536000, immutable';
    }
    return 'no-cache, no-store, must-revalidate';
  }

  private findHeader(headers: Array<Header>, keyLower: string): string | undefined {
    for (let i = 0; i < headers.length; i++) {
      if (headers[i].headerKey.toLowerCase() === keyLower) {
        return headers[i].headerValue;
      }
    }
    return undefined;
  }

  private resolveMimeType(path: string): string {
    const lower = path.toLowerCase();
    if (lower.endsWith('.html')) return 'text/html';
    if (lower.endsWith('.js') || lower.endsWith('.mjs')) return 'application/javascript';
    if (lower.endsWith('.wasm')) return 'application/wasm';
    if (lower.endsWith('.json')) return 'application/json';
    if (lower.endsWith('.css')) return 'text/css';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.otf')) return 'font/otf';
    if (lower.endsWith('.ttf')) return 'font/ttf';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    if (lower.endsWith('.m4a')) return 'audio/mp4';
    if (lower.endsWith('.wav')) return 'audio/wav';
    if (lower.endsWith('.frag') || lower.endsWith('notices')) return 'text/plain';
    return 'application/octet-stream';
  }

  private isTextMime(mime: string): boolean {
    return mime.startsWith('text/') || mime === 'application/javascript' || mime === 'application/json';
  }

  dispose(): void {
    this.invalidateScan();
    if (this.avSessionDeferredTimer !== -1) {
      clearTimeout(this.avSessionDeferredTimer);
      this.avSessionDeferredTimer = -1;
    }
    this.pairingClipboard.setSheetVisible(false);
    this.cachedAudioPath = '';
    this.cachedAudioBuf = undefined;
    void this.avSession.release();
    if (this.abilityContext) {
      void this.bgKeeper.stop(this.abilityContext);
    }
  }
}
