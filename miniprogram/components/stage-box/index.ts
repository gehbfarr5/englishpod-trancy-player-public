/** 例句和词组练习的折叠容器。Dialogue 直接在 transcript 中渲染。 */
Component({
  properties: {
    /** 顶部徽章文案。 */
    badgeText: { type: String, value: '' },
    /** 副标题。 */
    subText: { type: String, value: '' },
    /** 盒子分组 ID。 */
    boxGroupId: { type: Number, value: 0 },
    /** 已折叠的盒子 ID 列表。 */
    collapsedIds: { type: Array, value: [] },
  },

  methods: {
    /** 切换折叠：向上派发 `toggle`。 */
    onToggle(): void {
      this.triggerEvent('toggle', { boxGroupId: this.data.boxGroupId });
    },
  },
});
