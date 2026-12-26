--- The table with which the FFI of the web's VM finds C functions, as C code.
const path = require("path")

const support = require("sea.support")
const wasm = require("sea.web.wasm")

const symbols = {}

---@class sea.web.Library
---@field name string # for ffi.load
---@field symbols { name: string, signature: string }[]

---@param known table<string, string>
---@param names table<string, true>
---@return { name: string, signature: string }[]
local function selectSymbols(known, names)
	---@type { name: string, signature: string }[]
	const selected = {}
	for name, signature in pairs(known) do
		if names[name] and name ~= "main" and not signature:find("?", 1, true) then
			selected[#selected + 1] = { name = name, signature = signature }
		end
	end
	table.sort(selected, |a, b| -> a.name < b.name)
	return selected
end

--- What the FFI can find: the C library, WebGPU and the web host from the dist,
--- and the native libraries of the app.
---@param dist string
---@param native sea.NativeCode
---@param names table<string, true>
---@return sea.web.Library[]
function symbols.collect(dist, native, names)
	---@type table<string, table<string, string>>
	const byName = {}
	---@type string[]
	const order = {}
	---@param library string
	---@return table<string, string>
	local function symbolsOf(library)
		local known = byName[library]
		if not known then
			known = {}
			byName[library] = known
			order[#order + 1] = library
		end
		return known
	end

	-- The app's own libraries come first, so they can replace functions of the C library.
	for _, artifact in ipairs(native.artifacts) do
		const library = (artifact.name:match("[^.]+$") or artifact.name):gsub("^lib", "")
		const known = symbolsOf(library)
		const object = artifact.path or error("web: the artifact '" .. artifact.name .. "' has no `path`", 0)
		for name, signature in pairs(wasm.symbols(support.readFile(object))) do known[name] = signature end
	end
	for line in support.readFile(path.join(dist, "symbols.txt")):gmatch("[^\r\n]+") do
		const library, name, signature = line:match("^(%S+) (%S+) (%S+)$")
		if library and name and signature then symbolsOf(library)[name] = signature end
	end

	---@type sea.web.Library[]
	const libraries = {}
	for _, name in ipairs(order) do
		libraries[#libraries + 1] = { name = name, symbols = selectSymbols(assert(byName[name]), names) }
	end
	return libraries
end

const C_TYPES = { v = "void", i = "int", l = "long long", f = "float", d = "double" }
const TYPE_BITS = { i = 0, l = 1, f = 2, d = 3 }

--- A signature as the number the VM compares: two bits per argument after a
--- leading one, then three bits for the result.
---@param signature string
---@return string literal
local function encodeSignature(signature)
	local value = 1ULL
	for letter in signature:sub(3, -2):gmatch(".") do value = value * 4 + assert(TYPE_BITS[letter]) end
	const result = signature:sub(1, 1)
	return tostring(value * 8 + (result == "v" and 0 or assert(TYPE_BITS[result]) + 1))
end

---@param signature string
---@return string
local function parameterList(signature)
	---@type string[]
	const types = {}
	for letter in signature:sub(3, -2):gmatch(".") do types[#types + 1] = C_TYPES[letter] end
	return #types > 0 and table.concat(types, ", ") or "void"
end

---@param out string[]
---@param format string
local function put(out, format, ...)
	out[#out + 1] = format:format(...)
end

--- The names, addresses and signatures of one library.
---@param out string[]
---@param index integer
---@param library sea.web.Library
---@param signatureIndex table<string, integer>
local function emitLibrary(out, index, library, signatureIndex)
	put(out, "static const char name%d[] =", index)
	for _, symbol in ipairs(library.symbols) do put(out, '  "%s\\0"', symbol.name) end
	put(out, ";\nstatic void *const sym%d[] = {", index)
	for _, symbol in ipairs(library.symbols) do put(out, "  (void *)%s,", symbol.name) end
	put(out, "};\nstatic const uint16_t sig%d[] = {", index)
	for _, symbol in ipairs(library.symbols) do put(out, "  %d,", signatureIndex[symbol.signature] or 0) end
	put(out, "};")
end

--- The list of Lua modules written in C.
---@param out string[]
---@param artifacts sea.Artifact[]
local function emitModules(out, artifacts)
	for _, artifact in ipairs(artifacts) do
		if artifact.module then put(out, "extern int %s(void *);", artifact.module) end
	end
	put(out, "const struct { const char *name; int (*func)(void *); } web_modules[] = {")  -- As luaL_Reg.
	for _, artifact in ipairs(artifacts) do
		if artifact.module then put(out, '  { "%s", %s },', artifact.name, artifact.module) end
	end
	put(out, "  { 0, 0 }\n};")
end

---@param out string[]
---@param libraries sea.web.Library[]
---@return string[] signatures
---@return table<string, integer> signatureIndex
local function emitDeclarations(out, libraries)
	---@type table<string, integer>, string[], table<string, true>
	const signatureIndex, signatures, declared = {}, {}, {}
	for _, library in ipairs(libraries) do
		for _, symbol in ipairs(library.symbols) do
			const signature = symbol.signature
			const isData = signature == "data"
			if not isData and not signatureIndex[signature] then
				signatures[#signatures + 1] = signature
				signatureIndex[signature] = #signatures
			end
			if not declared[symbol.name] then
				declared[symbol.name] = true
				if isData then
					put(out, "extern char %s[];", symbol.name)
				else
					put(out, "extern %s %s(%s);", C_TYPES[signature:sub(1, 1)], symbol.name, parameterList(signature))
				end
			end
		end
	end
	return signatures, signatureIndex
end

--- C source of the symbol table, and of the list of Lua modules written in C.
---@param libraries sea.web.Library[]
---@param artifacts sea.Artifact[]
---@return string
function symbols.emit(libraries, artifacts)
	const out = {
		'#include "lj_ccall_wasm.h"',
		'#pragma clang diagnostic ignored "-Wincompatible-library-redeclaration"',
	}
	const signatures, signatureIndex = emitDeclarations(out, libraries)
	for index, library in ipairs(libraries) do
		if #library.symbols > 0 then emitLibrary(out, index, library, signatureIndex) end
	end

	put(out, "const WasmLib lj_wasm_lib[] = {")
	for index, library in ipairs(libraries) do
		if #library.symbols > 0 then
			put(out, '  { "%s", name%d, sym%d, sig%d, %d },', library.name, index, index, index, #library.symbols)
		else
			put(out, '  { "%s", 0, 0, 0, 0 },', library.name)
		end
	end
	put(out, "  { 0, 0, 0, 0, 0 }\n};\nconst WasmSig lj_wasm_symsig[] = {\n  0,")
	for _, signature in ipairs(signatures) do put(out, "  %s,", encodeSignature(signature)) end
	-- Functions are called through small modules made at run time, so there are no thunks.
	put(out, "};\nstatic const WasmSigEntry sigs[] = { { 0, 0, 0, 0 } };")
	put(out, "const WasmSigTab lj_wasm_sigtab = { 0ULL, 1, 0, sigs, 0, 0 };")
	emitModules(out, artifacts)
	return table.concat(out, "\n") .. "\n"
end

return symbols
