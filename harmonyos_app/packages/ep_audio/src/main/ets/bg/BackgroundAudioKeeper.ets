import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';

/**
 * Manages HarmonyOS AUDIO_PLAYBACK continuous background task for screen-off
 * playback and auto-next episode transitions.
 */
export class BackgroundAudioKeeper {
  private isRunning: boolean = false;
  private desiredRunning: boolean = false;
  private generation: number = 0;
  private opChain: Promise<void> = Promise.resolve();

  start(context: common.UIAbilityContext): Promise<void> {
    this.desiredRunning = true;
    const gen = ++this.generation;
    this.opChain = this.opChain.then(async () => {
      if (gen !== this.generation || !this.desiredRunning || this.isRunning) {
        return;
      }
      try {
        const wantAgentInfo: wantAgent.WantAgentInfo = {
          wants: [
            {
              bundleName: context.abilityInfo.bundleName,
              abilityName: context.abilityInfo.name
            }
          ],
          actionType: wantAgent.OperationType.START_ABILITY,
          requestCode: 0,
          actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
        };
        const agent = await wantAgent.getWantAgent(wantAgentInfo);
        await backgroundTaskManager.startBackgroundRunning(
          context,
          backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK,
          agent
        );
        this.isRunning = true;
        // If stop() (or a newer generation) arrived while start() was awaiting,
        // stop immediately so we never leak a continuous background task.
        if (!this.desiredRunning || gen !== this.generation) {
          try {
            await backgroundTaskManager.stopBackgroundRunning(context);
          } catch {
            // Ignore teardown errors
          } finally {
            this.isRunning = false;
          }
        }
      } catch {
        // Simulator or missing background permission fallback
      }
    });
    return this.opChain;
  }

  stop(context: common.UIAbilityContext): Promise<void> {
    this.desiredRunning = false;
    ++this.generation;
    this.opChain = this.opChain.then(async () => {
      if (!this.isRunning) {
        return;
      }
      try {
        await backgroundTaskManager.stopBackgroundRunning(context);
      } catch {
        // Ignore
      } finally {
        this.isRunning = false;
      }
    });
    return this.opChain;
  }
}
