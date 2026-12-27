#!/usr/bin/env bash
# Public, isolated release-preview build. No credentials or user/session data.
set -euo pipefail
unset CDPATH
cd "$GITHUB_WORKSPACE"
test "$GITHUB_REPOSITORY" = Dezijer/telegram-loom-android-build
test "$GITHUB_EVENT_NAME" = workflow_dispatch
test "$(uname -sm)" = "Linux x86_64"
qa="$GITHUB_WORKSPACE/recipe/qa/android-r4"
app="$GITHUB_WORKSPACE/app"
evidence="$RUNNER_TEMP/android-r4-evidence"
delivery="$GITHUB_WORKSPACE/public-apk"
mkdir -p "$evidence"
test ! -e "$delivery"
export GIT_TERMINAL_PROMPT=0
unset TELEGRAM_API_ID TELEGRAM_API_HASH SAMPLE_ACCOUNT LOOM_ANDROID LOOM_ANDROID_HOST LOOM_HOST_LIBRARY LOOM_PLATFORM_SERVICES CLIENT_CALLS_LIBRARY CLIENT_NATIVE_LIBRARY VOICE_OPUS_LIBRARY SKIP_SWIFT PRODUCTS SWIFT_RUNTIME
# Do not modify a user's workstation or delete unrelated data. This is the disposable runner's free-space gate.
space() { local available; available="$(df -Pk "$GITHUB_WORKSPACE" | awk 'NR==2 {print $4}')"; test "$available" -ge "$(($1 * 1024 * 1024))" || { echo "Insufficient free runner disk; need $1 GiB at this stage" >&2; exit 1; }; }
df -h; free -h
space 35
test "$(nproc)" -ge 4
test "$(awk '/MemTotal/ {print $2}' /proc/meminfo)" -ge 14000000

# Source pins were verified against the public GitHub contents API. Never fetch the private iOS gitlink.
python3 -B - "$qa/pins.json" "$app" <<'PY'
import json, pathlib, subprocess, sys
p=json.loads(pathlib.Path(sys.argv[1]).read_text());app=pathlib.Path(sys.argv[2])
def git(*args): return subprocess.check_output(["git","-C",str(app),*args],text=True).strip()
assert git("rev-parse","HEAD")==p["app"]
assert git("rev-parse","HEAD:submodules/telegram-ios")==p["unavailable_private_ios_gitlink"]
for path,pin in p["gitlinks"].items(): assert git("rev-parse","HEAD:"+path)==pin,(path,pin)
PY
git -C "$app" -c url.https://github.com/.insteadOf=git@github.com: submodule update --init -- packages/Loom third-party/widget-sandbox submodules/tlottie submodules/tg_owt submodules/tgcalls submodules/libprisma submodules/tinyasr
git clone --filter=blob:none --single-branch --branch loom-macos-pin https://github.com/TelegramMessenger/Telegram-iOS.git "$app/submodules/telegram-ios"
git -C "$app/submodules/telegram-ios" checkout --detach d97259c9d03100d284a1a1fe1da3428795872cfc
git -C "$app/submodules/telegram-ios" -c url.https://github.com/.insteadOf=git@github.com: submodule update --init -- third-party/mtproto-engine third-party/td/td
python3 -B - "$qa/pins.json" "$app" <<'PY'
import json,pathlib,subprocess,sys
p=json.loads(pathlib.Path(sys.argv[1]).read_text());app=pathlib.Path(sys.argv[2]);ios=app/"submodules/telegram-ios"
def git(folder,*args):return subprocess.check_output(["git","-C",str(folder),*args],text=True).strip()
for path,pin in p["gitlinks"].items():
 assert git(app/path,"rev-parse","HEAD")==pin and not git(app/path,"status","--porcelain","--ignore-submodules=all"),path
 print(path,pin)
assert git(ios,"rev-parse","HEAD")==p["documented_public_ios_alternate"]
for path,pin in p["ios_nested_gitlinks"].items():
 assert git(ios,"rev-parse","HEAD:"+path)==pin and git(ios/path,"rev-parse","HEAD")==pin and not git(ios/path,"status","--porcelain","--ignore-submodules=all"),path
 print(path,pin)
