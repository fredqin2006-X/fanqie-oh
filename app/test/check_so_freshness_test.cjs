// Existing regressions for direct checked-in core consumption.
// Run with: node --test test/check_so_freshness_test.cjs
'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {
  parseArgs,
  resolveCore,
  stageAndroid,
  hostLibrary,
} = require('../scripts/prepare_core.cjs');

function fixture(run) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'core-release-'));
  const directory = path.join(root, 'prebuilt', 'core');
  fs.mkdirSync(directory, { recursive: true });
  const appVersion = '1.0.207+212';
  fs.writeFileSync(path.join(root, 'pubspec.yaml'), `version: ${appVersion}\n`);
  const core = resolveCore(root);
  for (const { platform, file } of core.artifacts) {
    fs.writeFileSync(path.join(directory, file), platform);
  }
  try {
    run({ root, directory, core, appVersion });
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}

test('all nine library paths are resolved without sidecar files', () =>
  fixture(({ directory, core }) => {
    assert.equal(core.artifacts.length, 9);
    assert.equal(fs.readdirSync(directory).length, 9);
    assert.ok(!fs.existsSync(path.join(directory, 'manifest.json')));
    assert.ok(!fs.existsSync(path.join(directory, 'SHA256SUMS')));
  }));

test('Android staging copies current library bytes directly', () =>
  fixture(({ root, directory, core }) => {
    const bytes = Buffer.from('replacement library');
    fs.writeFileSync(path.join(directory, core.artifacts[0].file), bytes);
    stageAndroid(root, core);
    assert.deepEqual(
      fs.readFileSync(
        path.join(
          root,
          'android/app/src/main/jniLibs/arm64-v8a/libfqapi_core.so',
        ),
      ),
      bytes,
    );
  }));

test('unrelated sidecar contents do not intercept direct staging', () =>
  fixture(({ root, directory, core }) => {
    fs.writeFileSync(path.join(directory, 'manifest.json'), 'obsolete');
    fs.writeFileSync(path.join(directory, 'SHA256SUMS'), 'obsolete');
    stageAndroid(root, resolveCore(root));
    assert.deepEqual(
      fs.readFileSync(
        path.join(
          root,
          'android/app/src/main/jniLibs/arm64-v8a/libfqapi_core.so',
        ),
      ),
      fs.readFileSync(path.join(directory, core.artifacts[0].file)),
    );
  }));

test('library filenames follow the unchanged App version', () =>
  fixture(({ core, appVersion }) => {
    assert.equal(core.appVersion, appVersion);
    for (const artifact of core.artifacts) {
      assert.ok(artifact.file.startsWith(`fqapi_core-${appVersion}-`));
    }
  }));

test('a missing Android input fails the actual copy', () =>
  fixture(({ root, directory, core }) => {
    fs.unlinkSync(path.join(directory, core.artifacts[0].file));
    assert.throws(() => stageAndroid(root, core), /ENOENT/);
  }));

test('obsolete freshness and checksum options are not supported', () => {
  for (const args of [
    ['--allow-missing'],
    ['--since', 'HEAD'],
    ['core.so'],
    ['--expect-sha256', '0'.repeat(64)],
  ]) {
    assert.throws(() => parseArgs(args), /unknown option/);
  }
});

test('the fixed platform mapping has nine unique files with native extensions', () =>
  fixture(({ core }) => {
    assert.deepEqual(
      core.artifacts.map(({ platform }) => platform),
      [
        'android-arm64',
        'android-armv7',
        'windows-x64',
        'linux-x86_64',
        'macos-arm64',
        'macos-x86_64',
        'ios-arm64',
        'ios-sim-arm64',
        'ios-sim-x86_64',
      ],
    );
    assert.deepEqual(
      core.artifacts.map(({ file }) => path.extname(file)),
      ['.so', '.so', '.dll', '.so', '.dylib', '.dylib', '.a', '.a', '.a'],
    );
    assert.equal(new Set(core.artifacts.map(({ file }) => file)).size, 9);
  }));

test('staging and host resolution are explicit mutually exclusive operations', () => {
  assert.deepEqual(parseArgs([]), { stageAndroid: false, hostLibrary: false });
  assert.deepEqual(parseArgs(['--stage-android']), {
    stageAndroid: true,
    hostLibrary: false,
  });
  assert.deepEqual(parseArgs(['--host-library']), {
    stageAndroid: false,
    hostLibrary: true,
  });
  assert.throws(
    () => parseArgs(['--stage-android', '--host-library']),
    /cannot be combined/,
  );
});

test('unknown options are refused instead of silently ignored', () => {
  assert.throws(() => parseArgs(['--force']), /unknown option/);
});

test('the App version is required to select filenames', () =>
  fixture(({ root }) => {
    fs.writeFileSync(path.join(root, 'pubspec.yaml'), 'name: fqapp\n');
    assert.throws(() => resolveCore(root), /missing App version/);
  }));

test('Android staging and host selection use only their platform binaries', () =>
  fixture(({ root, directory, core }) => {
    for (const artifact of core.artifacts.slice(2))
      fs.unlinkSync(path.join(directory, artifact.file));
    stageAndroid(root, core);
    for (const [platform, abi] of [
      ['android-arm64', 'arm64-v8a'],
      ['android-armv7', 'armeabi-v7a'],
    ]) {
      assert.equal(
        fs.readFileSync(
          path.join(
            root,
            'android/app/src/main/jniLibs',
            abi,
            'libfqapi_core.so',
          ),
          'utf8',
        ),
        platform,
      );
    }
    for (const [platform, arch, name] of [
      ['win32', 'x64', 'windows-x64.dll'],
      ['linux', 'x64', 'linux-x86_64.so'],
      ['darwin', 'arm64', 'macos-arm64.dylib'],
      ['darwin', 'x64', 'macos-x86_64.dylib'],
    ]) {
      assert.ok(hostLibrary(core, platform, arch).endsWith(name));
    }
    assert.throws(
      () => hostLibrary(core, 'linux', 'arm64'),
      /no checked-in core/,
    );
  }));
