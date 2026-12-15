# Vendored Dependencies

## SonyHeadphonesClient (`libmdr` and `libmdr-bt` macOS backend)
- Upstream: https://github.com/mos9527/SonyHeadphonesClient
- Branch / Commit: `v1-compat` @ `40f6d291f6c746e25096fd2a8fbd03302966ac1c`
- License: MIT (see `LICENSE`)
- Scope: `libmdr/include/`, `libmdr/src/`, and the macOS RFCOMM backend (`libmdr-bt/include/mdr-bt/ConnectionMacOS.h`, `libmdr-bt/src/Utils.hpp`, `libmdr-bt/src/MacOS/ConnectionMacOS.mm`), unmodified.

## `{fmt}`
- Upstream: https://github.com/fmtlib/fmt
- Version: 12.1.0 (`FMT_HEADER_ONLY`, headers only)
- License: MIT (see `fmt/LICENSE`)
- Scope: `fmt/include/` required by `libmdr/include/mdr/Protocol.hpp`.
