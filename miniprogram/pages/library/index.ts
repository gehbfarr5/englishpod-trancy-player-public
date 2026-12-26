/**
 * ============================================================================
 *  EnglishPod 课程库页面（pages/library/index.ts）
 * ============================================================================
 *  精简原生架构：
 *  - 顶部栏：置顶标题、完成度计数，不响应点击跳转。
 *  - 播放空间：保留继续收听聚光灯卡（continue-card），直接在主页展示当前进度与播放/暂停控制。
 *  - 课程列表：取消三态筛选胶囊，全量单一列表秒开呈现，在卡片内直接展示进度与完成态。
 *  - 分享支持：原生支持小程序会话分享与朋友圈分享。
 * ============================================================================
 */

import { WechatCloudAdapter } from '../../adapters/wechat/cloud';
import { playbackHaptic } from '../../adapters/wechat/playbackHaptic';
import { APP_DISPLAY_NAME, ENABLE_MULTI_DEVICE_SYNC, USE_MOCK_DATA } from '../../config/env';
import { isLessonLocked } from '../../core/entitlement';
import {
  countByFilter,
  deriveCardStatus,
  pickContinueLesson,
  resolveContinueToggleAction,
} from '../../core/progressEngine';
import {
  CloudAdapter,
  LessonIndexItem,
  ProgressMap,
} from '../../core/types';
import { MockCloudAdapter } from '../../mock/index';
import { entitlementService } from '../../services/entitlementService';
import { playbackSession } from '../../services/playbackSession';
import { progressJournal } from '../../services/progressJournal';
import { syncService } from '../../services/syncService';

const CACHE_KEY_LESSON_INDEX = 'ep_cached_lesson_index_v1';
const CHUNK_SIZE = 30;

function zeroPad2(n: number): string {
  return n < 10 ? `0${n}` : String(n);
}

/** 课程卡片展示模型。 */
interface LessonCardModel {
  lessonId: string;
  indexText: string;
  title: string;
  level: string;
  statusLabel: string;
  isDone: boolean;
  isLocked: boolean;
  isCurrent: boolean;
  highlight: boolean;
  barValue: number;
  barPercent: number;
}

/** 继续收听卡展示模型。 */
interface ContinueViewModel {
  badge: string;
  attributes: string;
  progressPct: number;
}

interface PageData {
  appName: string;
  subtitle: string;
  completionText: string;
  completedCount: number;
  syncEnabled: boolean;
  syncStatus: string;
  syncModalVisible: boolean;
  syncCapsuleOrigin: Record<string,unknown>|null;
  syncPillHidden:boolean;
  safeTopPx: number;
  navBarPx: number;
  isIndexLoading: boolean;
  totalLessonCount: number;
  renderedLessons: LessonCardModel[];
  continueInfo: ContinueViewModel | null;
  continueTitle: string;
  continueAttributes: string;
  continueFallback: string;
  emptyHint: string;
  isPlaying: boolean;
}

interface PageCustom {
  adapter?: CloudAdapter;
  lessons?: LessonIndexItem[];
  records?: ProgressMap;
  lastPlayedId?: string;
  renderedCount: number;
  allLessonCards: LessonCardModel[];
  isPageVisible: boolean;
  unsubscribeProgress?: () => void;
  unsubscribeLessonChange?: () => void;
  unsubscribeState?: () => void;
  unsubscribeEntitlement?: () => void;
  unsubscribeSync?: () => void;
  unsubscribeJournalChange?: () => void;

  initNavMetrics(): void;
  loadLibraryData(): Promise<void>;
  reloadFromStorage(): void;
  refreshLibraryView(): void;
  buildVisibleLessons(): LessonCardModel[];
  updateRenderedLessons(reset?: boolean): void;
  buildContinueView(): ContinueViewModel | null;
  getContinueLessonId(): string;
  syncBackgroundAudioState(): void;

