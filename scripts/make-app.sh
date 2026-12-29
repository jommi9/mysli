#!/bin/bash
# Build Mysli.app, with its icon.
#
#   scripts/make-app.sh              build .build/Mysli.app
#   scripts/make-app.sh --install    build, then put it in ~/Applications and
#                                    link ~/.local/bin/mysli to it
#   scripts/make-app.sh --icon-only  give the installed app this repo's icon
#                                    and keep the build it already has
#
# The app is signed ad hoc, so macOS sees every changed bundle as a new app
# and asks for microphone, system audio and calendar access again. Installing
# needs mysli to be quit first, so a recording is never cut off.
set -euo pipefail
cd "$(dirname "$0")/.."

bundle_id=com.jommi9.mysli
installed="${MYSLI_APP:-$HOME/Applications/Mysli.app}"
built=.build/Mysli.app
mode="${1:-build}"

case "$mode" in
build | --install | --icon-only) ;;
*)
    echo "usage: scripts/make-app.sh [--install | --icon-only]" >&2
    exit 64
    ;;
esac

require_quit() {
    if pgrep -f "^$installed/Contents/MacOS/mysli" >/dev/null; then
        echo "mysli is running. Quit it (menu bar feather → Quit), then run this again." >&2
        exit 1
    fi
}

add_icon_and_sign() {
    mkdir -p "$1/Contents/Resources"
    cp Resources/Mysli.icns "$1/Contents/Resources/Mysli.icns"
    plutil -replace CFBundleIconFile -string Mysli "$1/Contents/Info.plist"
    codesign --force --sign - --identifier "$bundle_id" "$1"
    codesign --verify --strict "$1"
}

# Swap the finished bundle in whole, so a failure leaves the old app in place.
install_app() {
    require_quit
    mkdir -p "$(dirname "$installed")"
    rm -rf "$installed.new"
    ditto "$1" "$installed.new"
    rm -rf "$installed"
    mv "$installed.new" "$installed"
    # macOS keeps showing the old icon unless the app's date changes and it's
    # registered again.
    touch "$installed"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$installed"
    echo "✓ $installed"
}

if [ "$mode" = --icon-only ]; then
    [ -d "$installed" ] || { echo "no app at $installed; use --install" >&2; exit 1; }
    require_quit
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    ditto "$installed" "$work/Mysli.app"
    add_icon_and_sign "$work/Mysli.app"
    install_app "$work/Mysli.app"
    exit
fi

if [ "$mode" = --install ]; then require_quit; fi

swift build -c release
rm -rf "$built"
mkdir -p "$built/Contents/MacOS"
cp .build/release/mysli "$built/Contents/MacOS/mysli"

# The repo's Info.plist is the one embedded in the bare binary; an app needs
# a few more keys.
plist="$built/Contents/Info.plist"
cp Sources/mysli/Info.plist "$plist"
plutil -replace CFBundleDisplayName -string mysli "$plist"
plutil -replace CFBundleExecutable -string mysli "$plist"
plutil -replace CFBundlePackageType -string APPL "$plist"
plutil -replace CFBundleShortVersionString -string 1.0 "$plist"
plutil -replace CFBundleVersion -string 1 "$plist"
plutil -replace LSMinimumSystemVersion -string 15.0 "$plist"
plutil -replace LSUIElement -bool true "$plist"
plutil -replace NSHighResolutionCapable -bool true "$plist"
add_icon_and_sign "$built"
echo "✓ $built"

if [ "$mode" = --install ]; then
    install_app "$built"
    mkdir -p "$HOME/.local/bin"
    ln -sf "$installed/Contents/MacOS/mysli" "$HOME/.local/bin/mysli"
    echo "✓ $HOME/.local/bin/mysli"
fi
