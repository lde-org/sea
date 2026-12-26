--- Downloads the LuaJIT builds which programs are linked with, and keeps them.
const fs = require("fs")
const lock = require("dirlock")
const path = require("path")

const support = require("sea.support")

const luajit = {}

const RELEASES = "https://github.com/lde-org/luajit/releases/download/latest/"
-- LuaJIT has no port to WebAssembly: web targets use lunajit, a compatible VM.
const WEB_RELEASES = "https://github.com/lunajit/lunajit/releases/download/nightly/"
-- The packages for the web use what the host has, and the build is only downloaded once: raise this when they
-- need a newer one.
const WEB_REVISION = 2

---@param dir string
local function isInstalled(dir)
	return fs.exists(path.join(dir, "include", "lua.h"))
end

---@param url string
---@param file string
---@param label string
---@param handle dirlock.Lock?
---@param onDownload fun(download: sea.Download)?
local function download(url, file, label, handle, onDownload)
	const touch = lock.toucher(handle)
	---@param state "started" | "running" | "done" | "failed"
	---@param received number?
	---@param total number?
	local function report(state, received, total)
		if onDownload then onDownload({ name = label, state = state, received = received, total = total }) end
	end

	report("started")
	const isDone, err = require("curl-sys").download(url, file, {
		url = url,
		progress = function(total, received)
			touch()
			-- The server does not always say how much it is.
			report("running", received, total > 0 and total or nil)
		end,
	})
	report(isDone and "done" or "failed")
	return isDone, err
end

---@param tarball string
---@param name string
---@param dir string
---@param scratch string
local function extract(tarball, name, dir, scratch)
	fs.rmdir(scratch)
	fs.mkdirAll(scratch)
	local isDone, err = require("archive").new(tarball):extract(scratch)
	if isDone and not isInstalled(dir) then
		-- If another process was faster, its tree is the same. It has to stay, as that process may
		-- already link against it.
		const isMoved, moveErr = fs.move(path.join(scratch, name), dir)
		if not isMoved and not isInstalled(dir) then
			isDone, err = false, "could not move it into place: " .. tostring(moveErr)
		end
	end
	fs.rmdir(scratch)

	if not isDone or not isInstalled(dir) then
		-- Half a build must not stay behind: the next one only looks for include/lua.h, and would link
		-- against a truncated libluajit.a.
		fs.rmdir(dir)
		error("Failed to extract LuaJIT from " .. path.basename(tarball) .. ": " .. (err or "it is incomplete"), 0)
	end
end

---@param name string
---@param dir string
---@param label string
---@param target sea.Target?
---@param handle dirlock.Lock?
---@param onDownload fun(download: sea.Download)?
local function install(name, dir, label, target, handle, onDownload)
	const url = (target?.kind == "web" and WEB_RELEASES or RELEASES) .. name .. ".tar.gz"
	-- Both paths are private to this process: the lock can be taken over from one that is only slow, and then
	-- racing downloads must not truncate each other or delete a tarball that is still being extracted.
	const token = support.uniqueSuffix()
	const tarball = path.join(path.dirname(dir), name .. ".tar.gz.part-" .. token)

	const isDone, err = download(url, tarball, label, handle, onDownload)
	if not isDone then
		fs.delete(tarball)
		error("Failed to download LuaJIT from " .. url .. ": " .. (err or "unknown error")
			.. (target?.ios and ". If the release has no build for " .. target.name .. ", it has not been published yet" or ""), 0)
	end
	const isExtracted, extractErr = pcall(extract, tarball, name, dir, path.join(path.dirname(dir), name .. ".tmp-" .. token))
	fs.delete(tarball)
	if not isExtracted then error(extractErr, 0) end
end

--- The directory of the LuaJIT build for a platform, which is downloaded if it is missing.
---@param cacheDir string
---@param platform sea.Target | sea.Host
---@param target sea.Target? # nil for this system
---@param onDownload fun(download: sea.Download)?
---@return string dir
function luajit.getPath(cacheDir, platform, target, onDownload)
	const name = "libluajit-" .. platform.platform .. "-" .. platform.arch .. (platform.libc and "-" .. platform.libc or "")
	const dir = path.join(cacheDir, target?.kind == "web" and name .. "-" .. WEB_REVISION or name)
	if isInstalled(dir) then return dir end

	-- Builds run in parallel, and on a new machine they all get here at once: one downloads while the
	-- others wait.
	const handle = lock.acquire(dir)
	local isDone, err = true, nil
	if not isInstalled(dir) then
		const label = "luajit for " .. (target and target.name or platform.platform .. "-" .. platform.arch)
		isDone, err = pcall(install, name, dir, label, target, handle, onDownload)
	end
	lock.release(handle)
	if not isDone then error(err, 0) end
	return dir
end

--- The static libraries of a LuaJIT build.
---@param dir string
---@return string registry # liblde.a, where generated C code registers the symbols which the FFI finds
---@return string libluajit
function luajit.getLibraries(dir)
	const registry = path.join(dir, "lib", "liblde.a")
	if not fs.exists(registry) then
		-- Better than the error of the linker, which only misses `lde_sym`.
		error("The LuaJIT build in " .. dir .. " has no lib/liblde.a. Delete it, and it is downloaded again", 0)
	end
	return registry, path.join(dir, "lib", "libluajit.a")
end

return luajit