assert not git(ios,"status","--porcelain","--ignore-submodules=all")
PY
# The public app gitlink is still four commits before the accepted keyboard change.
# Use ONLY the exact accepted official upstream fast-forward and verify the original gitlink.
read -r loom_link loom_selected loom_advance < <(python3 -B - "$qa/pins.json" <<'PINS'
import json,sys
p=json.load(open(sys.argv[1]));print(p['gitlinks']['packages/Loom'],p['selected_loom'],p['loom_advance_commits'])
PINS
)
loom_dir="$app/packages/Loom"
test "$(git -C "$loom_dir" rev-parse HEAD)" = "$loom_link"
git -C "$loom_dir" cat-file -e "$loom_selected^{commit}" || git -C "$loom_dir" -c url.https://github.com/.insteadOf=git@github.com: fetch --no-tags origin "$loom_selected"
git -C "$loom_dir" merge-base --is-ancestor "$loom_link" "$loom_selected"
test "$(git -C "$loom_dir" rev-list --count "$loom_link..$loom_selected")" = "$loom_advance"
git -C "$loom_dir" checkout --detach "$loom_selected"
test "$(git -C "$loom_dir" rev-parse HEAD)" = "$loom_selected"
python3 -B "$qa/verify.py" source "$app" pre
cp "$app/packages/TelegramHost/Android/build.sh" "$evidence/stock-build.sh"

# Toolchain matches the prior successful R2 native release run; downloads from official distributors.
space 30
sudo apt-get update
sudo apt-get install -y --no-install-recommends ca-certificates curl git python3 clang-18 lld-18 llvm-18 cmake ninja-build meson nasm gperf make perl pkg-config gcc g++ build-essential unzip zip xz-utils zstd gnupg2 binutils libc6-dev libcurl4-openssl-dev libedit2 libgcc-13-dev libpython3-dev libsqlite3-0 libstdc++-13-dev libxml2-dev libncurses-dev libz3-dev tzdata libasound2-dev libssl-dev libzstd-dev libclang-dev openjdk-21-jdk-headless imagemagick
work="$RUNNER_TEMP/android-r4-tools";mkdir -p "$work/swift" "$work/gnupg";chmod 700 "$work/gnupg"
export GNUPGHOME="$work/gnupg"
base='https://download.swift.org/swift-6.4.4-release/ubuntu2404/swift-6.4.4-RELEASE/swift-6.4.4-RELEASE-ubuntu24.04.tar.gz'
key='52BB7E3DE28A71BE22EC05FFEF80A866B47A981F'
curl --proto '=https' --tlsv1.2 -fsSL --retry 2 "$base" -o "$work/swift.tar.gz"
curl --proto '=https' --tlsv1.2 -fsSL --retry 2 "$base.sig" -o "$work/swift.tar.gz.sig"
printf '%s  %s\n%s  %s\n' 'd43c5cd756284117b617ffc7a2bfa262073c2777eb13c26ef5f2fc68b6e28ef6' "$work/swift.tar.gz" 'c108c4bb93bdf810e096484cc5a3a07179ecbf53c825c4d1c059d9dd38926719' "$work/swift.tar.gz.sig" | sha256sum -c -
gpg --batch --keyserver keyserver.ubuntu.com --recv-keys "$key"
gpg --batch --status-fd 1 --verify "$work/swift.tar.gz.sig" "$work/swift.tar.gz" > "$evidence/swift-signature.log"
python3 -B - "$evidence/swift-signature.log" <<'PY'
from pathlib import Path
import sys
key="52BB7E3DE28A71BE22EC05FFEF80A866B47A981F"
rows=[l.split() for l in Path(sys.argv[1]).read_text().splitlines() if l.startswith("[GNUPG:] VALIDSIG ")]
assert len(rows)==1 and (rows[0][2]==key or rows[0][-1]==key)
PY
tar -xzf "$work/swift.tar.gz" --strip-components=1 -C "$work/swift"
rm "$work/swift.tar.gz" "$work/swift.tar.gz.sig"
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
export PATH="$work/swift/usr/bin:$JAVA_HOME/bin:$HOME/.cargo/bin:$PATH"
swift --version | tee "$evidence/swift.log";grep -q '^Swift version 6[.]4[.]4' "$evidence/swift.log"
"$JAVA_HOME/bin/javac" -version
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"
sdkmanager="$(command -v sdkmanager || true)"; [[ -n "$sdkmanager" ]] || sdkmanager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
test -x "$sdkmanager"
# Use existing runner-approved SDK license availability; fail rather than automatically accepting legal terms.
"$sdkmanager" --sdk_root="$ANDROID_HOME" --install 'platforms;android-36' 'build-tools;36.0.0' 'ndk;30.0.16248370' 'ndk;27.3.13750724' 'platform-tools' </dev/null
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/30.0.16248370"
grep -Eq '^Pkg[.]Revision[[:space:]]*=[[:space:]]*30[.]0[.]16248370$' "$ANDROID_NDK_HOME/source.properties"
grep -Eq '^Pkg[.]Revision[[:space:]]*=[[:space:]]*36[.]0[.]0$' "$ANDROID_HOME/build-tools/36.0.0/source.properties"
grep -Eq '^AndroidVersion[.]ApiLevel[[:space:]]*=[[:space:]]*36$' "$ANDROID_HOME/platforms/android-36/source.properties"
export PATH="$ANDROID_HOME/build-tools/36.0.0:$ANDROID_HOME/platform-tools:$PATH"
ndk="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64"
test -x "$ndk/bin/llvm-readelf"
# R3 used Swift SDK NDK 27.3 for C compilation. Fail on a recurrence now, not halfway through the full build.
swift_ndk="$ANDROID_HOME/ndk/27.3.13750724"
grep -Eq '^Pkg[.]Revision[[:space:]]*=[[:space:]]*27[.]3[.]13750724$' "$swift_ndk/source.properties"
crash="$app/packages/FeatureScreensUI/Sources/CrashSignalMarker"
for one in "$swift_ndk" "$ANDROID_NDK_HOME"; do
    clang="$one/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android28-clang"
    test -x "$clang"
    "$clang" -fsyntax-only -Werror=implicit-function-declaration -I "$crash/include" "$crash/CrashReportLinux.c"
