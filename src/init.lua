--- sea turns Lua code into self-contained programs: native executables, shared libraries, Android, iOS and web apps.
---
--- `sea.new` gives a builder, which has the settings and makes the programs. The other functions here need none.
--- What only some programs need (android, ios, web, downloads) is loaded when it is used.
const Builder = require("sea.builder")
const targets = require("sea.targets")

const sea = {}

sea.targets = targets.all
sea.getTarget = targets.get
sea.getIosSdk = targets.getIosSdk
sea.new = Builder.new

--- The canonical name of a type for `sea.Export` ("uint32_t" is "u32"), or nil if exports cannot have it.
---@param name string
---@return string?
function sea.resolveExportType(name)
	return require("sea.program.exporttypes").resolve(name)
end

--- The linker for WebAssembly which belongs to a clang.
---@param compiler string
---@return string
function sea.getWebLinker(compiler)
	return require("sea.web").getLinker(compiler)
end

---@param data string
---@return boolean
function sea.isWasm(data)
	return data:sub(1, 4) == "\0asm"
end

--- The symbols which a WebAssembly object file defines, and their signatures: "i(ld)" is a function with an i64 and
--- an f64 argument which returns an i32, "v()" one without arguments and result, and "data" is a variable.
---@param data string
---@return table<string, string>? symbols
---@return string? err
function sea.readWasmSymbols(data)
	const isRead, symbols = pcall(require("sea.web.wasm").symbols, data)
	if not isRead then return nil, tostring(symbols) end
	return symbols
end

return sea
