#!/bin/bash
# Compiles the verification-code part of Authentication.swift with stand-ins for its neighbours and runs the checks.
set -e; cd "$(dirname "$0")"; S=../../Vendor/StosSign/Sources/StosSign_Auth/Authentication.swift; O=$(mktemp -d)
{ echo 'import Foundation'; echo 'final class Authentication { static let dateFormatter = ISO8601DateFormatter()'
  awk '/static func makeTwoFactorCodeRequest/{p=1} /Private funcs/{p=0} p' $S; awk '/MARK: Strata: asking for the code/{p=1} p' $S; } | sed 's/public nonisolated/nonisolated/; s/public static/static/; s/public struct/struct/' > $O/Code.swift
swiftc -swift-version 5 -o $O/t $O/Code.swift main.swift 2> $O/log || { grep error: $O/log; exit 1; }
$O/t
