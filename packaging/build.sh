#!/bin/bash
# Run from the checkout with bash packaging/build.sh [directory containing the built app].
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/margin-pkg.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
if [[ $# -gt 0 ]]; then
    app="$1/Margin Study.app"
else
    bash build.sh "$work/product"
    app="$work/product/Margin Study.app"
fi
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == com.local.marginstudy ]]
[[ "$(plutil -extract LSUIElement raw "$plist")" == true ]]
codesign --verify --strict "$app"
lipo "$app/Contents/MacOS/MarginStudy" -verify_arch arm64
mkdir -p "$work/root" Release
ditto --noextattr --norsrc "$app" "$work/root/Margin Study.app"
pkgbuild --analyze --root "$work/root" "$work/components.plist"
for pair in BundleIsRelocatable:false BundleHasStrictIdentifier:true BundleIsVersionChecked:true; do
    plutil -replace "0.${pair%:*}" -bool "${pair#*:}" "$work/components.plist"
done
plutil -replace 0.BundleOverwriteAction -string upgrade "$work/components.plist"
pkgbuild --root "$work/root" --component-plist "$work/components.plist" \
    --install-location /Applications --ownership recommended \
    --identifier com.local.marginstudy.pkg --version "$version" "$work/App.pkg"
cat > "$work/Distribution" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>Margin Study $version</title>
  <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
  <domains enable_anywhere="false" enable_currentUserHome="true" enable_localSystem="false"/>
  <allowed-os-versions><os-version min="14.0"/></allowed-os-versions>
  <welcome file="Welcome.txt"/>
  <conclusion file="Finish.txt"/>
  <choices-outline><line choice="app"/></choices-outline>
  <choice id="app" title="Margin Study" visible="false"><pkg-ref id="com.local.marginstudy.pkg"/></choice>
  <pkg-ref id="com.local.marginstudy.pkg" version="$version">App.pkg</pkg-ref>
</installer-gui-script>
XML
out=Release/Margin-Study-Mac.pkg
productbuild --distribution "$work/Distribution" --resources packaging/resources --package-path "$work" "$work/Release.pkg"
pkgutil --expand-full "$work/Release.pkg" "$work/check"
payload="$work/check/App.pkg/Payload/Margin Study.app"
codesign --verify --strict "$payload"
diff -qr "$app" "$payload"
mv -f "$work/Release.pkg" "$out"
(cd Release && shasum -a 256 Margin-Study-Mac.pkg > SHA256SUMS.txt)
echo "Verified $out ($version)"
