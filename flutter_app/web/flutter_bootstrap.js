{{flutter_js}}
{{flutter_build_config}}

// Do not add a service worker until offline/update behavior has device evidence.
// Clean up only the legacy Flutter worker when replacing the old deployment.
(async () => {
  if ('serviceWorker' in navigator) {
    const registrations = await navigator.serviceWorker.getRegistrations();
    await Promise.all(registrations.filter(registration =>
      [registration.active, registration.waiting, registration.installing]
        .some(worker => worker &&
          new URL(worker.scriptURL).pathname.endsWith('/flutter_service_worker.js'))
    ).map(registration => registration.unregister()));
  }
})().catch(() => {});

// runApp may finish before the compositor has a frame. The engine signals
// once the frame has been submitted. Keep the matching artwork through paint.
const firstFrame = new Promise(resolve => {
  window.addEventListener('flutter-first-frame', () => {
    // Only a document with the real, populated first library frame can
    // claim the Web reveal. Overlap its zoom with the compositor handoff.
    const reveal = window.epRevealLibrary?.().catch(() => {});
    requestAnimationFrame(() => requestAnimationFrame(() => resolve(reveal)));
  }, {once: true});
});

// Software WebGL can stall the first player transition while compiling
// shaders. Keep CanvasKit's default on accelerated contexts and in the host.
function webEngineOptions() {
  if (!document.createElement || window.location.hostname === 'app.englishpod.local' ||
      new URLSearchParams(window.location.search).get('epHost') === 'harmonyos') {
    return {};
  }
  const probe = document.createElement('canvas');
  probe.width = probe.height = 1;
  const options = {failIfMajorPerformanceCaveat: true};
  const gl = probe.getContext('webgl2', options) || probe.getContext('webgl', options);
  if (!gl) return {canvasKitForceCpuOnly: true};
  gl.getExtension('WEBGL_lose_context')?.loseContext();
  return {};
}

_flutter.loader.load({
  onEntrypointLoaded: async engineInitializer => {
    try {
      const appRunner = await engineInitializer.initializeEngine(webEngineOptions());
      await appRunner.runApp();
      await firstFrame;
      delete window.epRevealLibrary;
      delete window.epClaimSplash;
      document.getElementById('loading')?.remove();
      window.englishpodBootComplete = true;
      window.epFrameReady?.();
    } catch (error) {
      window.englishpodBootError = String(error);
      console.error('EnglishPod bootstrap failed', error);
      const loading = document.getElementById('loading');
      let isHarmony = false;
      try {
        const params = new URLSearchParams(window.location.search);
        isHarmony = window.location.hostname === 'app.englishpod.local' || params.get('epHost') === 'harmonyos';
      } catch (_) {}
      if (isHarmony) {
        loading?.remove();
      } else if (loading) {
        loading.setAttribute('role', 'alert');
        loading.setAttribute('aria-label', 'EnglishPod failed to load');
        loading.innerHTML = '';
        const box = document.createElement('div');
        box.style.cssText = 'text-align:center;padding:24px;max-width:340px;';
        const title = document.createElement('p');
        title.textContent = 'EnglishPod could not load.';
        title.style.cssText = 'margin:0 0 16px;font:600 16px system-ui;';
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.textContent = 'Retry';
        btn.addEventListener('click', () => window.location.reload());
        box.appendChild(title);
        box.appendChild(btn);
        loading.appendChild(box);
      }
    }
  }
});
