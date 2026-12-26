--- Downloads the LuaJIT builds which programs are linked with, and keeps them.
const fs = require("fs")
const path = require("path")

const support = require("sea.support")

const luajit = {}

const RELEASES = "https://github.com/lde-org/luajit/releases/download/latest/"
-- LuaJIT has no port to WebAssembly: web targets use lunajit, a compatible VM.
const WEB_RELEASES = "https://github.com/lunajit/lunajit/releases/download/nightly/"
-- The packages for the web use what the host has, and the build is only downloaded once: raise this when they
-- need a newer one.
const WEB_REVISION = 2

--- Tells which release a build is from, and when it was compared with the newest one.
const RELEASE_FILE = ".release"

---@param dir string
local function isInstalled(dir)
	return fs.exists(path.join(dir, "include", "lua.h"))
end

---@param url string
---@param file string
---@param label string
---@param onDownload fun(download: sea.Download)?
local function download(url, file, label, onDownload)
	---@param state "started" | "running" | "done" | "failed"
	---@param received number?
	---@param total number?
	local function report(state, received, total)
		if onDownload then onDownload({ name = label, state = state, received = received, total = total }) end
	end

	report("started")
	local isDone, err, status = require("curl-sys").download(url, file, {
		url = url,
		progress = function(total, received)
			-- The server does not always say how much it is.
			report("running", received, total > 0 and total or nil)
		end,
	})
	if isDone and status and status >= 400 then isDone, err = false, "HTTP " .. status end
	report(isDone and "done" or "failed")
	return isDone, err
end

--- Unpacks a build beside its place, and only puts it there if it is complete.
---@param tarball string
---@param name string
---@param dir string
---@param scratch string
---@return string? err
local function extract(tarball, name, dir, scratch)
	fs.rmdir(scratch)
	fs.mkdirAll(scratch)
	const isUnpacked, err = require("archive").new(tarball):extract(scratch)
	const unpacked, old = path.join(scratch, name), path.join(scratch, "old")
	if not isUnpacked or not isInstalled(unpacked) then
		fs.rmdir(scratch)
		return "Failed to extract LuaJIT from " .. path.basename(tarball) .. ": " .. (err or "it is incomplete")
	end

	-- Programs which link with the old build right now keep the files which they have open.
	fs.move(dir, old)
	const isMoved, moveErr = fs.move(unpacked, dir)
	if not isMoved then fs.move(old, dir) end
	fs.rmdir(scratch)
	return not isMoved and "Could not move LuaJIT to " .. dir .. ": " .. tostring(moveErr) or nil
end

---@param url string
---@param name string
---@param dir string
---@param label string
---@param target sea.Target?
---@param onDownload fun(download: sea.Download)?
local function install(url, name, dir, label, target, onDownload)
	const release = require("curl-sys").fingerprint(url)
	const token = support.uniqueSuffix()
	const tarball = path.join(path.dirname(dir), name .. ".tar.gz.part-" .. token)

	const isDone, err = download(url, tarball, label, onDownload)
	if not isDone then
		fs.delete(tarball)
		error("Failed to download LuaJIT from " .. url .. ": " .. (err or "unknown error")
			.. (target?.ios and ". If the release has no build for " .. target.name .. ", it has not been published yet" or ""), 0)
	end
	const extractErr = extract(tarball, name, dir, path.join(path.dirname(dir), name .. ".tmp-" .. token))
	fs.delete(tarball)
	if extractErr then error(extractErr, 0) end
	if release then fs.write(path.join(dir, RELEASE_FILE), os.time() .. " " .. release) end
end

--- Whether there is a newer build. That is only asked for after `maxAge`.
---@param url string
---@param dir string
---@param maxAge number # In seconds.
---@return boolean
local function isOutdated(url, dir, maxAge)
	const file = path.join(dir, RELEASE_FILE)
	const checkedAt, known = (fs.read(file) or ""):match("^(%d+) (.+)$")
	if checkedAt and os.time() - assert(tonumber(checkedAt)) < maxAge then return false end
	const newest = require("curl-sys").fingerprint(url)
	-- Without a network it is not asked for again each time, either.
	if not newest or newest == known then
		fs.write(file, os.time() .. " " .. (known or "unknown"))
		return false
	end
	return true
end

--- The directory of the LuaJIT build for a platform, which is downloaded if it is missing.
---@param cacheDir string
---@param platform sea.Target | sea.Host
---@param target sea.Target? # nil for this system
---@param onDownload fun(download: sea.Download)?
---@param maxAge number? # Looks for a newer build after so many seconds. Never by default.
---@return string dir
function luajit.getPath(cacheDir, platform, target, onDownload, maxAge)
	const name = "libluajit-" .. platform.platform .. "-" .. platform.arch .. (platform.libc and "-" .. platform.libc or "")
	const dir = path.join(cacheDir, target?.kind == "web" and name .. "-" .. WEB_REVISION or name)
	const url = (target?.kind == "web" and WEB_RELEASES or RELEASES) .. name .. ".tar.gz"
	const isGood = || -> isInstalled(dir) and not (maxAge and isOutdated(url, dir, maxAge))
	if isGood() then return dir end

	-- Builds run in parallel, and on a new machine they all get here at once: one downloads while the
	-- others wait.
	fs.mkdirAll(cacheDir)
	-- Older versions made a directory of the lock, and left it there when they were killed.
	if fs.isdir(dir .. ".lock") then fs.rmdir(dir .. ".lock") end
	const lock, lockErr = fs.lock(dir)
	if not lock then error(lockErr, 0) end
	local isDone, err = true, nil
	if not isGood() then
		const label = "luajit for " .. (target and target.name or platform.platform .. "-" .. platform.arch)
		isDone, err = pcall(install, url, name, dir, label, target, onDownload)
	end
	lock:unlock()
	-- An old build is better than none.
	if not isDone and not isInstalled(dir) then error(err, 0) end
	return dir
end

--- Brings all builds up to date which were downloaded before.
---@param cacheDir string
---@param onDownload fun(download: sea.Download)?
---@return string[] updated # Their names.
function luajit.update(cacheDir, onDownload)
	const updated = {} ---@type string[]
	const entries = fs.readdir(cacheDir)
	for entry in entries or || -> nil do
		const name = entry.name:gsub("%-" .. WEB_REVISION .. "$", "")
		const dir = path.join(cacheDir, entry.name)
		if name:find("^libluajit%-[%w-]+$") and isInstalled(dir) then
			const url = (name:find("wasm", 1, true) and WEB_RELEASES or RELEASES) .. name .. ".tar.gz"
			const lock = fs.lock(dir)
			if lock and isOutdated(url, dir, 0) and pcall(install, url, name, dir, name, nil, onDownload) then
				updated[#updated + 1] = name
			end
			if lock then lock:unlock() end
		end
	end
	return updated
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
