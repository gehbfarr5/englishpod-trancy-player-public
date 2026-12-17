import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import {
  ENTITLEMENT_STORAGE_KEY,
  EntitlementService,
  isIosWeChatVersionSupported,
} from './entitlementService';
import { createMemoryKeyValue } from '../test-support/memoryKeyValue';

describe('EntitlementService · 权益读取与持久化', () => {
  test('初始无记录时默认非 VIP，Lesson 1~5 解锁，Lesson 6 锁定', () => {
    const kv = createMemoryKeyValue();
    const service = new EntitlementService(kv);

    assert.equal(service.isVip(), false);
    assert.equal(service.isLessonUnlocked('0001'), true);
    assert.equal(service.isLessonUnlocked('0005'), true);
    assert.equal(service.isLessonUnlocked('0006'), false);
    assert.equal(service.isLessonUnlocked('0335'), false);
  });

  test('设置 VIP 后落盘并持久生效，所有课程均解锁', () => {
    const kv = createMemoryKeyValue();
    const service = new EntitlementService(kv);

    service.setEntitlement({ isVip: true, orderId: 'test_order_123' });
    assert.equal(service.isVip(), true);
    assert.equal(service.isLessonUnlocked('0011'), true);
    assert.equal(service.isLessonUnlocked('0335'), true);

    const saved = kv.data.get(ENTITLEMENT_STORAGE_KEY);
    assert.ok(typeof saved === 'string');
    assert.ok(saved.includes('"isVip":true'));

    // 重启后从存储恢复
    const restoredService = new EntitlementService(kv);
    assert.equal(restoredService.isVip(), true);
    assert.equal(restoredService.getEntitlement().orderId, 'test_order_123');
    assert.equal(restoredService.isLessonUnlocked('0011'), true);
  });

  test('订阅 VIP 变更事件只在 isVip 变化时触发', () => {
    const kv = createMemoryKeyValue();
    const service = new EntitlementService(kv);

    let notifyCount = 0;
    let lastVipState = false;
    const unsubscribe = service.subscribe((isVip) => {
      notifyCount++;
      lastVipState = isVip;
    });

    service.setEntitlement({ isVip: false }); // 状态未变，不触发
    assert.equal(notifyCount, 0);

    service.setEntitlement({ isVip: true }); // 变为 true，触发
    assert.equal(notifyCount, 1);
    assert.equal(lastVipState, true);

    unsubscribe();
    service.setEntitlement({ isVip: false }); // 取消订阅后不再触发
    assert.equal(notifyCount, 1);
  });

  test('isIosWeChatVersionSupported 准确校验 iOS 微信版本', () => {
    // 非 iOS 终端直接放行
    assert.equal(isIosWeChatVersionSupported({ platform: 'android', version: '8.0.50' }), true);
    assert.equal(isIosWeChatVersionSupported({ platform: 'devtools', version: '8.0.0' }), true);

    // iOS 微信低于 8.0.68 被拒绝
    assert.equal(isIosWeChatVersionSupported({ platform: 'ios', version: '8.0.67' }), false);
    assert.equal(isIosWeChatVersionSupported({ platform: 'ios', version: '8.0.60' }), false);
    assert.equal(isIosWeChatVersionSupported({ platform: 'ios', version: '7.0.0' }), false);

    // iOS 微信等于或高于 8.0.68 放行
    assert.equal(isIosWeChatVersionSupported({ platform: 'ios', version: '8.0.68' }), true);
    assert.equal(isIosWeChatVersionSupported({ platform: 'ios', version: '8.0.69' }), true);
    assert.equal(isIosWeChatVersionSupported({ platform: 'ios', version: '8.1.0' }), true);
    assert.equal(isIosWeChatVersionSupported({ platform: 'ios', version: '9.0.0' }), true);
  });
});


test('unsupported iOS reports the error to the unlock button without a second modal', async (t) => {
  const env = globalThis as any;
  const original = env.wx;
  t.after(() => {env.wx = original;});
  env.wx = {
    getSystemInfoSync: () => ({platform:'ios', version:'8.0.67'}),
    showModal: () => assert.fail('Unexpected independent alert'),
    requestVirtualPayment: () => assert.fail('Unsupported payment should not start'),
  };
  const service = new EntitlementService(createMemoryKeyValue());
  const result = await service.requestUnlockPayment();
  assert.equal(result.success, false);
  assert.equal(result.updateRequired, true);
  assert.equal(service.isVip(), false);
});

test('payment errors use the original button and do not overwrite a reopened sheet', async (t) => {
  const env = globalThis as any;
  const original = {wx:env.wx, Page:env.Page};
  const toasts: string[] = [];
  env.wx = {
    getStorageSync: () => undefined,
    showToast: ({title}: {title: string}) => toasts.push(title),
  };
  let page: any;
  env.Page = (d: any) => {page = {...d, data: {...d.data, showUnlockModal:true}};};
  t.after(() => Object.assign(env, original));
  await import('../pages/player/index');
  const {entitlementService} = await import('./entitlementService');
  page.setData = (patch: object) => Object.assign(page.data,patch);
  let fail!: (result: object) => void;
  t.mock.method(entitlementService, 'requestUnlockPayment', () => new Promise(resolve => { fail = resolve; }));
  const payment = page.onConfirmUnlock();
  fail({success:false,errMsg:'requestVirtualPayment:fail not supported'});
  await payment;
  assert.equal(page.data.unlockFeedback,'当前环境不支持支付');
  assert.deepEqual(toasts,[]);
  page.onCloseUnlockModal();
  assert.equal(page.data.unlockFeedback,'');
  page.data.showUnlockModal=true;
  const late = page.onConfirmUnlock();
  page.onCloseUnlockModal();
  page.data.showUnlockModal=true;
  fail({success:false,updateRequired:true});
  await late;
  assert.equal(page.data.unlockFeedback,'');
  assert.deepEqual(toasts,['请先更新微信后再支付']);
});
