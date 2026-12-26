--- Small helpers which the parts of sea share.
const env = require("env")
const fs = require("fs")
const path = require("path")
const process = require("process")
const rapidhash = require("rapidhash")

const support = {}

local suffixCount = 0

--- For names of temporary files, which differ between threads and processes that run at the same time.
---@return string
function support.uniqueSuffix()
	suffixCount += 1
	-- The address alone comes again once the table is collected.
	return (tostring({}):match("0x(%x+)$") or tostring(os.time())) .. "-" .. suffixCount
end

--- A path for a new temporary file or directory, private to this process: with a fixed name, two builds at
--- the same time would write into the same file, and one caller would get the program of the other.
---@param prefix string
---@param extension string?
---@return string
function support.temporaryPath(prefix, extension)
	return path.join(env.tmpdir(), prefix .. "-" .. support.uniqueSuffix() .. (extension or ""))
end

---@param content string
---@return string
function support.hash(content)
	return rapidhash.hex(content)
end

--- Writes a file named after its content into the temporary directory, unless it is there already.
--- It is renamed into place, as another build, or a finished program, may read it at any moment and must
--- never see half of it.
---@param name string
---@param content string
---@return string file
function support.writeShared(name, content)
	const file = path.join(env.tmpdir(), name)
	if fs.exists(file) then return file end
	const part = file .. ".part-" .. support.uniqueSuffix()
	fs.write(part, content)
	if not fs.exists(file) then fs.move(part, file) end
	if fs.exists(part) then fs.delete(part) end
	if not fs.exists(file) then error("could not write " .. file, 0) end
	return file
end

---@param file string
---@return string
function support.readFile(file)
	const content = fs.read(file)
	if not content then error("could not read file: " .. file, 0) end ---@cast content -nil
	return content
end

---@param code number?
---@param stdout string?
---@param stderr string?
---@return string
function support.outputOf(code, stdout, stderr)
	-- Some tools, like jarsigner, say what went wrong on stdout.
	if stderr and stderr:find("%S") then return stderr end
	if stdout and stdout:find("%S") then return stdout end
	return code and "exit code " .. code or "it could not be started"
end

--- Runs a program, and raises what it said if it fails.
---@param program string
---@param args string[]
---@param options process.Options?
---@param failure string? # What did not work, instead of the name of the program.
---@return string stdout
function support.run(program, args, options, failure)
	const code, stdout, stderr = process.exec(program, args, options)
	if code ~= 0 then
		error((failure or program .. " failed (" .. tostring(code) .. ")") .. ": " .. support.outputOf(code, stdout, stderr), 0)
	end
	return stdout or ""
end

--- Moves a finished program to where the caller wants it.
---@param from string
---@param output string?
---@return string
function support.deliver(from, output)
	if not output then return from end
	const isMoved, err = fs.move(from, output)
	if not isMoved then error("could not write " .. output .. ": " .. tostring(err), 0) end
	return output
end

--- Replaces every `@NAME@` of a template.
---@param template string
---@param values table<string, string>
---@return string
function support.fill(template, values)
	return (template:gsub("@([A-Z_]+)@", function(name)
		return values[name] or error("no value for @" .. name .. "@", 0)
	end))
end

const C_ESCAPES = {
	["\a"] = "\\a",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
	["\v"] = "\\v",
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\0"] = "\\000",
}

--- A C string literal with this text.
---@param text string
---@return string
function support.cString(text)
	return '"' .. text:gsub("[%z\a\b\f\n\r\t\v\"\\]", C_ESCAPES) .. '"'
end

---@param list string[]
---@param items string[]
function support.append(list, items)
	for _, item in ipairs(items) do list[#list + 1] = item end
end

--- What a caller leaves out is empty.
---@param link sea.Link?
---@return sea.NativeCode
function support.nativeCode(link)
	return { objects = link?.objects or {}, libs = link?.libs or {}, artifacts = link?.artifacts or {} }
end

--- C statements which add a function to `package.loaders`.
---@param name string
---@return string
function support.addLoader(name)
	return ("\t{ lua_getglobal(L, \"package\"); lua_getfield(L, -1, \"loaders\"); lua_pushcfunction(L, %s);"
		.. " lua_rawseti(L, -2, (int)lua_objlen(L, -2) + 1); lua_pop(L, 2); }"):format(name)
end

return support
