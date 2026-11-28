# A packaging job restored and checked a locked SDK before reaching this hook.
# Development and the independent SDK producer retain source builds by default.
opx_sdk_only() {
  [ "${OPX_NATIVE_SDK_ONLY:-0}" = 1 ] || return 0
  local path
  for path in "$@"; do
    [ -e "$path" ] || { echo "Locked native SDK is incomplete: $path. Rebuild the SDK and update native-sdk.lock.json." >&2; exit 4; }
  done
  exit 0
}
