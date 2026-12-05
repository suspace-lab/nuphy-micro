#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$(mktemp -d /tmp/NuphyMicro-enhanced-tests.XXXXXX)"
trap 'rm -rf "$BUILD_DIR"' EXIT

cc \
  -std=c11 \
  -Wall \
  -Wextra \
  -Werror \
  -I "$ROOT_DIR/src" \
  "$ROOT_DIR/src/nuphybar_protocol.c" \
  "$ROOT_DIR/src/nuphybar_ble.c" \
  "$ROOT_DIR/src/agent_light_transport.c" \
  "$ROOT_DIR/src/nuphybar_protocol_v3.c" \
  "$ROOT_DIR/src/agent_wire_v3.c" \
  "$ROOT_DIR/tests/test_protocol.c" \
  -o "$BUILD_DIR/test_protocol"
"$BUILD_DIR/test_protocol"

cc \
  -std=c11 \
  -Wall \
  -Wextra \
  -Werror \
  -I "$ROOT_DIR/src" \
  "$ROOT_DIR/src/nuphybar_protocol.c" \
  "$ROOT_DIR/src/nuphybar_protocol_v3.c" \
  "$ROOT_DIR/tests/test_protocol_v3.c" \
  -o "$BUILD_DIR/test_protocol_v3"
"$BUILD_DIR/test_protocol_v3"

cc \
  -std=c11 \
  -Wall \
  -Wextra \
  -Werror \
  -I "$ROOT_DIR/src" \
  "$ROOT_DIR/src/nuphybar_protocol.c" \
  "$ROOT_DIR/src/agent_light_transport.c" \
  "$ROOT_DIR/src/nuphybar_protocol_v3.c" \
  "$ROOT_DIR/src/agent_wire_v3.c" \
  "$ROOT_DIR/src/agent_light_diagnostics.c" \
  "$ROOT_DIR/tests/test_diagnostics.c" \
  -o "$BUILD_DIR/test_diagnostics"
"$BUILD_DIR/test_diagnostics"

cc \
  -std=c11 \
  -Wall \
  -Wextra \
  -Werror \
  -DNUPHYBAR_DIAGNOSTICS_ENABLE=0 \
  -I "$ROOT_DIR/src" \
  "$ROOT_DIR/src/nuphybar_protocol.c" \
  "$ROOT_DIR/src/agent_light_transport.c" \
  "$ROOT_DIR/src/nuphybar_protocol_v3.c" \
  "$ROOT_DIR/src/agent_wire_v3.c" \
  "$ROOT_DIR/src/agent_light_diagnostics.c" \
  "$ROOT_DIR/src/agent_light_control.c" \
  "$ROOT_DIR/tests/test_control.c" \
  -o "$BUILD_DIR/test_control"
"$BUILD_DIR/test_control"

cc \
  -std=c11 \
  -Wall \
  -Wextra \
  -Werror \
  -I "$ROOT_DIR/src" \
  "$ROOT_DIR/src/nuphybar_protocol.c" \
  "$ROOT_DIR/src/agent_light_transport.c" \
  "$ROOT_DIR/src/nuphybar_protocol_v3.c" \
  "$ROOT_DIR/src/agent_wire_v3.c" \
  "$ROOT_DIR/src/agent_light_control.c" \
  "$ROOT_DIR/tests/test_control.c" \
  -o "$BUILD_DIR/test_control_diagnostics_on"
"$BUILD_DIR/test_control_diagnostics_on"

for diagnostics in 0 1; do
  cc -std=c11 -Wall -Wextra -Werror -DNUPHYBAR_DIAGNOSTICS_ENABLE="$diagnostics" \
    -I "$ROOT_DIR/src" "$ROOT_DIR/src/nuphybar_protocol.c" \
    "$ROOT_DIR/src/nuphybar_protocol_v3.c" "$ROOT_DIR/src/agent_wire_v3.c" \
    "$ROOT_DIR/src/agent_light_transport.c" "$ROOT_DIR/tests/test_wire_v3.c" \
    -o "$BUILD_DIR/test_wire_v3"
  "$BUILD_DIR/test_wire_v3"
done

python3 "$ROOT_DIR/tests/test_ble_input.py" "$BUILD_DIR"
