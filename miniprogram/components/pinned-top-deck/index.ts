/**
 * 顶部钉住区容器组件（Elevated Pinned Top Deck）。
 *
 * 负责「容器 + Header Row + 完成度 pill（设备同步入口）+ 继续收听播放空间插槽」。
 */
Component({
  options: {
    multipleSlots: true,
  },

  properties: {
    /** App 展示名（占位常量，由页面传入）。 */
    appName: { type: String, value: '' },
    /** 副标题，如 `Elementary · 335 Lessons`。 */
    subtitle: { type: String, value: '' },
    /** 完成度文案，如 `3 / 335 Done`。 */
    completionText: { type: String, value: '' },
    /** 多端同步连接状态：unlinked | synced | syncing | offline | error。 */
    syncStatus: { type: String, value: 'unlinked' },
    /** 是否启用多设备同步入口。 */
    syncEnabled: { type: Boolean, value: false },
    morphHidden:{type:Boolean,value:false},
    /** 状态栏高度（px，运行时计算）。 */
    safeTopPx: { type: Number, value: 0 },
    /** 导航栏高度（px，运行时计算，用于给右上角胶囊按钮预留透明安全区）。 */
    navBarPx: { type: Number, value: 0 },
  },

  data: {
    completionReserve: '',
    leadingOne: false,
  },

  observers: {
    completionText(label: string): void {
      // Size the shell from the full course count, never pad the visible digits.
      const total = label.match(/^\d+ \/ (\d+) Done$/)?.[1];
      this.setData({
        completionReserve: total ? `${total} / ${total} Done` : label,
        leadingOne: label.startsWith('1'),
      });
    },
  },

  methods: {
    onCompletionTap(): void {
      if (!this.data.syncEnabled) {
        return;
      }
      const query=this.createSelectorQuery();
      query.select('.deck__completion').boundingClientRect();
      query.select('.deck__completion-text').boundingClientRect();
      query.select('.deck__sync-dot').boundingClientRect();
      query.exec(rects=>{
        const [surface,label,dot]=rects;
        const info=wx.getWindowInfo();
        this.triggerEvent('completiontap',{origin:surface&&label?{surface,label,dot,dotStatus:this.data.syncStatus,text:this.data.completionText,width:info.windowWidth,height:info.windowHeight}:null});
      });
    },
  },
});
