/** EP-MOTION-001 / M01. Mini Program uses the mobile timing profile. */
export const MOTION = Object.freeze({
  feedbackStart:180, spinPeriod:900, feedbackSuccess:220, feedbackHold:900, feedbackReset:200, reduced:150,
  desktopStart:120, desktopSpin:600, desktopSuccess:145, desktopHold:600, desktopReset:130,
  continuous:'cubic-bezier(.32,.72,0,1)',
});
export type InlineFeedbackPhase = 'idle'|'running'|'success';
export function feedbackPhase(running: boolean, success: boolean): InlineFeedbackPhase {
  return running ? 'running' : success ? 'success' : 'idle';
}
