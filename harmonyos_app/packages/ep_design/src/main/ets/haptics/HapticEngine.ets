import { vibrator } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/**
 * Linear motor haptic wrapper for Hold-to-Replay progressive pulses,
 * segment step ticks, and speed gear transitions at 120Hz.
 */
export class HapticEngine {
  static async pulseTick(): Promise<void> {
    try {
      await vibrator.startVibration(
        { type: 'preset', effectId: 'haptic.effect.soft', count: 1 },
        { usage: 'touch' }
      );
    } catch {
      hilog.warn(0xE001, 'HapticEngine', 'Soft touch vibration unavailable');
    }
  }

  static pulseConfirm(): void {
    void HapticEngine.pulseTick();
  }

  static pulseProgressMilestone(pct: number): void {
    if (pct === 25 || pct === 50 || pct === 75) {
      HapticEngine.pulseTick();
    } else if (pct >= 100) {
      HapticEngine.pulseConfirm();
    }
  }
}