done
printf '%s\n' 'CrashReportLinux.c Android API28 syntax passed on NDK 27.3 and 30.' > "$evidence/crash-c-preflight.txt"
swift sdk install 'https://download.swift.org/swift-6.4.4-release/android-sdk/swift-6.4.4-RELEASE/swift-6.4.4-RELEASE_android.artifactbundle.tar.gz' --checksum 02cbb6152920de71709c135d21e4b6797ee136825f834ed68396246f4a20f770
swift sdk list > "$evidence/swift-sdk-list.log"
grep -Fxq 'swift-6.4.4-RELEASE_android' "$evidence/swift-sdk-list.log"
runtime_root="${XDG_CONFIG_HOME:+$XDG_CONFIG_HOME/swiftpm}";runtime_root="${runtime_root:-$HOME/.swiftpm}/swift-sdks"
export SWIFT_RUNTIME="$runtime_root/swift-6.4.4-RELEASE_android.artifactbundle/swift-android/swift-resources/usr/lib/swift-aarch64/android"
test -f "$SWIFT_RUNTIME/libswiftCore.so"
rustup toolchain install 1.100.0 --profile minimal --no-self-update
rustup target add aarch64-linux-android --toolchain 1.100.0
cargo +1.100.0 install cargo-ndk --version 4.1.2 --locked --root "$work/cargo-ndk"
export PATH="$work/cargo-ndk/bin:$PATH" RUSTUP_TOOLCHAIN=1.100.0
rustc --version | grep -q '^rustc 1[.]100[.]0 '
cargo ndk --version | grep -q '4[.]1[.]2'
prod_path="$HOME/.cargo/bin:$JAVA_HOME/bin:$ANDROID_HOME/build-tools/36.0.0:$PATH"
test "$(readlink -f "$(PATH="$prod_path" command -v cargo-ndk)")" = "$(readlink -f "$work/cargo-ndk/bin/cargo-ndk")"
df -h; free -h
space 25

# Verify the readable host-only compatibility patch; no source edits to selected Loom.
printf 'd954ead42f2779e2a54c577f3e9a7d6ab5b66826700d4541bba1e0c764273385  %s\n9dac9f0e007cb27376642d2df1ac3dd35535a13895b180c1915b4135ffa1c857  %s\n' "$qa/linux-host-compatibility.patch" "$qa/test_build.py" | sha256sum -c -
export TELEGRAM_ENGINE="$GITHUB_WORKSPACE/engine" LOOM_PORTABLE=1
export LOOM_ANDROID_HOST="$app/packages/Loom/Devkit/android/target/aarch64-linux-android/release"
python3 -B "$app/tools/engine/stage.py" "$TELEGRAM_ENGINE"
test -f "$TELEGRAM_ENGINE/Package.swift";test -f "$TELEGRAM_ENGINE/native/Cargo.toml"
manifest() {
    local mode="$1" phase="$2" repo="$3" target="$4"
    if [[ "$mode" == linux ]]; then
        env -u LOOM_ANDROID_HOST swift package --package-path "$target" dump-package > "$evidence/$phase-$mode-$repo.json"
    else
        swift package --package-path "$target" dump-package > "$evidence/$phase-$mode-$repo.json"
    fi
}
for mode in android linux; do
    manifest "$mode" stock app "$app/packages/TelegramHost"
    manifest "$mode" stock loom "$app/packages/Loom/Devkit/desktop"
