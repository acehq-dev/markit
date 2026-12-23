// Copies markit's native sources and built libraries into vendor/, where the
// Gradle project and the podspec look for them. Run scripts/build-android.sh
// and scripts/build-ios.sh first; a platform that was not built is left out.
import { cpSync, existsSync, mkdirSync, readdirSync, rmSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = join(dirname(fileURLToPath(import.meta.url)), '..');
const platforms = join(here, '..');
const vendor = join(here, 'vendor');

function copy(from, to, keep = () => true) {
  cpSync(from, to, { recursive: true, filter: (path) => keep(path) });
}

const android = join(platforms, 'android/markit');
if (existsSync(join(android, 'src/main/jniLibs/arm64-v8a/libmarkit_ffi.so'))) {
  const to = join(vendor, 'android');
  rmSync(to, { recursive: true, force: true });
  mkdirSync(to, { recursive: true });
  // The scrolling page and its recycler are of no use in a React Native list.
  const unused = ['MarkitView.kt', 'RowsPane.kt'];
  copy(join(android, 'src/main/java'), join(to, 'java'), (path) => !unused.some((name) => path.endsWith(name)));
  copy(join(android, 'src/main/jniLibs'), join(to, 'jniLibs'));
  copy(join(android, 'consumer-rules.pro'), join(to, 'consumer-rules.pro'));
} else console.warn('No Android library: run scripts/build-android.sh');

const ios = join(platforms, 'ios');
if (existsSync(join(ios, 'Artifacts/MarkitCore.xcframework'))) {
  const to = join(vendor, 'ios');
  rmSync(to, { recursive: true, force: true });
  mkdirSync(to, { recursive: true });
  copy(join(ios, 'Sources/Markit'), join(to, 'Sources'), (path) => !path.endsWith('Licenses'));
  copy(join(ios, 'Artifacts/MarkitCore.xcframework'), join(to, 'MarkitCore.xcframework'));
} else console.warn('No iOS framework: run scripts/build-ios.sh');

const root = join(platforms, '..');
rmSync(join(here, 'licenses'), { recursive: true, force: true });
copy(join(root, 'licenses'), join(here, 'licenses'));
cpSync(join(root, 'LICENSE'), join(here, 'licenses/LICENSE'));
cpSync(join(root, 'THIRD_PARTY_NOTICES.md'), join(here, 'licenses/THIRD_PARTY_NOTICES.md'));
console.log(`vendor: ${readdirSync(vendor).join(', ')}`);
