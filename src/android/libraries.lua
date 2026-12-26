--- Shared libraries inside of an Android app.
const support = require("sea.support")

const libraries = {}

-- e_machine values in the ELF header, for the ABIs of the targets.
---@type table<string, number>
const ELF_MACHINES = { ["arm64-v8a"] = 183, ["x86_64"] = 62 }

--- The ELF machine a shared library was built for, or nil when the file is not ELF.
---@param file string
---@return number?
local function getElfMachine(file)
	const handle = io.open(file, "rb")
	if not handle then return nil end
	const header = handle:read(20)
	handle:close()
	if not header or #header < 20 or header:sub(1, 4) ~= "\127ELF" then return nil end
	const low, high = header:byte(19, 20)
	return (low or 0) + (high or 0) * 256
end

---@param target sea.Target
local function getMachine(target)
	return ELF_MACHINES[target.abi or "arm64-v8a"]
end

--- Refuses a library the app names that is built for another machine: it would install and
--- then fail at dlopen on the device, far from its cause.
---@param file string
---@param target sea.Target
function libraries.check(file, target)
	const machine, wanted = getElfMachine(file), getMachine(target)
	if not machine then error("android: not an ELF shared library: " .. file, 0) end
	if wanted and machine ~= wanted then
		error(("android: %s is built for ELF machine %d, not %s. Rebuild it for %s."):format(
			file, machine, target.abi or "", target.name), 0)
	end
end

--- A build cache can hold the same library for several machines side by side (one per toolchain), so only the
--- copies for the target are shipped.
---@param list sea.Library[]
---@param target sea.Target
---@return sea.Library[]
function libraries.select(list, target)
	---@type sea.Library[]
	const selected = {}
	for _, library in ipairs(list) do
		if getElfMachine(library.path) == getMachine(target) then selected[#selected + 1] = library end
	end
	return selected
end

--- The file name a native module ships under. Android installs only `lib*.so`.
---@param module string # dotted module name, e.g. "image.stb"
---@return string
function libraries.getFileName(module)
	return "libmodule_" .. module:gsub("[^%w]", "_") .. ".so"
end

const PROLOGUE = [[
do
	local dir = rawget(_G, @GLOBAL@)
	local files = {@FILES@}
	if dir and next(files) then
		local ffi = require("ffi")
		local map = {}
		for name, file in pairs(files) do
			local full = dir .. "/" .. file
			local leaf = name:match("[^.]+$")
			local bare = leaf:match("^lib(.+)$") or leaf
			local slashed = name:gsub("%.", "/")
			for _, key in ipairs({ name, leaf, bare, leaf .. ".so", "lib" .. bare .. ".so", slashed .. ".so" }) do
				map[key] = full
			end
			-- A C module answers to require through this; an FFI-only library has no
			-- luaopen_ and is reached through ffi.load below. The bundle runs after this
			-- and overwrites the entry when a Lua module has the same name.
			package.preload[name] = function()
				local open = package.loadlib(full, "luaopen_" .. name:gsub("[.-]", "_"))
				if not open then error("module '" .. name .. "' has no luaopen_ entry", 2) end
				return open(name)
			end
		end
		local load = ffi.load
		ffi.load = function(lib, global)
			local hit = map[lib] or map[lib:match("[^/\\]+$")]
			return load(hit or lib, global)
		end
	end
end
]]

--- Lua code to run before the program for the libraries that could not be linked into it: points `require` and
--- `ffi.load` at the files in the app's library directory. Desktop executables do the same by extracting libraries to
--- a temporary directory; an app can't, since Android does not map code from writable storage.
---@param list sea.Library[]
---@param global string # name of the global with the library directory
---@return string
function libraries.getPrologue(list, global)
	if #list == 0 then return "" end
	---@type string[]
	const entries = {}
	for _, library in ipairs(list) do
		entries[#entries + 1] = ("[%q]=%q"):format(library.name, libraries.getFileName(library.name))
	end
	return support.fill(PROLOGUE, { GLOBAL = ("%q"):format(global), FILES = table.concat(entries, ", ") })
end

return libraries
