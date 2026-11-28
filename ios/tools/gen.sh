#!/bin/sh
# Generates ios/Mirrolit.xcodeproj from ios/project.yml (never committed). See ios/README.md.
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "gen.sh: xcodegen not found. Install it with: brew install xcodegen" >&2
  exit 1
fi
cd "$(dirname "$0")/.." && xcodegen generate