done
git -C "$app" apply --check "$qa/linux-host-compatibility.patch"
git -C "$app" apply --index "$qa/linux-host-compatibility.patch"
python3 -B "$qa/verify.py" source "$app" post
for mode in android linux; do manifest "$mode" candidate app "$app/packages/TelegramHost"; done
python3 -B "$qa/verify.py" graph "$evidence"
# Actual original icon + controlled host tool boundaries; these are not real APK tests.
ANDROID_BUILD_TEST_SCRIPT="$app/packages/TelegramHost/Android/build.sh" ANDROID_BUILD_TEST_ICON="$app/Telegram-Mac/Assets.xcassets/AppIcon.appiconset/Logo_512.png" python3 -B "$qa/test_build.py"
space 18

# Fresh optimized native build: no --sample overlay, no packaging-only mode, no account inputs.
scratch="$RUNNER_TEMP/telegram-android-release-r4"
test ! -e "$scratch"; test ! -e "$LOOM_ANDROID_HOST/libloomhost.so"
unset TELEGRAM_API_ID TELEGRAM_API_HASH SAMPLE_ACCOUNT PRODUCTS SKIP_SWIFT
export CLIENT_NATIVE_LIBRARY="$TELEGRAM_ENGINE/native/target/aarch64-linux-android/release"
CONFIGURATION=release JOBS=3 ENGINE="$TELEGRAM_ENGINE" SCRATCH="$scratch" bash "$app/packages/TelegramHost/Android/build.sh"
apk="$scratch/TelegramAndroid.apk";test -s "$apk"
swift build --package-path "$app/packages/TelegramHost" --scratch-path "$scratch/swift" --swift-sdk swift-6.4.4-RELEASE_android --triple aarch64-unknown-linux-android28 --toolset "$app/packages/TelegramHost/Android/toolset.json" -c release --product Telegram --show-bin-path > "$evidence/actual-products.log"
products="$(cat "$evidence/actual-products.log")"
"$ANDROID_HOME/build-tools/36.0.0/apksigner" verify --verbose --print-certs "$apk" > "$evidence/apksigner.log"
"$ANDROID_HOME/build-tools/36.0.0/zipalign" -c -p 4 "$apk" > "$evidence/zipalign.log"
"$ANDROID_HOME/build-tools/36.0.0/aapt2" dump badging "$apk" > "$evidence/apk-badging.log"
python3 -B - "$evidence/apk-badging.log" <<'PY'
import re,sys
from pathlib import Path
rows=Path(sys.argv[1]).read_text().splitlines()
def one(prefix):
    got=[l for l in rows if l.startswith(prefix)];assert len(got)==1,(prefix,got);return got[0]
assert re.search(r"^package: name='org\.telegram\.loom\.preview' versionCode='1' versionName='0\.1'( |$)",one("package:"))
assert one("minSdkVersion:")=="minSdkVersion:'28'"
assert one("targetSdkVersion:")=="targetSdkVersion:'36'"
assert one("native-code:")=="native-code: 'arm64-v8a'"
PY
python3 -B "$qa/verify.py" apk "$apk" "$scratch" "$products" "$evidence"
python3 -B "$qa/verify.py" source "$app" post
# Upload only the actual verified APK, public source identifiers and sanitized receipts.
mkdir "$delivery"
cp "$apk" "$delivery/TelegramAndroid.apk"
cp "$qa/pins.json" "$qa/manifest.json" "$evidence/release-build-receipt.json" "$evidence/manifest-graph-receipt.json" "$evidence/crash-c-preflight.txt" "$delivery/"
grep -E '^Verified using|^Signer #1 certificate (DN|SHA-256 digest):' "$evidence/apksigner.log" > "$delivery/public-signature-receipt.txt"
(cd "$delivery"; sha256sum TelegramAndroid.apk > SHA256SUMS)
printf '%s\n' 'Android ARM64 optimized Release preview. Debug signing and debuggable manifest. Official app #4558 and accepted Loom #4080 keyboard fix included via the recorded four-commit fast-forward from app gitlink; not a device test. No API ID/hash, so sign-in unavailable. Public APK, not official production distribution. Re-login/update compatibility not claimed.' > "$delivery/BUILD-SCOPE.txt"
df -h
