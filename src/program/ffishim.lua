--- Lua code which sends `ffi.load` to the libraries a program brings with it.

const ffishim = {}

--- A name that `ffi.load` may be called with, and what it means.
---@class sea.program.FfiName
---@field name string
---@field file string? # The file in the temporary directory; nil if the library is linked into the program

--- Every name which a program may call `ffi.load` with for a library: the name of its module, the last part of
--- that, the bare name without a `lib` prefix, and the file names of the platforms.
---@param names sea.program.FfiName[]
---@param module string
---@param file string?
function ffishim.addNames(names, module, file)
	const leaf = module:match("[^.]+$") or module -- e.g. "libcurl"
	const bare = leaf:match("^lib(.+)$") or leaf -- e.g. "curl"
	for _, name in ipairs({ module, leaf, leaf .. ".so", leaf .. ".dylib", leaf .. ".dll", bare }) do
		names[#names + 1] = { name = name, file = file }
	end
end

const SOURCE = [[
do
	local _ffi = require("ffi")
	local _map = {%s}
	local _tmpdir
	for _, v in pairs(_map) do
		if v ~= true then
			if _ffi.os == "Windows" then
				_tmpdir = os.getenv("TEMP") or os.getenv("TMP") or "C:\\Windows\\Temp"
			else
				_tmpdir = os.getenv("TMPDIR") or "/tmp"
			end
			_tmpdir = _tmpdir:gsub("[\\/]+$", "")
			break
		end
	end
	if _tmpdir then
		for k, v in pairs(_map) do
			if v ~= true then _map[k] = _tmpdir .. "/" .. v end
		end
	end
	local _orig = _ffi.load
	_ffi.load = function(name, ...)
		local remap = _map[name] or _map[name:match("[^/\\]+$")]
		-- A statically linked library lives in the process image; the
		-- default handle resolves its exported symbols without a file.
		if remap == true then return _ffi.C end
		return _orig(remap or name, ...)
	end
end]]

--- Empty if there is no library.
---@param names sea.program.FfiName[]
---@return string
function ffishim.getSource(names)
	if #names == 0 then return "" end
	---@type string[]
	const entries = {}
	for _, entry in ipairs(names) do
		entries[#entries + 1] = string.format("[%q]=%s", entry.name, entry.file and string.format("%q", entry.file) or "true")
	end
	return SOURCE:format(table.concat(entries, ", "))
end

return ffishim
