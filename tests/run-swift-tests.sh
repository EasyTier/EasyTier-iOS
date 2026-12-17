#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d /tmp/easytier-tunnel-tests.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
scripts/generate-core-versions.sh Core/Cargo.lock CorePreview/Cargo.lock "$test_dir/CoreVersions.generated.swift"
xcrun swiftc -emit-module -emit-library -module-name EasyTierShared \
  -module-cache-path "$test_dir/cache" EasyTierShared/EasyTierShared.swift "$test_dir/CoreVersions.generated.swift" \
  -o "$test_dir/libEasyTierShared.dylib"
xcrun clang -I EasyTierNetworkExtension -c tests/tunnel_ffi_stubs.c -o "$test_dir/stubs.o"
# Keep private lifecycle methods private in production. Appending the tests to
# the same Swift file lets the harness drive the real provider without a VPN.
cat EasyTierNetworkExtension/PacketTunnelProvider.swift tests/TunnelLifecycleTests.swift > "$test_dir/ProviderTests.swift"
xcrun swiftc -swift-version 5 -parse-as-library \
  -I "$test_dir" -L "$test_dir" -lEasyTierShared -Xlinker -rpath -Xlinker "$test_dir" \
  -module-cache-path "$test_dir/cache" -I EasyTierNetworkExtension \
  -import-objc-header tests/tunnel_ffi_stubs.h \
  "$test_dir/ProviderTests.swift" tests/PacketTunnelProviderStub.swift \
  EasyTierNetworkExtension/{AddressHelper,BuilderHelper,InfoModels,OSLogExporter,TunnelHelper}.swift \
  "$test_dir/stubs.o" -o "$test_dir/web-tests"
"$test_dir/web-tests"
xcrun swiftc -swift-version 5 -parse-as-library \
  -I "$test_dir" -L "$test_dir" -lEasyTierShared -Xlinker -rpath -Xlinker "$test_dir" \
  -module-cache-path "$test_dir/cache" \
  EasyTier/Views/DashboardView+Profiles.swift EasyTier/Models/ConfigMigration.swift tests/ProfileSelectionTests.swift \
  -o "$test_dir/profile-tests"
"$test_dir/profile-tests"
xcrun swiftc -swift-version 5 -parse-as-library \
  -module-cache-path "$test_dir/cache" \
  EasyTier/Models/{ACLModels,ConfigModels,ConfigMigration,ProfileModels}.swift \
  EasyTier/Utils/TextItem.swift tests/ConfigModelTests.swift \
  -o "$test_dir/config-model-tests"
"$test_dir/config-model-tests"
xcrun swiftc -swift-version 5 -parse-as-library \
  -I "$test_dir" -L "$test_dir" -lEasyTierShared -Xlinker -rpath -Xlinker "$test_dir" \
  -module-cache-path "$test_dir/cache" \
  tests/OneShotContinuationTests.swift \
  -o "$test_dir/one-shot-tests"
"$test_dir/one-shot-tests"
