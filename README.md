# sea

Turns Lua code into self-contained programs, for [lde](https://lde.sh): executables, shared libraries, Android
apps, iOS apps and web apps. Nobody needs Lua to run them.

```lua
local sea = require("sea")

local builder = sea.new({ cacheDir = "cache" })
local file, err = builder:compile({
	name = "hello",
	source = 'print("hello " .. (...))',
	output = "hello",
})
if not file then error(err) end
```

It needs gcc or clang. The LuaJIT which programs are linked with is downloaded into `cacheDir` once.

| Function | Makes |
| --- | --- |
| `builder:compile` | an executable, also for another system with `target = "windows-x86-64"` (needs clang) |
| `builder:compileShared` | a `.so`, `.dll` or `.dylib` with functions for C |
| `builder:compileAndroid` | an APK or an App Bundle (needs the Android SDK and NDK) |
| `builder:compileIos` | an `.app` (needs a Mac with Xcode) |
| `builder:compileWeb` | a directory for a web server |

Each takes one table and returns the path of what it made, or `nil` and a message. `src/builder.lua` has all
options. `sea.targets` has the targets.

A program of several files gives `modules = { { name = "app", code = "..." }, ... }` instead of `source`.
Native code is linked in with `link`, or carried along as a file with `libraries`.

## Shared libraries

The Lua code registers its functions. They run in a Lua state of their own, made by the first call.

```lua
builder:compileShared({
	name = "adder",
	source = 'debug.getregistry()["sea.exports"].add = function(a, b) return a + b end',
	exports = { { name = "add", params = { "i32", "i32" }, ret = "i32" } },
	output = "libadder.so",
})
```

## Messages

sea itself prints nothing. Warnings go to the option `onWarning`, and the progress of downloads to `onDownload`.
