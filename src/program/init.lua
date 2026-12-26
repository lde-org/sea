--- Executables and shared libraries.
const env = require("env")
const fs = require("fs")
const path = require("path")
const process = require("process")

const host = require("sea.host")
const link = require("sea.program.link")
const support = require("sea.support")

const program = {}

---@param compiler string
local function isClang(compiler)
	const _, out = process.exec(compiler, { "--version" })
	return out ~= nil and out:find("clang", 1, true) ~= nil
end

---@param compiler string
---@return table<string, string>?
local function getEnvironment(compiler)
	if jit.os ~= "Windows" or not compiler:find("[/\\]") then return nil end
	-- A compiler outside of PATH has to find its other programs (as.exe etc).
	return { PATH = path.dirname(compiler) .. ";" .. (env.var("PATH") or "") }
end

--- Compiles C code into a program.
---@param builder sea.Builder
---@param code string
---@param described sea.Program
---@param target sea.Target? # nil for a native build
---@param options sea.CompileOptions
---@param isShared boolean
---@return string output
local function build(builder, code, described, target, options, isShared)
	const compiler = builder:findCompiler(target, options.compiler)
	if target and not isClang(compiler) then
		error("Cross-compiling to '" .. target.name .. "' requires clang, but the compiler is '" .. compiler
			.. "'. Install clang, or set the option `compiler` to a clang with a sysroot for '" .. target.triple .. "'.", 0)
	end
	const output = options.output or support.temporaryPath("sea.out")
	const args, responseFile = link.getArguments({
		compiler = compiler,
		target = target,
		platform = described.platform,
		luajitPath = builder:findLuajit(target, compiler),
		native = described.link,
		isShared = isShared,
		output = output,
	})
	const exitCode, stdout, stderr = process.exec(compiler, args, { stdin = code, env = getEnvironment(compiler) })
	if responseFile then fs.delete(responseFile) end
	-- The shell of Windows can fail to find a program, and still return 0.
	if exitCode ~= 0 or string.find(stderr or "", "is not recognized as an internal", 1, true) then
		const message = support.outputOf(exitCode, stdout, stderr)
		const advice = link.explain(message, target)
		error("Compilation failed: " .. message .. (advice and "\n" .. advice or ""), 0)
	end
	return output
end

---@param builder sea.Builder
---@param options sea.CompileOptions
---@param target sea.Target?
---@return sea.Program
local function describe(builder, options, target)
	return {
		name = options.name,
		source = options.source,
		modules = options.modules,
		libraries = options.libraries or {},
		link = support.nativeCode(options.link),
		platform = target and target.platform or (host.getPlatform()),
		names = builder.names,
	}
end

---@param builder sea.Builder
---@param options sea.CompileOptions
---@return string output
function program.compile(builder, options)
	const target = builder:findTarget(options.target)
	const described = describe(builder, options, target)
	return build(builder, require("sea.program.launcher").emit(described), described, target, options, false)
end

---@param builder sea.Builder
---@param options sea.SharedOptions
---@return string output
function program.compileShared(builder, options)
	const target = builder:findTarget(options.target)
	if target and target.ios then
		error("Cannot build a shared library for '" .. target.name
			.. "': iOS forbids loading code at run time; link native code statically into the executable instead.", 0)
	end
	const described = describe(builder, options, target)
	const code = require("sea.program.library").emit(described, options.exports)
	return build(builder, code, described, target, options, true)
end

return program
