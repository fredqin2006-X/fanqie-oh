// Guards for the precompiled core integration and retained shell build gates.
// Run with: node --test test/build_rust_backend_scripts_test.cjs

'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');

const appDir = path.resolve(__dirname, '..');
const scriptsDir = path.join(appDir, 'scripts');

function readScript(name) {
  return fs.readFileSync(path.join(scriptsDir, name), 'utf8');
}

test('source-core build entry points are retired on every platform', () => {
  for (const name of [
    'build_rust_backend.ps1',
    'build_rust_backend.sh',
    'build_rust_ios.sh',
    'build_backend.ps1',
    'build_backend.sh',
  ]) {
    assert.ok(
      !fs.existsSync(path.join(scriptsDir, name)),
      `${name} must remain retired`,
    );
  }
  assert.ok(fs.existsSync(path.join(scriptsDir, 'prepare_core.cjs')));
});

test('the App dependency and generated Dart bridge pin the same FRB version', () => {
  const pubspec = fs.readFileSync(path.join(appDir, 'pubspec.yaml'), 'utf8');
  const dependency = /^\s+flutter_rust_bridge:\s*([0-9.]+)\s*$/m.exec(pubspec);
  assert.ok(dependency, 'pubspec must pin the exact FRB runtime version');
  const generated = fs.readFileSync(
    path.join(appDir, 'lib/src/rust/frb_generated.dart'),
    'utf8',
  );
  assert.ok(
    generated.includes(`String get codegenVersion => '${dependency[1]}'`),
  );
});

test('Android staging retains both ABIs and the 16 KiB alignment gate', () => {
  const guard = readScript('prepare_core.cjs');
  for (const token of [
    'android-arm64',
    'android-armv7',
    'libfqapi_core.so',
    'jniLibs',
    'arm64-v8a',
    'armeabi-v7a',
  ])
    assert.ok(guard.includes(token), token);
  const workflow = fs.readFileSync(
    path.join(appDir, '.github/workflows/android-apk.yml'),
    'utf8',
  );
  assert.ok(workflow.includes("NDK_VERSION: '28.2.13676358'"));
  assert.ok(workflow.includes('node scripts/check_native_alignment.cjs "$so"'));
  assert.ok(
    workflow.indexOf('prepare_core.cjs --stage-android') <
      workflow.indexOf('node scripts/check_native_alignment.cjs "$so"'),
  );
});

test('the APK workflow stages and verifies both ABIs', () => {
  const workflow = fs.readFileSync(
    path.join(appDir, '.github/workflows/android-apk.yml'),
    'utf8',
  );
  assert.ok(workflow.includes('node scripts/prepare_core.cjs --stage-android'));
  assert.ok(workflow.includes('for abi in arm64-v8a armeabi-v7a; do'));
  assert.ok(workflow.includes('--split-per-abi'));
  assert.ok(workflow.includes('app-$abi-release.apk'));
  assert.ok(workflow.includes('novel-sound-armv7-'));
});

test('public platform workflows consume checked-in binaries without private access or Rust', () => {
  for (const name of [
    'android-apk.yml',
    'windows.yml',
    'linux.yml',
    'macos.yml',
    'ios.yml',
  ]) {
    const workflow = fs.readFileSync(
      path.join(appDir, '.github/workflows', name),
      'utf8',
    );
    assert.ok(
      workflow.includes('prebuilt/core/**'),
      `${name}: prebuilt changes must trigger CI`,
    );
    assert.ok(
      !/prebuilt\/core\/(?:manifest\.json|SHA256SUMS)|Verify all checked-in core release artifacts/.test(
        workflow,
      ),
      `${name}: no core sidecar verification`,
    );
    assert.ok(
      !/dtolnay\/|Swatinem\/|cargo (?:build|test|fetch|install|clippy)|rustc --|scripts\/build_rust_backend|flutter_rust_bridge_codegen/.test(
        workflow,
      ),
      name,
    );
    assert.ok(
      !/repository:\s*ch6vip\/novel-core|gh release download|GH_TOKEN|CORE_TOKEN/.test(
        workflow,
      ),
      `${name}: no private credentials`,
    );
  }
  assert.ok(!fs.existsSync(path.join(appDir, 'assets/bin')));
  assert.ok(
    !fs
      .readFileSync(path.join(appDir, 'pubspec.yaml'), 'utf8')
      .includes('assets/bin/'),
  );
});

