// The dock and Continue Listening control the same BackgroundAudioManager.
// Only an accepted play/pause event can consume a tap. A platform command
// can also be silently ignored, so a later lock-screen action must not buzz.
type Action = 'play' | 'pause';
let pending: { action: Action; requestedAt: number } | undefined;

export const playbackHaptic = {
  expect(action: Action): void {
    pending = { action, requestedAt: Date.now() };
  },

  cancel(): void {
    pending = undefined;
  },

  confirm(action: Action): void {
    if (!pending || pending.action !== action) return;
    const elapsed = Date.now() - pending.requestedAt;
    pending = undefined;
    if (elapsed < 0 || elapsed > 3000 || typeof wx.vibrateShort !== 'function') return;
    wx.vibrateShort({
      type: 'light',
      fail: (err) => console.warn('[player] 播放触感反馈不可用', err.errMsg),
    });
  },
};
