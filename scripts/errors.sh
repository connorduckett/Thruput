#!/bin/bash
# Type-checks the app without building it and prints errors, one per line.
cd "$(dirname "$0")/.."
swiftc -typecheck -swift-version 5 -target arm64-apple-macosx14.0 -module-name Thruput -diagnostic-style=llvm -Xfrontend -solver-expression-time-threshold=3 -I Sources/TPEngine/include Sources/Thruput/*.swift 2>&1 | grep -E "error:" | sed "s|$PWD/||" | sort -u | cut -c1-240
