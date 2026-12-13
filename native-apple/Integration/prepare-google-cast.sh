#!/bin/bash
set -euo pipefail

native_apple=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$native_apple"
xcodegen generate --spec project-cast.yml
cd GoogleCastBuild
pod install --no-repo-update --deployment
