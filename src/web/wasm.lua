--- Reads the symbols of WebAssembly object files. The FFI of a VM in
--- WebAssembly finds a C function through a table made at build time, which
--- needs the exact signature of each function.
const bit = require("bit")

const wasm = {}

const HEADER_SIZE = 8 -- "\0asm", and the version as a 32 bit number.

--- Letters for value types: i32, i64, f32, f64.
---@type table<number, string>
const VALUE_TYPES = { [0x7f] = "i", [0x7e] = "l", [0x7d] = "f", [0x7c] = "d" }

---@class sea.web.Reader
---@field data string
---@field at integer
local Reader = {}
Reader.__index = Reader

---@return integer
function Reader:byte()
	const value = self.data:byte(self.at)
	if not value then error("truncated WebAssembly object", 0) end ---@cast value -nil
	self.at += 1
	return value
end

--- LEB128, as all numbers in the format.
---@return integer
function Reader:number()
	local value, scale = 0, 1
	while true do
		const byte = self:byte()
		value += byte % 128 * scale
		if byte < 128 then return value end
		scale *= 128
	end
end

---@return string
function Reader:name()
	const length = self:number()
	self.at += length
	return self.data:sub(self.at - length, self.at - 1)
end

function Reader:skipLimits()
	const flags = self:number()
	self:number()
	if flags % 2 == 1 then self:number() end
end

---@return string letters
---@return integer count
function Reader:valueTypes()
	const count = self:number()
	local letters = ""
	for _ = 1, count do letters ..= VALUE_TYPES[self:byte()] or "?" end
	return letters, count
end

--- What the sections before the symbols say about functions.
---@class sea.web.Functions
---@field types table<number, string>
---@field signatures table<number, string?> # by the index of the function
---@field imported integer

---@param reader sea.web.Reader
---@param functions sea.web.Functions
local function readTypes(reader, functions)
	for index = 0, reader:number() - 1 do
		reader:byte()
		const arguments = reader:valueTypes()
		const results, count = reader:valueTypes()
		functions.types[index] = (count == 0 and "v" or count == 1 and results or "?") .. "(" .. arguments .. ")"
	end
end

---@param reader sea.web.Reader
---@param functions sea.web.Functions
local function readImports(reader, functions)
	for _ = 1, reader:number() do
		reader:name()
		reader:name()
		const kind = reader:byte()
		if kind == 0 then -- A function. Those which are imported come first in the numbering.
			functions.signatures[functions.imported] = functions.types[reader:number()]
			functions.imported += 1
		elseif kind == 1 then
			reader:byte()
			reader:skipLimits()
		elseif kind == 2 then
			reader:skipLimits()
		elseif kind == 3 then
			reader.at += 2
		else
			reader.at += 1
			reader:number()
		end
	end
end

-- Flags of a symbol, see "Linking.md" of the WebAssembly tool conventions.
const LOCAL, HIDDEN, UNDEFINED, EXPLICIT_NAME = 2, 4, 16, 64

---@param reader sea.web.Reader
---@param functions sea.web.Functions
---@param symbols table<string, string>
local function readSymbols(reader, functions, symbols)
	for _ = 1, reader:number() do
		const kind = reader:byte()
		const flags = reader:number()
		const isDefined = bit.band(flags, UNDEFINED) == 0
		const isVisible = isDefined and bit.band(flags, LOCAL + HIDDEN) == 0
		if kind == 1 then
			const name = reader:name()
			if isDefined then
				reader:number()
				reader:number()
				reader:number()
			end
			if isVisible then symbols[name] = "data" end
		elseif kind == 3 then
			reader:number()
		else
			const index = reader:number()
			if isDefined or bit.band(flags, EXPLICIT_NAME) ~= 0 then
				const name = reader:name()
				const signature = functions.signatures[index]
				if kind == 0 and isVisible and signature then symbols[name] = signature end
			end
		end
	end
end

--- Defined symbols of an object file and their signatures: "i(ld)" is a
--- function with an i64 and a f64 argument which returns an i32, "v()" one
--- without arguments and result, and "data" is a variable.
---@param data string
---@return table<string, string>
function wasm.symbols(data)
	---@type table<string, string>
	const symbols = {}
	---@type sea.web.Functions
	const functions = { types = {}, signatures = {}, imported = 0 }
	const reader = setmetatable({ data = data, at = HEADER_SIZE + 1 }, Reader)
	while reader.at <= #data do
		const id = reader:byte()
		const size = reader:number()
		const stop = reader.at + size
		if id == 1 then
			readTypes(reader, functions)
		elseif id == 2 then
			readImports(reader, functions)
		elseif id == 3 then
			for index = 0, reader:number() - 1 do
				functions.signatures[functions.imported + index] = functions.types[reader:number()]
			end
		elseif id == 0 and reader:name() == "linking" then
			reader:number()
			while reader.at < stop do
				const subsection = reader:byte()
				const subsectionStop = reader:number() + reader.at
				if subsection == 8 then readSymbols(reader, functions, symbols) end
				reader.at = subsectionStop
			end
		end
		reader.at = stop
	end
	return symbols
end

return wasm
