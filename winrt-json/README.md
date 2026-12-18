<!-- SPDX-License-Identifier: LGPL-2.1-or-later -->
<!-- Copyright (C) 2026 PremiereNux contributors -->
# winrt-json

`premierenux_json.dll`, the JSON shim: a Windows DLL that provides `Windows.Data.Json.JsonObject` with four of the
interfaces that a Windows `JsonObject` has: `IJsonObject`, `IJsonValue`, `IMap<HSTRING, IJsonValue>` and
`IIterable<IKeyValuePair<HSTRING, IJsonValue>>` (not `IStringable` or `IJsonObjectWithDefaultValues`). The objects of
Wine's own `windows.web.dll` have only `IJsonObject`.
Premiere Pro 2024 (24.4) builds a JSON object with `SetNamedValue` and then asks it for `IMap<HSTRING, IJsonValue>`;
the `E_NOINTERFACE` that Wine returns ends in an access violation and a window without content.

- `premierenux_json.c` is its source, derived from `dlls/windows.web/json_object.c` of Wine, and
  `premierenux_json.def` names its two exports.
- `build.sh` builds it with the MinGW-w64 cross compiler and prints its SHA-256.
- `test_json.c` is its self-test: a Windows program that uses the class as Premiere does (`wine test_json.exe`).

`install.sh` copies the shipped DLL into the prefix's `system32` only when its SHA-256 is `SHIM_SHA`; otherwise, and
with `--build-shim`, it builds the DLL there from `premierenux_json.c`, and stops when the MinGW-w64 cross compiler is
missing. Then it registers the class in the prefix
(`HKLM\Software\Microsoft\WindowsRuntime\ActivatableClassId\Windows.Data.Json.JsonObject`).

`tools/verify-binaries.sh` checks the pin and, when the MinGW-w64 cross compiler is installed, builds the DLL again
with the shipped one's time stamp to compare the bytes. Other compiler versions give other bytes: the shipped DLL's
strings name GCC 16.2.0 and 15.2.0, and its header the linker version 2.47 (GNU ld)
([docs/system-changes.md](../docs/system-changes.md#compiled-files-in-the-repository)).

The shim is under the GNU LGPL, version 2.1 or later, as Wine is ([LICENSE-LGPL-2.1.txt](LICENSE-LGPL-2.1.txt)).
