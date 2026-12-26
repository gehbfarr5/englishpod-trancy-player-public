import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

test('Harmony build preflight checks the staged Flutter Web bundle offline', t => {
  const root = mkdtempSync(join(tmpdir(), 'ep-web-check-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const app = join(root, 'harmonyos_app');
  const web = join(app, 'entry/src/main/resources/rawfile/flutter_web');
  const script = join(app, 'scripts/check_flutter_web.py');
  for (const dir of [join(root, 'flutter_app'), join(app, 'AppScope'), join(app, 'scripts'), web]) {
    mkdirSync(dir, { recursive: true });
  }
  copyFileSync(new URL('./check_flutter_web.py', import.meta.url), script);
  writeFileSync(join(root, 'flutter_app/pubspec.yaml'), 'version: 1.0.39+40\n');
  writeFileSync(join(app, 'AppScope/app.json5'), JSON.stringify({
    app: { versionName: '1.0.39', versionCode: 40 }
  }));
  const run = () => spawnSync('python3', [script], {
    encoding: 'utf8', env: { ...process.env, FLUTTER_SOURCE_ROOT: root }
  });
  const stage = (version, build) => writeFileSync(join(web, 'version.json'),
    JSON.stringify({ version, build_number: build }));

  assert.match(run().stderr, /version\.json.*\n.*REBUILD_WEB=1/);
  stage('1.0.31', '32');
  const old = run();
  assert.equal(old.status, 1);
  assert.match(old.stderr, /1\.0\.31\+32.*1\.0\.39\+40/);
  stage('1.0.39', '39');
  assert.equal(run().status, 1);
  stage('1.0.39', '40');
  writeFileSync(join(web, 'index.html'), '<html></html>');
  assert.match(run().stderr, /main\.dart\.js/);
  writeFileSync(join(web, 'main.dart.js'), '// fixture');
  const fresh = run();
  assert.equal(fresh.status, 0, fresh.stderr);
  writeFileSync(
    join(web, 'main.dart.js'),
    'const api = "https://43.155.232.185:8888/api/sync/v1"; const audio = "/audio/";'
  );
  assert.equal(run().status, 0, 'sync API base and relative /audio/ root must be allowed');
  writeFileSync(
    join(web, 'main.dart.js'),
    'const audio = "https://43.155.232.185:8888/audio/";'
  );
  const badAudio = run();
  assert.equal(badAudio.status, 1);
  assert.match(badAudio.stderr, /43\.155\.232\.185:8888\/audio\/.*WEB_AUDIO_ROOT=\/audio\//);
  writeFileSync(join(web, 'main.dart.js'), '// fixture');
  writeFileSync(join(root, 'flutter_app/pubspec.yaml'), 'version: 1.0.39+41\n');
  assert.match(run().stderr, /pubspec\.yaml must match AppScope/);
});
