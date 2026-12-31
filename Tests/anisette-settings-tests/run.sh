#!/bin/zsh
# The rules for servers and identities, without the app. Usage: run.sh [build folder]
cd "$(dirname "$0")/../.."; O=${1:-$(mktemp -d)}
{ echo "import Foundation"; sed '/^struct StrataAnisetteSettingsView/,$d;/^import SwiftUI/d' LiveContainerSwiftUI/Views/StrataAnisetteSettings.swift
  echo "enum StrataAnisette {"; sed -n '/static let fallbacks = /p;/static let defaultServer = /p;/static var onDevice: Bool/p;/static func newRoutes/,/^    }/p;/static func routes(savedRoute/p' LiveContainerSwiftUI/Views/StrataAppleAccount.swift; echo "}"; } > $O/rules.swift
xcrun swiftc -o $O/test $O/rules.swift Tests/anisette-settings-tests/main.swift && $O/test