test('the APK verifier expects the Rust core library for both ABIs', () => {
  const verifier = fs.readFileSync(
    path.join(appDir, 'scripts', 'verify_android_apk.py'),
    'utf8',
  );
  assert.ok(verifier.includes('lib/arm64-v8a/libfqapi_core.so'));
  assert.ok(verifier.includes('lib/armeabi-v7a/libfqapi_core.so'));
});

test('APK unsigned classification accepts Gradle output and rejects damaged signatures', () => {
  const python = process.platform === 'win32' ? 'python' : 'python3';
  const result = spawnSync(
    python,
    [
      '-m',
      'unittest',
      'discover',
      '-s',
      'test',
      '-p',
      'verify_android_apk_test.py',
      '-v',
    ],
    {
      cwd: appDir,
      encoding: 'utf8',
      timeout: 30000,
    },
  );
  assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`);
});

test('PowerShell host verification checks native failures before loading the release', () => {
  const source = readScript('run_rust_host_tests.ps1');
  assert.match(
    source,
    /prepare_core\.cjs'[\s\S]*?--host-library[\s\S]*?\$LASTEXITCODE -ne 0/,
  );
  assert.ok(source.includes('$env:FQAPP_RUST_HOST_LIB = $Library'));
  assert.match(
    source,
    /flutter test --no-pub test\/rust_host_integration_test\.dart[\s\S]*?\$LASTEXITCODE -ne 0/,
  );
  assert.ok(!/cargo|SkipBuild|SkipCodegen/.test(source));
});

test('Android preparation directly copies checked-in libraries without a manifest gate', () => {
  const guard = readScript('prepare_core.cjs');
  assert.ok(guard.includes('fs.copyFileSync('));
  assert.ok(guard.includes('pubspec.yaml'));
  assert.ok(!/SHA256SUMS|manifest\.json|sha256|createHash/.test(guard));
  assert.ok(!/git log|mtimeMs|allowMissing|sinceRef/.test(guard));
});

test('the APK workflow fetches tags before the version-monotonicity gate', () => {
  // The gate reads `git tag --list 'v*'`, and actions/checkout defaults to
  // `--depth=1 --no-tags`, which makes that list empty. An empty list is not a
  // failure: the gate then compares against nothing and passes. So the tags
  // must be fetched explicitly, and `fetch-tags: true` is NOT enough -- it
  // still runs under --depth=1, which resolves only tags reachable from the
  // fetched tip (verified: 0 tags after a depth-1 --no-tags clone, 8 after
  // `git fetch --tags`).
  const workflow = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'android-apk.yml'),
    'utf8',
  );
  // Search the parsed step commands, not the raw file: the comment above the
  // step also mentions `git fetch --tags`, so a substring match on the whole
  // document would still pass after the step itself was deleted.
  const commands = workflow
    .split('\n')
    .filter((line) => !line.trimStart().startsWith('#'))
    .join('\n');
  assert.ok(
    commands.includes('git fetch --tags'),
    'the APK workflow must fetch tags; without it the monotonicity gate is dead',
  );
  assert.ok(
    commands.indexOf('git fetch --tags') < commands.indexOf('highest_tag='),
    'tags must be fetched before the gate reads git tag --list',
  );
});

test('the APK workflow shares the Dart gate with a parallel job', () => {
  // flutter test is the single largest step of the run. It needs only the
  // Flutter SDK, so serialising it behind the NDK/Gradle setup wasted
  // wall-clock time. It must stay a FULL run, not a reduced suite.
  const workflow = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'android-apk.yml'),
    'utf8',
  );
  assert.ok(
    /^\s{2}dart-gate:/m.test(workflow),
    'the Dart gate must be its own job so it can run in parallel with apk',
  );
  assert.ok(
    /flutter test --no-pub --concurrency=4 --reporter compact/.test(workflow),
    'the Dart gate must run the full suite on all four cores',
  );
  assert.ok(
    !/flutter analyze --no-pub\n\s+flutter test/.test(workflow),
    'analyze and test must not run inside the apk job again',
  );
});

test('the APK workflow cache paths do not use parse-time env expansion', () => {
  // ${{ env.ANDROID_HOME }} is expanded at PARSE time, but ANDROID_HOME is only
  // injected into the job at RUN time by the runner image. The expression
  // therefore resolved to an empty string and the cache paths became
  // /ndk/<ver> and /cmake/<ver>; actions/cache then refused to save anything
  // ("Path(s) specified in the action for caching do(es) not exist"), so both
  // caches never worked while still costing two steps per run. Verified in run
  // 40123765356: `path: /ndk/28.2.13676358`.
  const workflow = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'android-apk.yml'),
    'utf8',
  );
  // Strip comments first: the explanatory comment above the cache steps also
  // spells out `${{ env.ANDROID_HOME }}`, and matching the whole document would
  // fail on that even when no step actually uses it.
  const spec = workflow
    .split('\n')
    .filter((line) => !line.trimStart().startsWith('#'))
    .join('\n');
  assert.ok(
    !/\$\{\{\s*env\.ANDROID_HOME\s*\}\}/.test(spec),
    'ANDROID_HOME must not be used in ${{ }}: it is empty at parse time',
  );
  assert.ok(
    spec.includes('/usr/local/lib/android/sdk/ndk/'),
    'the NDK cache must use the documented runner image path',
  );
  assert.ok(
    spec.includes('/usr/local/lib/android/sdk/cmake/'),
    'the CMake cache must use the documented runner image path',
  );
});

test('the APK job keeps the measured Gradle worker limits', () => {
  // 4 workers was measured on the real 4-vCPU runner and was slower than 2:
  // release APK compile 220s -> 342s, :app:testDebugUnitTest 66s -> 91s.
  const workflow = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'android-apk.yml'),
    'utf8',
  );
  assert.ok(
    workflow.includes('-Dorg.gradle.workers.max=2'),
    'workers.max=4 regressed the APK build; keep the measured value of 2',
  );
  assert.ok(
    /CMAKE_BUILD_PARALLEL_LEVEL: '2'/.test(workflow),
    'CMAKE_BUILD_PARALLEL_LEVEL=4 regressed the APK build; keep 2',
  );
});

test('workflow path filters are defined once and referenced by anchor', () => {
  // push 和 pull_request 下各抄一份 paths 时，加一条路径要改两处，漏一处就会
  // 变成「PR 跑、master 不跑」，而没有任何测试能发现。两个 workflow 现在都
  // 只在 push 下定义 &anchor，pull_request 用 *anchor 引用。
  const cases = [
    { file: 'android-apk.yml', anchor: 'app_paths' },
    { file: 'windows.yml', anchor: 'windows_paths' },
    { file: 'native-crypto.yml', anchor: 'native_paths' },
  ];
  for (const { file, anchor } of cases) {
    const workflow = fs.readFileSync(
      path.join(appDir, '.github', 'workflows', file),
      'utf8',
    );
    // 用 split 数出现次数而不是正则：模板字符串里写 \b 会变成退格符。
    const definitions = workflow.split(`paths: &${anchor}`).length - 1;
    assert.equal(
      definitions,
      1,
      `${file} must define paths once as &${anchor}`,
    );
    const references = workflow.split(`paths: *${anchor}`).length - 1;
    assert.equal(
      references,
      1,
      `${file} must reference the same list with *${anchor}`,
    );
    assert.ok(
      workflow.indexOf(`&${anchor}`) < workflow.indexOf(`*${anchor}`),
      `${file} must define &${anchor} before referencing it`,
    );
  }
});

test('native-crypto runs the host atempo and resample regressions', () => {
  // test/native_atempo_test.cjs 编译并运行 native/tests 下的宿主驱动；只在
  // 本地跑的话，sp_atempo/sp_resample 的算法回归会在 CI 里悄悄失效。
  const workflow = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'native-crypto.yml'),
    'utf8',
  );
  assert.ok(
    workflow.includes('node --test test/native_atempo_test.cjs'),
    'native-crypto.yml must run test/native_atempo_test.cjs',
  );
});

test('the size budget gate runs in the Dart gate, not the Windows build', () => {
  // 行数预算只读源码，不依赖 Windows 工具链；绑在 windows.yml 上就要排在
  // ffmpeg 下载后面。它必须留在 dart-gate，否则这个门禁会随 Windows job 一起
  // 被跳过或拖慢。
  const apk = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'android-apk.yml'),
    'utf8',
  );
  const dartGate = apk.slice(apk.lastIndexOf('dart-gate:'));
  assert.ok(
    dartGate.includes('bash scripts/check_line_budget.sh'),
    'the dart-gate job must run scripts/check_line_budget.sh',
  );
  const windows = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'windows.yml'),
    'utf8',
  );
  assert.ok(
    !windows.includes('check_line_budget'),
    'the Windows job must not run the size budget again',
  );
});

test('the shell host entry point resolves the library before all real FFI checks', () => {
  const source = readScript('run_rust_host_tests.sh');
  assert.ok(source.includes('set -euo pipefail'));
  assert.ok(source.includes('prepare_core.cjs" --host-library'));
  assert.ok(source.includes('export FQAPP_RUST_HOST_LIB'));
  assert.ok(
    source.includes(
      'flutter test --no-pub test/rust_host_integration_test.dart',
    ),
  );
  assert.ok(source.indexOf('--host-library') < source.indexOf('flutter test'));
  assert.ok(!/cargo|skip-build|skip-codegen|PROFILE_ARGS/.test(source));
});

test('all eleven host FFI cases fail rather than skip a missing release', () => {
  const source = fs.readFileSync(
    path.join(appDir, 'test/rust_host_integration_test.dart'),
    'utf8',
  );
  assert.equal((source.match(/^\s*test\(/gm) || []).length, 11);
  assert.ok(!/skipReason|skip:|rust\/target/.test(source));
  assert.ok(source.includes("File('pubspec.yaml')"));
  assert.ok(!source.includes('prebuilt/core/manifest.json'));
  assert.ok(
    source.includes("reason: 'Missing checked-in host core: $libraryPath'"),
  );
  assert.ok(
    source.includes(
      'await RustLib.init(externalLibrary: ExternalLibrary.open(libraryPath))',
    ),
  );
});

test('public formatting no longer installs or invokes the Rust toolchain', () => {
  const format = readScript('format_all.cjs');
  assert.ok(format.includes("const languages = ['dart', 'javascript']"));
  assert.ok(!/groups\.rust|cargo|rustfmt|all\|dart\|rust/.test(format));
  const workflow = fs.readFileSync(
    path.join(appDir, '.github/workflows/format.yml'),
    'utf8',
  );
  assert.ok(workflow.includes('format_all.sh --check --language javascript'));
  assert.ok(!/dtolnay\/|rustfmt|--language rust/.test(workflow));
});

test('the Windows workflow resolves dependencies against the lockfile', () => {
  // 不带 --enforce-lockfile 时 flutter pub get 会静默改锁文件，CI 测的
  // 就不是仓库里提交的依赖版本了。
  const workflow = fs.readFileSync(
    path.join(appDir, '.github', 'workflows', 'windows.yml'),
    'utf8',
  );
  const commands = workflow
    .split('\n')
    .filter((line) => !line.trimStart().startsWith('#'))
    .join('\n');
  assert.ok(
    /^\s*run: flutter pub get --enforce-lockfile\s*$/m.test(commands),
    'windows.yml must resolve dependencies with --enforce-lockfile',
  );
  assert.ok(
    !/^\s*run: flutter pub get\s*$/m.test(commands),
    'a bare flutter pub get would silently update the lockfile',
  );
});
