--- Which platform this is, and what a compiler builds for by itself.
const process = require("process")

const host = {}

const PLATFORMS = { Linux = "linux", Windows = "windows", OSX = "macos", BSD = "freebsd" }
const ARCHITECTURES = { x64 = "x86-64", arm64 = "aarch64" }

---@return string platform
---@return string arch
function host.getPlatform()
	const platform = PLATFORMS[jit.os] or error("Unsupported platform: " .. jit.os, 0)
	const arch = ARCHITECTURES[jit.arch] or error("Unsupported architecture: " .. jit.arch, 0)
	return platform, arch
end

--- What a compiler says it builds for, e.g. "x86_64-redhat-linux".
---@param compiler string
---@return string?
function host.getMachine(compiler)
	const code, out = process.exec(compiler, { "-dumpmachine" })
	const machine = code == 0 and out and out:match("^%s*(.-)%s*$") or ""
	return machine ~= "" and machine or nil
end

--- The architecture comes from the compiler as well, as it may be a cross compiler (e.g. of the Android NDK).
---@param machine string?
---@return string? arch
---@return string? libc
local function parseMachine(machine)
	if not machine then return nil, nil end
	const arch = machine:find("^x86[_-]64") and "x86-64" or machine:find("^aarch64") and "aarch64" or nil
	const libc = machine:find("android", 1, true) and "android"
		or machine:find("musl", 1, true) and "musl"
		or machine:find("gnu", 1, true) and "gnu"
		or nil
	return arch, libc
end

--- The libc of this system, for a compiler which does not name one.
---@return string?
local function getSystemLibc()
	const _, out = process.exec("ldd", { "--version" })
	if not out then return nil end
	return out:find("musl", 1, true) and "musl" or out:find("GNU libc", 1, true) and "gnu" or nil
end

---@class sea.Host
---@field platform string
---@field arch string
---@field libc string? # nil where there is only one
---@field isGuessed boolean? # Nothing told the libc

--- The platform which the programs of a compiler run on.
---@param getMachine fun(): string? # Only called where it matters.
---@return sea.Host
function host.describe(getMachine)
	const platform, arch = host.getPlatform()
	if platform == "windows" then return { platform = platform, arch = arch, libc = "gnu" } end
	if platform ~= "linux" then return { platform = platform, arch = arch } end

	const machineArch, machineLibc = parseMachine(getMachine())
	const libc = machineArch and machineLibc or getSystemLibc()
	return { platform = platform, arch = machineArch or arch, libc = libc or "gnu", isGuessed = libc == nil }
end

const TRIPLE_SUFFIXES = {
	linux = "-linux-gnu",
	windows = "-w64-windows-gnu",
	macos = "-apple-darwin",
	freebsd = "-unknown-freebsd",
}

--- The triple of this system, for a compiler which does not tell its own.
---@return string
function host.getTriple()
	const platform, arch = host.getPlatform()
	return (arch == "aarch64" and "aarch64" or "x86_64") .. assert(TRIPLE_SUFFIXES[platform])
end

return host
