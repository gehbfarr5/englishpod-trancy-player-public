import { webview } from '@kit.ArkWeb';
import { NativeSmileySplash } from '../components/NativeSmileySplash';
import { PlayerStore } from '../state/PlayerStore';
import { PAIRING_PERMISSION } from '../state/PairingClipboard';

@Entry
@ComponentV2
struct MainShellPage {
  @Local store: PlayerStore = PlayerStore.getInstance();

  @Builder
  pairingPasteButton() {
    // The Web view reserves this entire slot. The native button is visible and
    // unobstructed, with system-provided text and icon in both themes.
    Row() {
      PasteButton({
        icon: PasteIconStyle.LINES,
        text: PasteDescription.PASTE,
        buttonType: ButtonType.Capsule
      })
        .width('100%')
        .height('100%')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .iconSize(16)
        .textIconSpace(6)
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .fontColor(this.store.pasteBounds?.dark ? '#FAFAFA' : '#241F1C')
        .iconColor(this.store.pasteBounds?.dark ? '#70DF93' : '#A34C32')
        .backgroundColor(this.store.pasteBounds?.dark ? '#2B2C36' : '#EFE8DE')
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
          this.store.syncModalVisible = false;
          this.store.pairingClipboard.setSheetVisible(false);
        })
        .onPageEnd(() => {
          this.store.pushSafeInsetsToWeb();
        })

      if (!this.store.splashDismissed) {
        NativeSmileySplash()
      } else if (this.store.syncModalVisible && this.store.pasteBounds !== null) {
        this.pairingPasteButton()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.store.isDark ? '#070709' : '#F2EDE2')
  }
}
