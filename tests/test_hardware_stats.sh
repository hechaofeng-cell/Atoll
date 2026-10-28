#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
regression_dir="$(mktemp -d /tmp/atoll-hardware-tests.XXXXXX)"
trap 'rm -rf "$regression_dir"' EXIT
xcrun swiftc DynamicIsland/models/HardwareStats.swift DynamicIsland/utils/HardwareStatsCollector.swift \
    DynamicIsland/utils/SMC.swift tests/HardwareStatsRegression.swift \
    -framework IOKit -framework IOBluetooth -o "$regression_dir/hardware-tests"
"$regression_dir/hardware-tests"
xcrun clang -c DynamicIsland/utils/SMART/DiskSMARTBridge.c -o "$regression_dir/smart.o" -Wall -Wextra
xcrun swiftc -import-objc-header DynamicIsland/utils/SMART/DiskSMARTBridge.h \
    DynamicIsland/models/DiskHealthStats.swift DynamicIsland/utils/SMART/DiskSMARTCollector.swift "$regression_dir/smart.o" \
    -framework IOKit -framework CoreFoundation DynamicIsland/models/ProcessIOStats.swift DynamicIsland/utils/ProcessIOStatsCollector.swift \
    DynamicIsland/utils/SystemTransferCounters.swift tests/ProcessIOStatsRegression.swift -o "$regression_dir/process-tests"
"$regression_dir/process-tests"
