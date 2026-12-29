import { webview } from '@kit.ArkWeb';
import { NativeSmileySplash } from '../components/NativeSmileySplash';
import { PlayerStore } from '../state/PlayerStore';
import { PAIRING_PERMISSION } from '../state/PairingClipboard';

@Entry
@ComponentV2
struct MainShellPage {
  @Local store: PlayerStore = PlayerStore.getInstance();
  @Local webMounted: boolean = false;
  private webMountTimer: number = -1;
  private needsWebRemount: boolean = false;

  aboutToAppear(): void {
    // Safety net: mount ArkWeb in parallel shortly after the opening splash frames
    // so Flutter Web finishes booting BEFORE the smiley draw completes (zero pause).
    if (!this.webMounted) {
      this.webMountTimer = setTimeout(() => {
        this.webMountTimer = -1;
        this.webMounted = true;
      }, 140);
    }
  }

  aboutToDisappear(): void {
    if (this.webMountTimer !== -1) {
      clearTimeout(this.webMountTimer);
      this.webMountTimer = -1;
    }
  }

  private scheduleWebMount(): void {
    if (this.webMounted) {
      return;
    }
    if (this.webMountTimer !== -1) {
      clearTimeout(this.webMountTimer);
      this.webMountTimer = -1;
    }
    this.webMounted = true;
  }

  private remountWeb(): void {
    if (this.webMountTimer !== -1) {
      clearTimeout(this.webMountTimer);
      this.webMountTimer = -1;
    }
    this.webMounted = false;
    this.webMountTimer = setTimeout(() => {
      this.webMountTimer = -1;
      this.webMounted = true;
    }, 60);
  }

  private retryLaunch(): void {
    this.store.clearLaunchError();
    this.store.invalidateScan();
    this.store.flutterReady = false;
    this.store.splashDismissed = false;
    this.store.syncModalVisible = false;
    this.store.pairingClipboard.setSheetVisible(false);
    if (this.needsWebRemount || !this.webMounted) {
      this.needsWebRemount = false;
      this.remountWeb();
      return;
    }
    try {
      this.store.webController.loadUrl(this.store.buildInitialWebUrl());
    } catch {
      this.remountWeb();
    }
  }

  @Builder
  launchRetryOverlay() {
    Column({ space: 16 }) {
      Text('Unable to Load EnglishPod')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.store.isDark ? '#FFFFFF' : '#141413')
      Text(this.store.launchError)
        .fontSize(14)
        .fontColor(this.store.isDark ? '#A0A3AD' : '#5F5B54')
        .textAlign(TextAlign.Center)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Button('Retry')
        .height(44)
        .padding({ left: 28, right: 28 })
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.store.isDark ? '#070709' : '#FFFFFF')
        .backgroundColor(this.store.isDark ? '#1ED760' : '#CC785C')
        .borderRadius(22)
        .onClick(() => {
          this.retryLaunch();
        })
    }
    .width('100%')
    .height('100%')
    .padding(32)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.store.isDark ? '#070709' : '#F2EDE2')
  }

  @Builder
  pairingPasteButton() {
    // ArkUI draws the only idle icon and accepts taps across the whole pill.
    // Align it with Flutter's 18-unit check in the 108-unit Paste button.
    Row() {
      PasteButton({
        icon: PasteIconStyle.LINES,
        buttonType: ButtonType.Capsule
      })
        .width('100%')
        .height('100%')
        .iconSize(18)
        .align(Alignment.Start)
        .padding({ left: 21, right: 69, top: 4, bottom: 4 })
        .iconColor(this.store.pasteBounds?.dark ? '#50EF87' : '#92371C')
        .backgroundColor(this.store.pasteBounds?.dark ? '#332B2C36' : '#33EFE8DE')
        .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
          void this.store.pairingClipboard.onNativePaste(this.store.pasteBounds?.id ?? '', result);
        })
    }
    // Lock the container, leaving PasteButton's native icon and styling intact.
    .enabled(!!this.store.pasteBounds?.id)
    .accessibilityLevel(this.store.pasteBounds?.id ? 'auto' : 'no-hide-descendants')
    .width(`${(this.store.pasteBounds?.width ?? 0) * 100}%`)
    .height(`${(this.store.pasteBounds?.height ?? 0) * 100}%`)
    .position({
      x: `${(this.store.pasteBounds?.left ?? 0) * 100}%`,
      y: `${(this.store.pasteBounds?.top ?? 0) * 100}%`
    })
  }

  onBackPress(): boolean {
    if (this.store.syncModalVisible || this.store.activeScreen === 'player') {
      this.store.navigateBackInWeb();
      return true;
    }
    return false;
  }

  build() {
    Stack() {
      // Defer heavy ArkWeb creation until the first native splash frame is active
      // so HarmonyOS dismisses the static startWindow immediately without blocking.
      if (this.webMounted || this.store.splashDismissed) {
        Web({
          src: this.store.buildInitialWebUrl(),
          controller: this.store.webController
        })
          .width('100%')
          .height('100%')
          .javaScriptAccess(true)
          .javaScriptProxy({
            object: this.store.pairingClipboard,
            name: 'epPairing',
            methodList: ['copyPairingCode', 'setPasteBounds'],
            controller: this.store.webController,
            permission: PAIRING_PERMISSION
          })
          .domStorageAccess(true)
          .databaseAccess(true)
          .fileAccess(true)
          .imageAccess(true)
          .mediaPlayGestureAccess(false)
          .zoomAccess(false)
          .horizontalScrollBarAccess(false)
          .verticalScrollBarAccess(false)
          .overScrollMode(OverScrollMode.NEVER)
          .darkMode(WebDarkMode.Auto)
          .forceDarkAccess(false)
          .backgroundColor(this.store.isDark ? '#070709' : '#F2EDE2')
          .onInterceptRequest((event) => {
            return this.store.handleWebIntercept(event ? event.request : undefined);
          })
          .onConsole((event) => {
            if (event && event.message) {
              this.store.handleWebConsole(event.message.getMessage());
            }
            return false;
          })
          .onErrorReceive((event) => {
            if (event && event.request && event.request.isMainFrame()) {
              const info = event.error ? event.error.getErrorInfo() : 'Page load failed';
              this.store.reportLaunchError(info, true);
            }
          })
          .onRenderExited(() => {
            this.needsWebRemount = true;
            this.store.invalidateScan();
            this.store.flutterReady = false;
            this.store.reportLaunchError('Renderer exited unexpectedly.', true);
          })
          .onPageBegin(() => {
            if (!this.store.splashDismissed) {
              this.store.flutterReady = false;
            }
            this.store.invalidateScan();
            this.store.syncModalVisible = false;
            this.store.pairingClipboard.setSheetVisible(false);
          })
          .onPageEnd(() => {
            this.store.pushSafeInsetsToWeb();
          })
      }

      if (this.store.launchError.length > 0) {
        this.launchRetryOverlay()
      } else if (!this.store.splashDismissed) {
        NativeSmileySplash({
          onAnimationStarted: () => {
            this.scheduleWebMount();
          },
          onLaunchTimeout: () => {
            this.store.reportLaunchError('Launch timed out. Please retry.');
          }
        })
      } else if (this.store.syncModalVisible && this.store.pasteBounds !== null) {
        this.pairingPasteButton()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.store.isDark ? '#070709' : '#F2EDE2')
  }
}
