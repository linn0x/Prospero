#!/bin/zsh
# Makes dist/mac/Prospero.app: the app as it is installed, with the daemon in it.
#   scripts/package.sh [--skip-daemon]
# SIGN_IDENTITY names the certificate; without it the first Apple Development
# one of this Mac is used. An ad-hoc signature ("-") makes macOS ask for every
# permission again after each build. APP_ID is for tests: an app with the id of
# the installed one shares its window positions.
set -e
cd "${0:A:h}/.."
ROOT=${PWD:h:h} OUT=${OUT:-$ROOT/dist/mac} VERSION=${VERSION:-0.1.0} APP_ID=${APP_ID:-ai.prospero.desktop}
IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' | head -1)}
[[ -n $IDENTITY ]] || { echo "No certificate to sign with; set SIGN_IDENTITY." >&2; exit 1; }
typeset -A TOOLS=(prosperod-rs ai.prospero.daemon.rust prospero ai.prospero.cli prospero-execution-host ai.prospero.execution-host prospero-budget-host ai.prospero.budget-host)

[[ $1 == --skip-daemon ]] || (cd $ROOT && cargo build --release -p prosperod-rs --locked)
for tool in ${(k)TOOLS}; do [[ -x $ROOT/target/release/$tool ]] || { echo "Missing $ROOT/target/release/$tool" >&2; exit 1; }; done
SIGN_IDENTITY=- scripts/build-app.sh >/dev/null

APP=$OUT/Prospero.app
mkdir -p $OUT
rm -rf $APP
cp -R .build/ProsperoDev.app $APP
R=$APP/Contents/Resources
mkdir $R/runtime
for tool in ${(k)TOOLS}; do cp $ROOT/target/release/$tool $R/runtime/; done
cp scripts/install-daemon.sh $R/runtime/
cp Resources/AppIcon.icns $R/

P=$APP/Contents/Info.plist
set_key() { plutil -replace $1 $2 $3 $P; }
set_key CFBundleIdentifier -string $APP_ID
set_key CFBundleName -string Prospero
set_key CFBundleDisplayName -string Prospero
set_key CFBundleIconFile -string AppIcon.icns
set_key CFBundleShortVersionString -string $VERSION
set_key CFBundleVersion -string $VERSION.$(git rev-list --count HEAD)
set_key LSApplicationCategoryType -string public.app-category.developer-tools
set_key NSBonjourServices -array
plutil -insert NSBonjourServices.0 -string _prospero._tcp $P
set_key NSLocalNetworkUsageDescription -string "Prospero 在本地网络上接受来自你手机的直连，并连接你已配对的其他电脑。 Prospero accepts your phone and connects to computers that you have paired."
set_key NSAppleEventsUsageDescription -string "Prospero 及其托管的终端与 Code Agent 需要发送 Apple Events 以执行系统自动化操作。"
for place in Downloads:下载 Desktop:桌面 Documents:文稿; do
  set_key NS${place%%:*}FolderUsageDescription -string "Prospero 及其托管的终端与 Code Agent 需要访问${place##*:}文件夹中的文件。"
done

# From the inside out: the app's signature covers what is in it.
sign() { codesign --force --sign $IDENTITY --timestamp=none --options runtime --entitlements Resources/entitlements.mac.plist "$@"; }
for tool id in ${(kv)TOOLS}; do sign --identifier $id $R/runtime/$tool; done
sign $APP
codesign --verify --deep --strict $APP
echo $APP
