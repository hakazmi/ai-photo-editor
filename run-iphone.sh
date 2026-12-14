#!/bin/zsh
# Builds Lumo, installs it on the connected iPhone and launches it.
# Usage: ./run-iphone.sh
# Signing (team) is passed here only; project.yml keeps its signing settings unchanged.
set -e
cd "$(dirname "$0")"

TEAM=BS8MMC98Q4                                   # "Haider Ali" team
DEVICE=8A1F70E2-C605-5342-A507-DDC0C144EEB1       # iPhone 16 (CoreDevice id)
UDID=00008140-001A5C9A3AE9801C                    # same iPhone (build destination id)

xcodegen generate
xcodebuild -project Lumo.xcodeproj -scheme Lumo -destination "platform=iOS,id=$UDID" \
  -derivedDataPath build/DerivedData -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=$TEAM CODE_SIGN_STYLE=Automatic -quiet build
xcrun devicectl device install app --device $DEVICE build/DerivedData/Build/Products/Debug-iphoneos/Lumo.app
xcrun devicectl device process launch --device $DEVICE com.syarix.lumo
