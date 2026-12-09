#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Copyright (c) 2026 Potluck Player contributors

# Xcode Cloud runs this right after it clones the repository, before it
# looks for the Xcode project. The project is not in the repository
# (project.yml is its source), so this makes it:
#
#   1. installs XcodeGen with Homebrew, unless it is already there;
#   2. runs `xcodegen generate`;
#   3. gives the project the packages' pins. Xcode Cloud does not choose
#      versions itself: it builds from the Package.resolved inside the
#      project, which a generated project does not have.
#      ci_scripts/Package.resolved holds the pins of the packages
#      (scripts/update-licences writes it and checks it), so the build uses
#      the versions the app's list of licences was written from.
#
# It needs no secrets and sets no environment variables. That an archive has
# mpv only is the Xcode project's doing, not this script's: docs/release.md.
#
# It also runs on a developer's machine, from any folder:
#   ci_scripts/ci_post_clone.sh

set -euo pipefail

cd "$(dirname "$0")/.."
echo "Repository: $PWD"

sw_vers
xcodebuild -version
swift --version

if command -v xcodegen >/dev/null; then
    echo "XcodeGen is already installed: not installing it."
else
    echo "Installing XcodeGen with Homebrew."
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
fi
echo "XcodeGen $(xcodegen --version)"

xcodegen generate

project=PotluckPlayer.xcodeproj
pins=ci_scripts/Package.resolved
resolved="$project/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
mkdir -p "$(dirname "$resolved")"
cp "$pins" "$resolved"

echo "$project is ready, with $(grep -c '"identity"' "$resolved") pinned packages from $pins."
