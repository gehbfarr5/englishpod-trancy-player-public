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

  aboutToAppear(): void {
    // Safety net: ensure ArkWeb mounts promptly even if Canvas onReady is delayed.
    if (!this.webMounted) {
      this.webMountTimer = setTimeout(() => {
        this.webMountTimer = -1;
        this.webMounted = true;
      }, 90);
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
          .onPageBegin(() => {
            if (!this.store.splashDismissed) {
              this.store.flutterReady = false;
            }
            this.store.syncModalVisible = false;
            this.store.pairingClipboard.setSheetVisible(false);
          })
          .onPageEnd(() => {
            this.store.pushSafeInsetsToWeb();
          })
      }

      if (!this.store.splashDismissed) {
        NativeSmileySplash({
          onAnimationStarted: () => {
            this.scheduleWebMount();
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