  onCompletionTap(event:WechatMiniprogram.CustomEvent<{origin:Record<string,unknown>|null}>): void;
  onSyncModalClose(): void;
  onSyncCapsuleFlight(event:WechatMiniprogram.CustomEvent<{hidden:boolean}>):void;
  onWellScrollToLower(): void;
  onLessonTap(event: WechatMiniprogram.CustomEvent<{ lessonId: string }>): void;
  onContinueTap(): void;
  onContinueToggle(): void;

  onShareAppMessage(): WechatMiniprogram.Page.ICustomShareContent;
  onShareTimeline(): WechatMiniprogram.Page.ICustomTimelineContent;
}

Page<PageData, PageCustom>({
  data: {
    appName: APP_DISPLAY_NAME,
    subtitle: 'Elementary · 335 Lessons',
    completionText: '0 / 335 Done',
    completedCount: 0,
    syncEnabled: ENABLE_MULTI_DEVICE_SYNC,
    syncStatus: 'unlinked',
    syncModalVisible: false,
    syncCapsuleOrigin:null,syncPillHidden:false,
    safeTopPx: 44,
    navBarPx: 44,
    isIndexLoading: true,
    totalLessonCount: 0,
    renderedLessons: [],
    continueInfo: null,
    continueTitle: '',
    continueAttributes: '',
    continueFallback: 'Ready to listen',
    emptyHint: 'No listening lessons available yet',
    isPlaying: false,
  },

  renderedCount: CHUNK_SIZE,
  allLessonCards: [],
  isPageVisible: false,

  onLoad() {
    this.isPageVisible = true;
    this.initNavMetrics();
    this.adapter = USE_MOCK_DATA ? new MockCloudAdapter() : new WechatCloudAdapter();

    this.reloadFromStorage();

    // 订阅全局后台播放进度：仅当前台可见时更新进度条，后台期间完全静默，避免争抢前台播放器渲染资源
    this.unsubscribeProgress = playbackSession.subscribeProgress((_pos, _dur, pct) => {
      if (this.isPageVisible && this.data.continueInfo && this.data.continueInfo.progressPct !== pct) {
        this.setData({ 'continueInfo.progressPct': pct });
      }
    });

    // 订阅自然播完自动切下一课事件：仅前台可见时触发视图重构，后台切课待 onShow 再对齐
    this.unsubscribeLessonChange = playbackSession.subscribeLessonChange((newLessonId) => {
      this.lastPlayedId = newLessonId;
      if (this.isPageVisible) {
        this.reloadFromStorage();
        this.refreshLibraryView();
      }
    });

    // 订阅播放/暂停状态变更：仅前台可见时更新按钮状态
    this.unsubscribeState = playbackSession.subscribeState((session) => {
      if (this.isPageVisible && this.data.isPlaying !== session.isPlaying) {
        this.setData({ isPlaying: session.isPlaying });
      }
    });

    // 订阅用户 VIP 权益变更：解锁时即时刷新列表锁标
    this.unsubscribeEntitlement = entitlementService.subscribe(() => {
      if (this.isPageVisible) {
        this.refreshLibraryView();
      }
    });

    // 订阅多端进度同步状态与远端合并：仅在多设备同步启用时挂载
    if (ENABLE_MULTI_DEVICE_SYNC) {
      const initialSync = syncService.init();
      const resolvePillStatus = (snap: { hasLinkedPeers: boolean; status: string }) =>
        snap.hasLinkedPeers ? snap.status : 'unlinked';
      this.setData({ syncStatus: resolvePillStatus(initialSync) });
      this.unsubscribeSync = syncService.subscribe((snap) => {
        const nextPillStatus = resolvePillStatus(snap);
        if (this.data.syncStatus !== nextPillStatus) {
          this.setData({ syncStatus: nextPillStatus });
        }
      });
      this.unsubscribeJournalChange = progressJournal.subscribeChanges((ev) => {
        if (ev.kind === 'remoteMerge' && this.isPageVisible) {
          this.reloadFromStorage();
          this.refreshLibraryView();
        }
      });
    }

    // 1. 同步尝试从 Storage 读取已缓存的 335 课索引，实现 0ms 秒开呈现
    try {
      const cached = wx.getStorageSync(CACHE_KEY_LESSON_INDEX);
      if (Array.isArray(cached) && cached.length > 0) {
        this.lessons = cached as LessonIndexItem[];
        this.refreshLibraryView();
      }
    } catch {
      // 容错降级
    }

    // 2. 异步向网络/云端获取最新列表并在后台更新
    void this.loadLibraryData();
  },

  onShow() {
    this.isPageVisible = true;
    this.reloadFromStorage();
    const session = playbackSession.getState();
    if (session.lessonId) {
      this.lastPlayedId = session.lessonId;
    }
    if (ENABLE_MULTI_DEVICE_SYNC) {
      const syncSnap = syncService.getSnapshot();
      this.setData({
        isPlaying: session.isPlaying,
        syncStatus: syncSnap.hasLinkedPeers ? syncSnap.status : 'unlinked',
      });
    } else {
      this.setData({
        isPlaying: session.isPlaying,
      });
    }
    if (this.lessons && this.lessons.length > 0) {
      this.refreshLibraryView();
    }
    if (ENABLE_MULTI_DEVICE_SYNC) {
      void syncService.pullIfDue();
    }
  },

  onHide() {
    playbackHaptic.cancel();
    this.isPageVisible = false;
  },

  onUnload() {
    playbackHaptic.cancel();
    this.isPageVisible = false;
    this.unsubscribeProgress?.();
    this.unsubscribeLessonChange?.();
    this.unsubscribeState?.();
    this.unsubscribeEntitlement?.();
    this.unsubscribeSync?.();
    this.unsubscribeJournalChange?.();
  },

  initNavMetrics(): void {
    try {
      const windowInfo = wx.getWindowInfo();
      const safeTop =
        Math.max(windowInfo.safeArea?.top || 0, windowInfo.statusBarHeight || 0) || 44;
      const capsule = wx.getMenuButtonBoundingClientRect();
      const navBarHeight = Math.max(
        44,
        capsule && capsule.top > safeTop ? (capsule.top - safeTop) * 2 + capsule.height : 44,
      );

      this.setData({
        safeTopPx: safeTop,
        navBarPx: navBarHeight,
      });
    } catch {
      this.setData({
        safeTopPx: 44,
        navBarPx: 44,
      });
    }
  },

  syncBackgroundAudioState(): void {
    try {
      const session = playbackSession.getState();
      this.setData({ isPlaying: session.isPlaying });
    } catch {
      // 忽略
    }
  },

  async loadLibraryData(): Promise<void> {
    if (!this.adapter) return;
    try {
      const index = await this.adapter.getLessonIndex();
      this.lessons = index;

      try {
        wx.setStorageSync(CACHE_KEY_LESSON_INDEX, index);
      } catch {
        // 忽略存储超限错误
      }

      this.refreshLibraryView();
    } catch (err) {
      console.error('[library] 课程列表加载失败：', err);
      this.setData({ isIndexLoading: false });
    }
  },

  reloadFromStorage(): void {
    this.records = progressJournal.progressViews();
    this.lastPlayedId = progressJournal.lastOpenedLessonId();
  },

  refreshLibraryView(): void {
    if (!this.lessons) return;
    const visibleLessons = this.buildVisibleLessons();
    this.allLessonCards = visibleLessons;
    const continueInfo = this.buildContinueView();
    const targetLessonId = this.getContinueLessonId();

    const lessonIds = this.lessons.map((l) => l.lessonId);
    const counts = countByFilter(this.records || {}, lessonIds);
    const doneCount = counts.completed;
    const totalCount = this.lessons.length;
    const completionText = `${doneCount} / ${totalCount} Done`;
    const subtitle = `Elementary · ${totalCount} Lessons`;

    let continueTitle = '';
    let continueAttributes = '';
    if (continueInfo && targetLessonId) {
      const item = this.lessons.find((l) => l.lessonId === targetLessonId);
      continueTitle = item ? item.title : `Lesson ${targetLessonId}`;
      continueAttributes = item ? item.level : '';
    }

    // 骨架、课程总数和首批卡片同帧替换。云端索引更新时也不能沿用旧课名或旧顺序。
    const previous = this.data.renderedLessons;
    const replaceCards = this.data.isIndexLoading || previous.length === 0 ||
      previous.some((card, i) => {
        const next = visibleLessons[i];
        return !next || next.lessonId !== card.lessonId ||
          next.title !== card.title || next.level !== card.level;
      });
    this.setData({
      isIndexLoading: false,
      ...(replaceCards ? { renderedLessons: visibleLessons.slice(0, this.renderedCount) } : {}),
      completionText,
      completedCount: doneCount,
      subtitle,
      totalLessonCount: visibleLessons.length,
      continueInfo,
      continueTitle,
      continueAttributes,
      emptyHint: 'No listening lessons available yet',
    });
    if (!replaceCards) this.updateRenderedLessons();
  },

  onCompletionTap(event):void {
    if(!ENABLE_MULTI_DEVICE_SYNC||this.data.syncModalVisible)return;
    this.setData({syncCapsuleOrigin:event.detail?.origin??null,syncModalVisible:true});
  },

  onSyncCapsuleFlight(event):void {this.setData({syncPillHidden:Boolean(event.detail.hidden)});},

  onSyncModalClose():void {
    this.setData({syncModalVisible:false,syncPillHidden:false,syncCapsuleOrigin:null});
  },

  buildVisibleLessons(): LessonCardModel[] {
    const lessons = this.lessons || [];
    const recs = this.records || {};
    const lastId = this.lastPlayedId || (lessons[0] && lessons[0].lessonId);
    const isVip = entitlementService.isVip();

    const result: LessonCardModel[] = [];
    let displaySeq = 1;
    for (const item of lessons) {
      const rec = recs[item.lessonId];
      const status = deriveCardStatus(rec);
      const isCurrent = item.lessonId === lastId;
      const isLocked = isLessonLocked(item.lessonId, isVip);
      result.push({
        lessonId: item.lessonId,
        indexText: zeroPad2(displaySeq++),
        title: item.title,
        level: item.level,
        statusLabel: status.statusLabel,
        isDone: status.isDone,
        isLocked,
        isCurrent,
        highlight: isCurrent || status.highlight,
        barValue: status.barValue,
        barPercent: Math.round(Math.max(0, Math.min(1, Number.isFinite(status.barValue) ? status.barValue : 0)) * 100),
      });
    }
    return result;
  },

  updateRenderedLessons(reset = false): void {
    const all = this.allLessonCards || [];
    if (reset) {
      this.renderedCount = CHUNK_SIZE;
      const count = Math.min(all.length, this.renderedCount);
      this.setData({ renderedLessons: all.slice(0, count) });
      return;
    }

    const currentList = this.data.renderedLessons || [];
    const currentLen = currentList.length;
    const targetCount = Math.min(all.length, this.renderedCount);

    if (currentLen === 0) {
      this.setData({ renderedLessons: all.slice(0, targetCount) });
    } else if (targetCount > currentLen) {
      // 腾讯官方规范：使用路径更新局部追加新增卡片，避免全量重新传输和 diff 已渲染节点
      const patch: Record<string, LessonCardModel> = {};
      for (let i = currentLen; i < targetCount; i++) {
        patch[`renderedLessons[${i}]`] = all[i];
      }
      this.setData(patch);
    } else if (currentLen > 0) {
      // 细粒度状态局部更新（当前正在听、进度百分比、完成标记、Resume状态、锁标）
      const patch: Record<string, unknown> = {};
      for (let i = 0; i < currentLen; i++) {
        const old = currentList[i];
        const updated = all[i];
        if (!old || !updated) continue;
        if (old.isCurrent !== updated.isCurrent) {
          patch[`renderedLessons[${i}].isCurrent`] = updated.isCurrent;
        }
        if (old.highlight !== updated.highlight) {
          patch[`renderedLessons[${i}].highlight`] = updated.highlight;
        }
        if (old.isDone !== updated.isDone) {
          patch[`renderedLessons[${i}].isDone`] = updated.isDone;
        }
        if (old.statusLabel !== updated.statusLabel) {
          patch[`renderedLessons[${i}].statusLabel`] = updated.statusLabel;
        }
        if (old.isLocked !== updated.isLocked) {
          patch[`renderedLessons[${i}].isLocked`] = updated.isLocked;
        }
        if (old.barPercent !== updated.barPercent) {
          patch[`renderedLessons[${i}].barPercent`] = updated.barPercent;
        }
        if (old.barValue !== updated.barValue) {
          patch[`renderedLessons[${i}].barValue`] = updated.barValue;
        }
      }
      if (Object.keys(patch).length > 0) {
        this.setData(patch);
      }
    }
  },

  buildContinueView(): ContinueViewModel | null {
    if (!this.lessons || this.lessons.length === 0) return null;
    const recs = this.records || {};
    const info = pickContinueLesson(recs, this.lastPlayedId);
    if (!info) return null;

    const targetLessonId = info.lessonId;
    const item = this.lessons.find((l) => l.lessonId === targetLessonId);
    const attributes = item ? item.level : '';

    return {
      badge: info.badge,
      attributes,
      progressPct: info.progressPct,
    };
  },

  getContinueLessonId(): string {
    if (!this.lessons || this.lessons.length === 0) return '';
    const info = pickContinueLesson(this.records || {}, this.lastPlayedId);
    return info ? info.lessonId : (this.lessons[0] ? this.lessons[0].lessonId : '');
  },

  onWellScrollToLower(): void {
    const all = this.allLessonCards || [];
    if (this.renderedCount < all.length) {
      this.renderedCount = Math.min(all.length, this.renderedCount + CHUNK_SIZE);
      this.updateRenderedLessons();
    }
  },

  onLessonTap(event: WechatMiniprogram.CustomEvent<{ lessonId: string }>): void {
    const lessonId = event.detail.lessonId;
    if (!lessonId) return;
    wx.navigateTo({
      url: `/pages/player/index?lessonId=${lessonId}&intent=library`,
    });
  },

  onContinueTap(): void {
    const targetId = this.getContinueLessonId();
    if (!targetId) return;
    const session = playbackSession.getState();
    const isPlaying = session.isPlaying;
    // EP-PBC-001 v1.5（方案 B）：点击卡片主体继承当前会话播放态（已暂停则保持暂停，正在播放则保持播放）
    wx.navigateTo({
      url: `/pages/player/index?lessonId=${targetId}&intent=resume&autoPlay=${isPlaying ? '1' : '0'}`,
    });
  },

  onContinueToggle(): void {
    const session = playbackSession.getState();
    const targetId = this.getContinueLessonId();
    const action = resolveContinueToggleAction({
      targetLessonId: targetId,
      sessionLessonId: session.lessonId,
      isPlaying: session.isPlaying,
      positionSec: session.positionSec,
      srcLoadedInProcess: playbackSession.isSrcLoadedInProcess(),
    });
    if (action === 'play') {
      // EP-PBC-001 v1.5 §2.2：播放图标显式请求播放，绝不反转为暂停。
      if (!session.isPlaying) {
        playbackHaptic.expect('play');
        if (!playbackSession.togglePlay()) playbackHaptic.cancel();
        this.setData({ isPlaying: playbackSession.getState().isPlaying });
      }
    } else if (action === 'keepPlaying') {
      // 目标 PB 已在播放中：保持播放并进入播放器页，不暂停。
      wx.navigateTo({
        url: `/pages/player/index?lessonId=${targetId}&intent=resume&autoPlay=1`,
      });
    } else if (action === 'navigate') {
      // 点击继续收听卡播放图标：明确请求播放
      wx.navigateTo({
        url: `/pages/player/index?lessonId=${targetId}&intent=resume&autoPlay=1&fromPlayButton=1`,
      });
    }
  },

  onShareAppMessage(): WechatMiniprogram.Page.ICustomShareContent {
    return {
      title: 'EnglishPod · 沉浸听课与精听',
      path: '/pages/library/index',
    };
  },

  onShareTimeline(): WechatMiniprogram.Page.ICustomTimelineContent {
    return {
      title: 'EnglishPod · 沉浸听课与精听',
    };
  },
});
