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
    requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
  }, {once: true});
});

_flutter.loader.load({
  onEntrypointLoaded: async engineInitializer => {
    try {
      const appRunner = await engineInitializer.initializeEngine();
      await appRunner.runApp();
      await firstFrame;
      document.getElementById('loading')?.remove();
      window.englishpodBootComplete = true;
      window.epFrameReady?.();
    } catch (error) {
      window.englishpodBootError = String(error);
      console.error('EnglishPod bootstrap failed', error);
      const loading = document.getElementById('loading');
      if (loading) {
        const retry = document.createElement('button');
        retry.textContent = 'Couldn’t open · Retry';
        retry.onclick = () => window.location.reload();
        loading.replaceChildren(retry);
      }
    }
  }
});
