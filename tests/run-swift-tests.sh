#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d /tmp/easytier-tunnel-tests.XXXXXX)
trap 'rm -rf "$test_dir"' EXIT
mkdir -p "$test_dir/profraw"
export LLVM_PROFILE_FILE="$test_dir/profraw/%p.profraw"
scripts/generate-core-versions.sh Core/Cargo.lock CorePreview/Cargo.lock "$test_dir/CoreVersions.generated.swift"
xcrun swiftc -emit-module -emit-library -module-name EasyTierShared \
  -enable-testing -profile-generate -profile-coverage-mapping \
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

# Coverage gate for the one-shot continuation logic added by this PR.
xcrun llvm-profdata merge -sparse "$test_dir"/profraw/*.profraw -o "$test_dir/coverage.profdata"
xcrun llvm-cov export "$test_dir/libEasyTierShared.dylib" \
  -instr-profile="$test_dir/coverage.profdata" > "$test_dir/coverage.json"
python3 - "$test_dir/coverage.json" <<'PY'
import json
import re
import sys

pattern = re.compile(
    r"OneShotGate|OneShotContinuationBox|withOneShotCheckedThrowingContinuation|"
    r"withOneShotCompletion|withOneShotManagersContinuation|oneShotCompletionHandler|"
    r"saveToPreferencesSafely|removeFromPreferencesSafely|loadAllFromPreferencesSafely"
)
data = json.load(open(sys.argv[1]))["data"][0]
matched = [fn for fn in data["functions"] if pattern.search(fn["name"])]
if not matched:
    raise SystemExit("Coverage gate failed: no matching functions were instrumented")

total_regions = 0
covered_regions = 0
missed = []
for fn in matched:
    for region in fn["regions"]:
        # [lineStart, colStart, lineEnd, colEnd, executionCount, ...]
        total_regions += 1
        if region[4] > 0:
            covered_regions += 1
        else:
            missed.append(f"{fn['name']} lines {region[0]}-{region[2]}")
print(
    f"One-shot coverage gate: {len(matched)} functions, "
    f"{covered_regions}/{total_regions} regions covered "
    f"({covered_regions / total_regions * 100:.2f}%)"
)
if missed:
    raise SystemExit(
        "Coverage gate failed: one-shot continuation code must have 100% coverage.\n"
        + "\n".join(missed)
    )
PY
