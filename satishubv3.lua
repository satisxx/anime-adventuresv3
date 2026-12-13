if not game:IsLoaded() then
	game.Loaded:Wait()
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local TweenService = game:GetService("TweenService")

-- If the script runs more than once (e.g. queued twice), only the newest run keeps its loops alive
local RUN_ID = tostring(os.clock()) .. tostring(math.random(1, 1e9))
local env = (getgenv and getgenv()) or _G
env.SatisHubRunId = RUN_ID
env.SatisHubAutoPlacing = nil
local function alive()
	return env.SatisHubRunId == RUN_ID
end

-- Remotes are looked up when used. Some of them only exist in the lobby or only in a match,
-- so we never wait for them forever (that would freeze the whole script after a teleport).
local endpoints = ReplicatedStorage:WaitForChild("endpoints", 30)
local c2s = endpoints and endpoints:WaitForChild("client_to_server", 30)

local function invoke(name, ...)
	local remote = c2s and c2s:FindFirstChild(name)
	if remote then
		local args = { ... }
		pcall(function()
			remote:InvokeServer(table.unpack(args))
		end)
	end
end

-- Same as invoke, but returns (ok, result) so we can see what the server answered
local function invokeRet(name, ...)
	local remote = c2s and c2s:FindFirstChild(name)
	if not remote then
		return false
	end
	local args = { ... }
	return pcall(function()
		return remote:InvokeServer(table.unpack(args))
	end)
end

-- Packs all return values (including nils) so the __namecall hook can preserve them.
local function pack(...)
	return { n = select("#", ...), ... }
end

local INTERVALO = 1.5
local JOIN_INTERVALO = 5

-- Fixed access key (letters and numbers). Change it here whenever you want.
local KEY = "YJ9IWS8WHFUS6RZZZC73"
-- Change KEY_AUTH_VERSION whenever you publish a new SatisHub version.
local KEY_AUTH_VERSION = "SatisHub-V3.7-AnimePurple"
local KEY_SESSION_SECONDS = 24 * 60 * 60

local function normalizeKey(s)
	return (s:upper():gsub("%s+", ""))
end

local state = {
	autoStart = false,
	autoSkip = false,
	autoReplay = false,
	autoLeave = false,
	autoCard = false,
	randomCard = false,
	autoJoinEvent = false,
	autoDayStage = false,
	autoNightStage = false,
	autoSpinSpecialBanner10 = false,
	autoCollectBattlePass = false,
	battlePassLastClaimAt = 0,
	nightMatchmakingId = "swordsmith_night", -- provisional, change if the server uses another ID
	autoJoinDailyChallenge = false,
    dailyResetAt = 0,
    dailyCompletedResetAt = 0,
    dailyJoinPending = false,
    dailyLockUntil = 0,
	randomPlace = false,
	placeRadius = "15",
	unitIds = "",
	transparent = false,
	autoUpgrade = false,
	autoScanUnits = false,
	antiAfk = false,
	minimizeKey = "RightShift",
	incognitoMode = false,
	autoExecTeleport = true,
	cardOption = "2",
	savedKey = "",
    keyValidUntil = 0,
    keyAuthVersion = "",
    earlyNoticeSeen = false,
	rgbEnabled = false,
	themeColor = "",
	themePreset = "GitHub",
    fpsBoost = false,
    farmingStats = {wins = 0, losses = 0, games = 0, gold = 0, gems = 0, xp = 0, seconds = 0},
}

-- ===== Anti-AFK: only acts when Roblox fires the local idle event =====
-- Avoids continuous input loops and does not interfere with normal play.
do
    local okService, virtualUser = pcall(function()
        return game:GetService("VirtualUser")
    end)
    local localPlayer = Players.LocalPlayer
    if okService and virtualUser and localPlayer then
        localPlayer.Idled:Connect(function()
            if not alive() or not state.antiAfk then return end
            local success, err = pcall(function()
                virtualUser:CaptureController()
                virtualUser:ClickButton2(Vector2.new(0, 0))
            end)
            if not success then
                warn("[SatisHub] Anti-AFK action failed: " .. tostring(err))
            end
        end)
    else
        warn("[SatisHub] Anti-AFK VirtualUser unavailable")
    end
end

-- ===== Settings saved to file (survive teleports) =====
local SAVE_FILE = "satishub_settings.json"

local function saveSettings()
	pcall(function()
		local copy = {}
		for k, v in pairs(state) do
			copy[k] = v
		end
		-- Auto Join Event is now saved like every other option: once you turn it ON,
		-- it stays ON after a teleport / new server.
		writefile(SAVE_FILE, HttpService:JSONEncode(copy))
	end)
end

local function loadSettings()
	pcall(function()
		if isfile(SAVE_FILE) then
			local data = HttpService:JSONDecode(readfile(SAVE_FILE))
			for k, v in pairs(data) do
				if state[k] ~= nil then
					state[k] = v
				end
			end
		end
	end)
	-- The saved value is kept. If it was ON before, it comes back ON.
end

loadSettings()

-- ===== Daily Challenge: global reset at 00:00 Europe/Lisbon =====
-- Europe/Lisbon observes GMT in winter and GMT+1 during summer time.
-- Every player uses the same absolute Unix reset timestamp, regardless of device timezone.
local dailyChallenge = {}
do
    local function now() return os.time() end
    local function isLisbonDST(ts)
        local d = os.date("!*t", ts)
        local month, day, hour = d.month, d.day, d.hour
        if month < 3 or month > 10 then return false end
        if month > 3 and month < 10 then return true end
        -- EU clock changes occur at 01:00 UTC on the LAST Sunday of March/October.
        local on31 = os.date("!*t", ts + (31 - day) * 86400)
        local lastSunday = 31 - (on31.wday - 1)
        if month == 3 then
            return day > lastSunday or (day == lastSunday and hour >= 1)
        end
        return day < lastSunday or (day == lastSunday and hour < 1)
    end
    local function nextResetAt(ts)
        -- First estimate next local midnight using the offset at the current instant.
        local offsetNow = isLisbonDST(ts) and 3600 or 0
        local secondsIntoDay = (ts + offsetNow) % 86400
        local estimate = ts + (86400 - secondsIntoDay)
        -- A DST switch near midnight can shift the target by one hour.
        local best
        for delta = -3600, 3600, 3600 do
            local candidate = estimate + delta
            local offsetAtCandidate = isLisbonDST(candidate) and 3600 or 0
            if candidate > ts and (candidate + offsetAtCandidate) % 86400 == 0 then
                if not best or candidate < best then best = candidate end
            end
        end
        return best or estimate
    end
    local function refreshReset()
        local current = now()
        local target = nextResetAt(current)
        local oldTarget = tonumber(state.dailyResetAt) or 0
        local oldLock = tonumber(state.dailyLockUntil) or 0
        -- Preserve completion only if it was locked for a period that has not ended.
        -- Earlier versions could store an incorrect long future deadline.
        if oldLock > current then
            if oldTarget > 0 and oldTarget <= current then
                state.dailyLockUntil = 0
                state.dailyCompletedResetAt = 0
                state.dailyJoinPending = false
            else
                state.dailyLockUntil = target
                state.dailyCompletedResetAt = target
            end
        elseif oldLock ~= 0 then
            state.dailyLockUntil = 0
            state.dailyCompletedResetAt = 0
            state.dailyJoinPending = false
        end
        if oldTarget ~= target then
            state.dailyResetAt = target
            saveSettings()
        end
        return target
    end
    function dailyChallenge.remaining()
        return math.max(0, refreshReset() - now())
    end
    function dailyChallenge.completed()
        refreshReset()
        return (tonumber(state.dailyLockUntil) or 0) > now()
    end
    function dailyChallenge.canJoin()
        return not dailyChallenge.completed()
    end
    function dailyChallenge.markFinished()
        if state.dailyJoinPending then
            dailyChallenge.markCompleted('game_finished')
        end
    end
    function dailyChallenge.markCompleted(reason)
        local target = refreshReset()
        state.dailyResetAt = target
        state.dailyLockUntil = target
        state.dailyCompletedResetAt = target
        state.dailyJoinPending = false
        saveSettings()
        print('[SatisHub] Daily Challenge COMPLETED (' .. tostring(reason) .. ') until next Lisbon midnight UTC timestamp ' .. tostring(target))
    end
    function dailyChallenge.requested()
        state.dailyJoinPending = true
        saveSettings()
    end
    -- Listen for server timer for diagnostics only: the requested reset is
    -- the shared 00:00 Europe/Lisbon instant, not a sliding 24h estimate.
    local serverEvents = endpoints and endpoints:FindFirstChild('server_to_client')
    task.spawn(function()
        if not serverEvents then return end
        local ev = serverEvents:WaitForChild('daily_challenge_remaining_time_changed', 30)
        if ev and ev:IsA('RemoteEvent') then
            ev.OnClientEvent:Connect(function(seconds)
                if not alive() then return end
                local serverRemaining = tonumber(seconds)
                if serverRemaining and math.abs(serverRemaining - dailyChallenge.remaining()) > 180 then
                    warn('[SatisHub] Daily server countdown differs from configured 00:00 Lisbon reset by over 3 minutes: ' .. tostring(serverRemaining))
                end
            end)
        end
    end)
    task.spawn(function()
        if not serverEvents then return end
        local ev = serverEvents:WaitForChild('game_finished', 30)
        if ev and ev:IsA('RemoteEvent') then
            ev.OnClientEvent:Connect(function()
                if alive() then dailyChallenge.markFinished() end
            end)
        end
    end)
    refreshReset()
end

-- Started by a queued teleport (auto execute)?
local fromQueue = env.SatisHubFromQueue and true or false
if fromQueue then
	env.SatisHubFromQueue = nil
	-- "Auto Execute On Teleport" is OFF: do not run
	if not state.autoExecTeleport then
		return
	end
end

-- ===== Auto execute on teleport / server change =====
-- Unique marker used to detect whether the saved satishub.lua is this updated version.
local SCRIPT_BUILD = "SatisHub-V3.9.16-Theme-Outlines"
-- Option A: put your raw script URL here (GitHub raw, pastebin raw, etc.)
   local SCRIPT_URL = "https://raw.githubusercontent.com/satisxx/anime-adventuresv3/main/satishubv3.lua"
-- Option B (if URL is empty): save this script in your executor's workspace folder.
-- The main name is "satishub.lua"; the other names are accepted too (some phones add .txt when saving).
local SCRIPT_FILE = "satishubv3.lua"
local SCRIPT_FILE_NAMES = {
    "satishubv3.lua",
}

local queueFn = queue_on_teleport
	or (syn and syn.queue_on_teleport)
	or (fluxus and fluxus.queue_on_teleport)

-- Reads the saved copy of this script (returns content, fileName)
local function readOwnFile()
	if not (isfile and readfile) then
		return nil
	end
	local firstOld
	for _, name in ipairs(SCRIPT_FILE_NAMES) do
		local okR, content = pcall(function()
			if isfile(name) then
				return readfile(name)
			end
		end)
		if okR and type(content) == "string" and #content > 0 then
			if content:find(SCRIPT_BUILD, 1, true) then
				return content, name, true
			end
			firstOld = firstOld or { content, name }
		end
	end
	if firstOld then
		return firstOld[1], firstOld[2], false
	end
	return nil
end

if SCRIPT_URL == "" and not readOwnFile() then
	warn("[SatisHub] Auto execute needs SCRIPT_URL filled in or the file '" .. SCRIPT_FILE .. "' saved in your executor's workspace folder.")
end

-- Code that runs in the next server: loads only the current repository.
-- Never fall back to old local files or alternate GitHub repositories.
local function buildQueuedCode()
    -- Runs in the NEW game, not in the old server.
    -- Never use a saved embedded copy: always prefer the latest GitHub script.
    local parts = {
        "repeat task.wait() until game:IsLoaded()",
        "task.wait(3)",
        "local env = (type(getgenv) == 'function' and getgenv()) or _G",
        "env.SatisHubFromQueue = true",
        [[local function runSource(source, label)
            if type(source) ~= "string" or source == "" then
                return false, label .. ": empty response"
            end
            if type(loadstring) ~= "function" then
                return false, "loadstring unavailable in executor"
            end
            local chunk, compileError = loadstring(source)
            if type(chunk) ~= "function" then
                return false, label .. " compile: " .. tostring(compileError)
            end
            local ok, err = pcall(chunk)
            if not ok then return false, label .. " runtime: " .. tostring(err) end
            return true
        end]],
        "local ok, err = false, 'no script source available'",
    }
    if SCRIPT_URL ~= "" then
        parts[#parts + 1] = ("local fetched, result = pcall(function() return game:HttpGet(%q) end); if fetched then ok, err = runSource(result, 'GitHub') else err = 'download: ' .. tostring(result) end"):format(SCRIPT_URL)
    end
    -- Never load local files as a fallback: they could contain the obsolete repository build.
    parts[#parts + 1] = 'if not ok then env.SatisHubFromQueue = nil; warn("[SatisHub] auto execute failed: " .. tostring(err)) end'
    return table.concat(parts, "\n")
end

-- Shown in the About tab and in the startup notice so you can see if auto execute is actually possible
local autoExecStatus
if type(queueFn) ~= "function" then
    autoExecStatus = "Auto execute unavailable in this executor (use autoexec manually)."
else
    autoExecStatus = "Auto execute: current GitHub repository only"
end
local execName = "unknown"
pcall(function()
	if identifyexecutor then
		execName = tostring((identifyexecutor()))
	end
end)
autoExecStatus = autoExecStatus .. " [" .. execName .. "]"
print("[SatisHub] " .. autoExecStatus)

-- ===== Unit placement learning =====
-- The unit IDs and positions change per account/map, so the script learns them:
-- every time YOU place a unit manually, the ID and position used by the game are recorded.
-- It also scans the inventory / unit folders, so auto place can work before the first manual unit.
local learned = env.SatisHubLearned
if not learned then
	learned = { ids = {}, confirmed = {}, likely = {}, manual = {}, count = 0, positions = {} }
	env.SatisHubLearned = learned
end
learned.ids = learned.ids or {}
learned.confirmed = learned.confirmed or {}
learned.likely = learned.likely or {}
learned.manual = learned.manual or {}
learned.positions = learned.positions or {}
learned.count = learned.count or 0
-- Positions belong to a specific map/server; carrying them between Roblox
-- places causes placement attempts at coordinates from the previous map.
if learned.positionsPlaceId ~= game.PlaceId or learned.positionsJobId ~= game.JobId then
    learned.positions = {}
    learned.positionsPlaceId = game.PlaceId
    learned.positionsJobId = game.JobId
end

-- Scans YOUR player and GUI for unit IDs (format {xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx}):
-- instance names, StringValues and attributes. Finds all your units, not only the one you placed.
local UUID_PATTERN = "^{%x+%-%x+%-%x+%-%x+%-%x+}$"
local lastScan = 0

local function addUnitId(id, confirmed, likely)
	if type(id) ~= "string" or not id:match(UUID_PATTERN) then
		return false
	end
	if confirmed then
		learned.confirmed[id] = true
	end
	if likely then
		learned.likely[id] = true
	end
	if not learned.ids[id] then
		learned.ids[id] = true
		learned.count = learned.count + 1
		return true
	end
	return false
end

-- Finds UUID strings inside tables/strings returned by the game's remotes.
local function collectUuids(value, depth, seen, likely)
	depth = depth or 0
	if depth > 5 then
		return
	end
	local t = type(value)
	if t == "string" then
		addUnitId(value, false, likely)
	elseif t == "table" then
		seen = seen or {}
		if seen[value] then
			return
		end
		seen[value] = true
		for k, v in pairs(value) do
			if type(k) == "string" then
				addUnitId(k, false, likely)
			end
			if type(v) == "string" then
				addUnitId(v, false, likely)
			elseif type(v) == "table" then
				collectUuids(v, depth + 1, seen, likely)
			end
		end
	end
end

local HOOK_VERSION = 2
local DIAGNOSTIC_DISABLE_HOOK = true
local installedHookVersion = tonumber(env.SatisHubHookVersion) or 0
if not DIAGNOSTIC_DISABLE_HOOK and installedHookVersion < HOOK_VERSION and hookmetamethod and getnamecallmethod then
	local okHook = pcall(function()
		local old
		old = hookmetamethod(game, "__namecall", (newcclosure or function(f) return f end)(function(self, ...)
			local method = getnamecallmethod()
			if method == "InvokeServer" and typeof(self) == "Instance" and not (checkcaller and checkcaller()) then
				local args = { ... }
				local remoteName = self.Name
				if remoteName == "spawn_unit" and not env.SatisHubAutoPlacing then
					local id, cf = args[1], args[2]
					if type(id) == "string" then
						addUnitId(id, true, true)
					end
					if typeof(cf) == "CFrame" then
						local list = learned.positions
						list[#list + 1] = cf.Position
						if #list > 30 then
							table.remove(list, 1)
						end
					end
				end
				local results = pack(old(self, ...))
				-- Inventory / shop responses often contain the unit UUIDs. Capturing them
				-- here means auto place works even before you manually place the first unit.
				local n = remoteName:lower()
				if n:find("unit") or n:find("spawn") or n:find("inventory") or n:find("shop") or n:find("roster") or n:find("owned") or n:find("data") or n:find("save") or n:find("load") or n:find("profile") or n:find("team") or n:find("deck") then
					pcall(function()
						local seen = {}
						for i = 1, results.n do
							collectUuids(results[i], 0, seen, true)
						end
					end)
				end
				return table.unpack(results, 1, results.n)
			end
			return old(self, ...)
		end))
	end)
	if okHook then
		env.SatisHubHooked = true
		env.SatisHubHookVersion = HOOK_VERSION
	end
end

-- Scans a whole instance tree for UUIDs (names, StringValues and attributes).
local function scanInstanceTree(root, likely)
	if not root then
		return
	end
	local n = 0
    local pending = {root}
    while #pending > 0 do
        local inst = table.remove(pending)
        n = n + 1
        -- Spread scanning across frames to prevent periodic lobby freezes.
        if n % 80 == 0 then
            task.wait(0.03)
            if not alive() then return end
        end
        for _, child in ipairs(inst:GetChildren()) do
            pending[#pending + 1] = child
        end
		addUnitId(inst.Name, false, likely)
		if inst:IsA("StringValue") then
			addUnitId(inst.Value, false, likely)
		end
		if inst:IsA("LuaSourceContainer") then
			-- In some games the unit IDs are written in a ModuleScript table.
			-- Source access is blocked in live games, so this is best-effort.
			local okSrc, source = pcall(function()
				return inst.Source
			end)
			if okSrc and type(source) == "string" and #source > 0 then
				for id in source:gmatch("{%x+%-%x+%-%x+%-%x+%-%x+}") do
					addUnitId(id, false, likely)
				end
			end
		end
		for _, v in pairs(inst:GetAttributes()) do
			addUnitId(v, false, likely)
		end
	end
end

local scanning = false
local function scanUnitIds(full)
	if scanning then
		return 0
	end
	scanning = true
	lastScan = os.clock()
	local before = learned.count
	pcall(function()
		scanInstanceTree(Players.LocalPlayer, true)
		if full ~= false then
			scanInstanceTree(ReplicatedStorage, false)
		end
		local unitsFolder = workspace:FindFirstChild("_UNITS")
		if unitsFolder then
			scanInstanceTree(unitsFolder, false)
		end
		-- Scan likely unit / placement folders in the workspace, but not the whole map.
		for _, inst in ipairs(workspace:GetChildren()) do
			local name = inst.Name:lower()
			if name:find("unit") or name:find("place") or name:find("tower") or name:find("base") or name:find("plot") then
				scanInstanceTree(inst, false)
			end
		end
	end)
	scanning = false
	return learned.count - before
end

-- Auto Scan Units: periodic lightweight inventory scans, without hooks or repeated full map scans.
-- The setting survives teleports through the existing saveSettings/loadSettings logic.
local AUTO_SCAN_INTERVAL = 35
local autoScanNextAt = 0
local function requestAutoScan()
    autoScanNextAt = 0
end

task.spawn(function()
    while alive() do
        if state.autoScanUnits and os.clock() >= autoScanNextAt then
            autoScanNextAt = os.clock() + AUTO_SCAN_INTERVAL
            -- scanUnitIds already prevents simultaneous scans.
            local ok, count = pcall(scanUnitIds, false)
            if ok and count > 0 then
                print(("[SatisHub] Auto Scan Units: found %d new ID(s)"):format(count))
            elseif not ok then
                warn("[SatisHub] Auto Scan Units failed: " .. tostring(count))
            end
        end
        task.wait(1)
    end
end)

-- Scan once after loading so the IDs are available even if auto place is turned on later.
task.spawn(function()
	task.wait(1)
	if not alive() then
		return
	end
    -- An unconditional full ReplicatedStorage + map scan on every lobby teleport
    -- causes visible frame stalls in large experiences. Scan on demand only.
    if state.randomPlace or state.autoScanUnits then
        scanUnitIds(false)
    end
end)

local clearQueueFn = clear_queue_on_teleport or clearqueueonteleport or (syn and syn.clear_queue_on_teleport)

local function queueSelf()
    if state.autoExecTeleport and type(queueFn) == "function" then
        -- Replaces previously queued code when executor supports clearing.
        if type(clearQueueFn) == "function" then
            pcall(clearQueueFn)
        elseif not env.SatisHubQueueClearNotice then
            env.SatisHubQueueClearNotice = true
            warn("[SatisHub] Cannot clear previously queued code in this executor. Restart executor if an old build still launches.")
        end
        local ok, err = pcall(queueFn, buildQueuedCode())
        if not ok then warn("[SatisHub] Could not queue teleport script: " .. tostring(err)) end
    end
end

local function setAutoExecTeleport(v)
    if v then
        queueSelf()
    elseif type(clearQueueFn) == "function" then
        pcall(clearQueueFn)
    end
end

-- Register once now. Do not queue repeatedly during the teleport itself.
queueSelf()

-- ===== Look =====
-- Black background (changeable in Settings), grey controls, RGB borders. Green only means "ON".
local ON_COLOR = Color3.fromRGB(67, 158, 118)
local ERROR_COLOR = Color3.fromRGB(240, 70, 70)
local OFF_STROKE = Color3.fromRGB(66, 70, 87)
local DEFAULT_THEME = Color3.fromRGB(19, 21, 28)
local WHITE = Color3.new(1, 1, 1)

-- RGB palette (first and last colors match so the rotation loops smoothly)
local RAINBOW = ColorSequence.new({
	ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)),
	ColorSequenceKeypoint.new(0.17, Color3.fromRGB(255, 255, 0)),
	ColorSequenceKeypoint.new(0.33, Color3.fromRGB(0, 255, 0)),
	ColorSequenceKeypoint.new(0.5, Color3.fromRGB(0, 255, 255)),
	ColorSequenceKeypoint.new(0.67, Color3.fromRGB(0, 0, 255)),
	ColorSequenceKeypoint.new(0.83, Color3.fromRGB(255, 0, 255)),
	ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0)),
})

-- Preset themes. All colors are local UI choices; gameplay logic is untouched.
local THEME_PRESETS = {
    {id="GitHub",    name="GitHub",   base=Color3.fromRGB(13,17,23),  sidebar=Color3.fromRGB(18,23,31),  panel=Color3.fromRGB(23,29,39),  control=Color3.fromRGB(31,39,50),  accent=Color3.fromRGB(86,156,214), muted=Color3.fromRGB(150,162,178), text=Color3.fromRGB(238,244,251)},
    {id="Vampire",   name="Vampire",  base=Color3.fromRGB(11,8,12),   sidebar=Color3.fromRGB(21,9,16),   panel=Color3.fromRGB(27,14,22),  control=Color3.fromRGB(43,24,33),  accent=Color3.fromRGB(207,53,81),  muted=Color3.fromRGB(179,149,157), text=Color3.fromRGB(255,235,239)},
    {id="Midnight",  name="Midnight", base=Color3.fromRGB(10,12,25),  sidebar=Color3.fromRGB(16,21,40),  panel=Color3.fromRGB(20,27,51),  control=Color3.fromRGB(34,42,70),  accent=Color3.fromRGB(109,131,255),muted=Color3.fromRGB(164,176,208), text=Color3.fromRGB(240,244,255)},
    {id="Amethyst",  name="Amethyst", base=Color3.fromRGB(23,14,36),  sidebar=Color3.fromRGB(31,19,49),  panel=Color3.fromRGB(40,25,61),  control=Color3.fromRGB(56,34,81),  accent=Color3.fromRGB(183,109,235),muted=Color3.fromRGB(188,163,209), text=Color3.fromRGB(251,241,255)},
    {id="Forest",    name="Forest",   base=Color3.fromRGB(10,22,18),  sidebar=Color3.fromRGB(15,35,28),  panel=Color3.fromRGB(19,43,35),  control=Color3.fromRGB(28,57,47),  accent=Color3.fromRGB(82,185,139),muted=Color3.fromRGB(156,187,172), text=Color3.fromRGB(234,255,243)},
    {id="Ocean",     name="Ocean",    base=Color3.fromRGB(8,21,30),   sidebar=Color3.fromRGB(11,31,44),  panel=Color3.fromRGB(14,40,56),  control=Color3.fromRGB(24,56,75),  accent=Color3.fromRGB(68,177,214),muted=Color3.fromRGB(152,188,205), text=Color3.fromRGB(232,250,255)},
    {id="Sunset",    name="Sunset",   base=Color3.fromRGB(29,17,18),  sidebar=Color3.fromRGB(43,24,26),  panel=Color3.fromRGB(52,30,30),  control=Color3.fromRGB(72,40,37),  accent=Color3.fromRGB(248,143,91),muted=Color3.fromRGB(211,174,157), text=Color3.fromRGB(255,241,224)},
    {id="Rose",      name="Rose",     base=Color3.fromRGB(27,17,28),  sidebar=Color3.fromRGB(40,25,40),  panel=Color3.fromRGB(52,32,51),  control=Color3.fromRGB(70,44,66),  accent=Color3.fromRGB(240,128,171),muted=Color3.fromRGB(212,174,191), text=Color3.fromRGB(255,237,248)},
    {id="Slate",     name="Slate",    base=Color3.fromRGB(19,24,29),  sidebar=Color3.fromRGB(27,33,40),  panel=Color3.fromRGB(35,42,50),  control=Color3.fromRGB(47,56,64),  accent=Color3.fromRGB(157,181,198),muted=Color3.fromRGB(167,180,187), text=Color3.fromRGB(241,246,251)},
}
local function findTheme(id)
    for _, theme in ipairs(THEME_PRESETS) do
        if theme.id == id then return theme end
    end
    return THEME_PRESETS[1]
end
local currentPalette = findTheme(state.themePreset)
local currentTheme = currentPalette.base
-- Inactive outlines also use the selected palette, rather than a fixed violet/grey.
OFF_STROKE = currentPalette.accent:Lerp(currentPalette.control, 0.66)

-- Minimized icon uses a text-only S to avoid extra image decoding.

local function b64decode(data)
	local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	local lookup = {}
	for i = 1, #chars do
		lookup[chars:sub(i, i)] = i - 1
	end
	data = data:gsub("[^%w%+/=]", "")
	local out = {}
	local buf, bits = 0, 0
	for i = 1, #data do
		local c = data:sub(i, i)
		if c == "=" then
			break
		end
		buf = buf * 64 + lookup[c]
		bits = bits + 6
		if bits >= 8 then
			bits = bits - 8
			local byte = math.floor(buf / 2 ^ bits)
			out[#out + 1] = string.char(byte % 256)
			buf = buf % 2 ^ bits
		end
	end
	return table.concat(out)
end

-- Lightweight raster PNG icons (not SVG, particles, or per-frame effects).
-- Image assets are written once; when executor custom assets are unavailable, labels remain visible.
local makeEventThumbnail, getMiniPhotoAsset
do
    local images = {
        main = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAGvUlEQVR4nO1Zv48kRxX+XnXP9OztD/vskxDkzsgROEC2bAnd2hbRSc4cI5EgkSEWC4mEv8IR1loiOHEs2MBs4PDszIkTYIU5iZs777q7p6u6qusj6Opx3+7O7Mzc/Niz55NaPVJXV7/36tX3vlcDbLDBBhtssMEGG6wJJGXdNqwFJKPm9yEZfasC0Xae5POt39/8IJBUAHBa8HVX8UNt+W9refvBA26H59HkGZ5RkJTGeW35hrZ0JJlpWk8yNzw6OeULYew3KwgkFUnVJ+NhybtV7XCVFjSZps00vSdZOj4607wd3ums2+6FoFlNktHQ8E9h1V2q6wxgHQymBW3pSWPpzjLut999ZtE4cHLCF4blyPky0yyD43/NNA8yTW9cHYSipDeWNtd8M8yhnklyJJkAwJnm7dLxkQ8rnxlqkgwBicOYN0pHqy2rtGA5NKyqeszdfp9xCEK8Xo+mRJvszjT3S1endlrQ5poVSYatEJFU/yR7YextY+vnac0LrgnUwUE937XfEo3jfTLWJQ+GJa1x5FdFfR+WtLrkQT+sZjO+Iby04Gul40fnt0rp+FFa8DUAuH9dyZEcpeqI7HLNqiG30tGe6RG5XdjXzeoeHFC1+MKlmpYkjWXVqhDJ6j2cgLbxRWO8oc403SXlbazxTRD7/a/L5bAul6W2rEpH26oQ14Mcx6Zvi+xOTqYXOG0OyTXfNLauDGlBM2kbrQWNQ2cZ90cEVtDm5kmya4+9DnM/NVa1SovOroVg1ft0UfyyEFzK1IYuLeqavSymvqzCZJp+2gqzENy/PB1tqmvV5ioenS6xVrc1xlDz18OSRZDPTi+bHNuytiGk0MU5W9EXlsePH/O5MHZpe7HNPemQbxtLMyxZZbq+zqvMhcjnkazNallbWFaZZpmbuovLDb22/DIz/M/pKW82hj71hy+3pQMAmeavSD7INPWwJIclmRasMl2TY7EI+dw4wT7jTD8ha522pKlCc6PpQ3+fDwbca7+7aDQByA3fbSpCbmo7QrNVNfLZVfwwLfhqeG/sdpi0TxTJ7vBHuLud4DfeQ0oLt9VDJEBZObwtgofdLsRWAAC7SGcngYQHQBG4rS4ggt/lBu9tJ1AAVG7gIoXXd3r4e1rwFRHx4zJhUgD4wQeofIX3jINRCtjqIWaFLwuHt24k8j6AXe9H41ctSwUABQAJvduTd4oSR1sJIhEQALTFPTh8FjLAT5ztMjSpkxX8Ces0PzoN53anp7yZG55pR2pH5oZnq9oCmeZBsCcP93ebb2rN/aBNjg4PR0pxrD0TWTKkTiwifyksXylSfHrrlnx1eMjIOVTXpS8l4UWEn3/OpNeTe6nlqybFJ3fuSEVSicjY1b+yTIiIC5Mc1x+jEpFqMOACXVgMXnoJ/pCMdkX6QL3yk5wHJnPACA2JhFSay3OScv8+O+RU19xa4o5I1dgqIlfaOrVQEJGqcWRWo1rGTF0prkrdSWhsnQZLP2hsnO/3Gf/wZfwSCl3nxg732wmiTONjEfnb0wRhWiw1ACFb5OFD7tzYwx+SDvYBILkiwbsdVJnmTwHcIxnNsqKzYtkZEIuIzTR/fqOL/dygEEFcszYqEtLUbBICICbBXoKuCN4fDPDdW7eQTbuf5zJwGZOehwi6qIVITKKzPaZRLizgPVh5EEAlAhERLktXACsKAAmirji2GwO5wTGAYxFEADwJiiAh8Qul0BVZnapc6b8tIqg6EVA6/HmnJ78//zw3/JlSSLhCibGWv5tEsEOy81+g8z3AAeAXX2APq+8n1hOAIF0t66V2IsLBgCvrJttY35n6NcEmAOs2YN1YaACUgjTq79z9AprnzRilLhLgLPPNbfMiJysKWBGhiPim+Qn383q+/dyLCIviYqM0w3xzY5FVQJLncXMwYKwUxNdqLh4M6ESwRdRylwBEsBVOj+LHj1l5D2ILu3iyDF4530KMnvWFRpcPBty7sYt/RTFuWlvreQEyyNfnBY3WJ5EoQcL6DE88YURg2r0A6uDsNCqQBK+azxN2O0GcGxzs9OS3JDsiMlM5nTsDlIJ4YE84SkeJYuxeNtb7WuMDAAEqhUQpXOgInAODbAYAXDVfGCsi2J7bj1lfCM2JGgygBTjqRVBKQXU647NJKaDTgTSXGvPV9pir5osiSJKgays4evwjkOPM3DAXozZMfHyM6Acv44+dCD82Fl5kNWWVBJSCjxVcofHOczsy97nB3CWl3aOT3APAR49Wp+VffBH47H/w3/+OZKs4OboUy+zTZ7DhqbJuIQ6sMxDLOinaYIMNNtjg24D/A+6MhToPcmUsAAAAAElFTkSuQmCC",
        player = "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",
        settings = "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",
        misc = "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",
        about = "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",
        demon = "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",
        event = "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",
        halloween = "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",
        mini = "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",
    }
    local assets = {}
    local function getImageAsset(kind)
        if assets[kind] ~= nil then return assets[kind] or nil end
        assets[kind] = false
        local ok, result = pcall(function()
            local assetFn = getcustomasset or getsynasset
            if type(writefile) ~= "function" or type(assetFn) ~= "function" then return nil end
            local name = "satishub_v311_" .. kind .. (kind == "mini" and ".jpg" or ".png")
            writefile(name, b64decode(images[kind]))
            return assetFn(name)
        end)
        if ok and result then assets[kind] = result end
        return assets[kind] or nil
    end
    getMiniPhotoAsset = function() return getImageAsset("mini") end
    makeEventThumbnail = function(parentObj, kind, position, size)
        local icon = Instance.new("ImageLabel")
        icon.Name = "SatisEventIcon_" .. kind
        icon.Size = UDim2.fromOffset(size, size)
        icon.Position = position
        icon.BackgroundTransparency = 1
        icon.ScaleType = Enum.ScaleType.Fit
        icon.Image = getImageAsset(kind) or ""
        icon.Parent = parentObj
        if icon.Image == "" then
            local fallback = Instance.new("TextLabel")
            fallback.Size = UDim2.fromScale(1,1)
            fallback.BackgroundTransparency = 1
            fallback.Font = Enum.Font.GothamBold
            fallback.Text = ({main="⌂",event="☼",demon="⚔",halloween="◉",player="◯",settings="⚙",misc="✦",about="i"})[kind] or "·"
            fallback.TextColor3 = Color3.new(1,1,1)
            fallback.TextSize = 17
            fallback.Parent = icon
        end
        return icon
    end
end


-- Stop a mini-game left running by a previous execution of the script.
if env.SatisHubGameCleanup then
	pcall(env.SatisHubGameCleanup)
	env.SatisHubGameCleanup = nil
end
pcall(function()
	game:GetService("ContextActionService"):UnbindAction("SatisHubMiniGame")
end)

-- Remove old instances if the script is executed again
local parent = (gethui and gethui()) or Players.LocalPlayer:WaitForChild("PlayerGui")
for _, n in ipairs({ "SatisHub", "SatisHubBlack", "SatisHubESP", "SatisHubFarmingStats" }) do
	local old = parent:FindFirstChild(n)
	if old then
		old:Destroy()
	end
end

-- FPS BOOST overlay (black screen)
local blackGui = Instance.new("ScreenGui")
blackGui.Name = "SatisHubBlack"
blackGui.ResetOnSpawn = false
blackGui.IgnoreGuiInset = true
blackGui.DisplayOrder = 5
blackGui.Parent = parent

local black = Instance.new("Frame")
black.Size = UDim2.fromScale(1, 1)
black.BackgroundColor3 = currentPalette.base
black.BorderSizePixel = 0
black.Visible = false
black.Parent = blackGui


-- Farming Stats dashboard and reversible low-graphics mode.
-- Kept inside a function so this large script does not exceed Luau's local-register limit.
local function initFarmingDashboard()
    local stats = state.farmingStats
    if type(stats) ~= "table" then stats = {} end
    for _, key in ipairs({"wins", "losses", "games", "gold", "gems", "xp", "seconds"}) do
        stats[key] = tonumber(stats[key]) or 0
    end
    state.farmingStats = stats
    local started = os.clock()
    local lastFlush = started
    local finished = false
    local statsGui = Instance.new("ScreenGui")
    statsGui.Name = "SatisHubFarmingStats"
    statsGui.ResetOnSpawn = false
    statsGui.IgnoreGuiInset = true
    statsGui.DisplayOrder = 7 -- higher than the black screen, lower than SatisHub controls
    statsGui.Enabled = false
    statsGui.Parent = parent

    -- Close the stats overlay even when the minimize hotkey is unavailable.
    local disableFromStats
    local panel = Instance.new("Frame")
    panel.AnchorPoint = Vector2.new(0.5, 0.5)
    panel.Position = UDim2.fromScale(0.5, 0.5)
    panel.Size = UDim2.fromOffset(346, 251)
    panel.BackgroundColor3 = currentPalette.base
    panel.BorderSizePixel = 0
    panel.Parent = statsGui
    Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 14)
    local closeStats = Instance.new("TextButton")
    closeStats.Name = "CloseStats"
    closeStats.AnchorPoint = Vector2.new(1, 0)
    closeStats.Position = UDim2.new(1, -8, 0, 7)
    closeStats.Size = UDim2.fromOffset(28, 28)
    closeStats.Text = "X"
    closeStats.Font = Enum.Font.GothamBold
    closeStats.TextSize = 14
    closeStats.TextColor3 = Color3.fromRGB(255, 255, 255)
    closeStats.BackgroundColor3 = currentPalette.control
    closeStats.BorderSizePixel = 0
    closeStats.ZIndex = 12
    closeStats.Parent = panel
    Instance.new("UICorner", closeStats).CornerRadius = UDim.new(0, 7)
    closeStats.MouseButton1Click:Connect(function()
        if disableFromStats then disableFromStats() end
    end)
    local outline = Instance.new("UIStroke", panel)
    outline.Color = currentPalette.accent
    outline.Thickness = 2
    local layout = Instance.new("UIListLayout", panel)
    layout.Padding = UDim.new(0, 9)
    layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    local pad = Instance.new("UIPadding", panel)
    pad.PaddingTop = UDim.new(0, 18)
    pad.PaddingLeft = UDim.new(0, 16)
    pad.PaddingRight = UDim.new(0, 16)
    local function label(text, order, size, color)
        local line = Instance.new("TextLabel")
        line.LayoutOrder = order
        line.Size = UDim2.new(1, 0, 0, 25)
        line.BackgroundTransparency = 1
        line.Text = text
        line.TextColor3 = color or Color3.fromRGB(230, 230, 230)
        line.Font = Enum.Font.GothamBold
        line.TextSize = size or 16
        line.TextXAlignment = Enum.TextXAlignment.Center
        line.Parent = panel
        return line
    end
    local fpsTitle = label("SATISHUB   •   FPS BOOST", 1, 18, currentPalette.accent)
    local uptime = label("Farming time: 00:00:00", 2)
    local games = label("Games: 0   |   Wins: 0   |   Losses: 0", 3)
    local rewards = label("Gold: 0   |   Gems: 0", 4)
    local experience = label("XP: 0", 5)
    local fpsHint = label("", 6, 11, currentPalette.muted)
    fpsHint.Visible = false
    local function updateTheme()
        panel.BackgroundColor3 = currentPalette.base
        closeStats.BackgroundColor3 = currentPalette.control
        outline.Color = currentPalette.accent
        fpsTitle.TextColor3 = currentPalette.accent
        fpsHint.TextColor3 = currentPalette.muted
        black.BackgroundColor3 = currentPalette.base
    end

    local function elapsed()
        return math.max(0, math.floor(os.clock() - started))
    end
    local function display()
        local secs = stats.seconds + elapsed()
        uptime.Text = ("Farming time: %02d:%02d:%02d"):format(math.floor(secs/3600), math.floor(secs/60)%60, secs%60)
        games.Text = ("Games: %d   |   Wins: %d   |   Losses: %d"):format(stats.games, stats.wins, stats.losses)
        rewards.Text = ("Gold: %d   |   Gems: %d"):format(stats.gold, stats.gems)
        experience.Text = ("XP: %d"):format(stats.xp)
    end
    local folder = endpoints and endpoints:FindFirstChild("server_to_client")
    local finishedEvent = folder and folder:FindFirstChild("game_finished")
    if finishedEvent and finishedEvent:IsA("RemoteEvent") then
        finishedEvent.OnClientEvent:Connect(function(data)
            if not alive() or finished then return end
            if type(data) ~= "table" then return end
            finished = true
            stats.games = stats.games + 1
            if data.victory == true then stats.wins = stats.wins + 1 else stats.losses = stats.losses + 1 end
            stats.gold = stats.gold + (tonumber(data.gold_reward) or 0)
            stats.gems = stats.gems + (tonumber(data.gem_reward) or 0)
            stats.xp = stats.xp + (tonumber(data.xp_reward) or 0)
            -- Commit elapsed time once, so teleport auto-exec doesn't reset the timer.
            stats.seconds = stats.seconds + elapsed()
            started = os.clock()
            saveSettings()
            display()
        end)
    end
    task.spawn(function()
        while alive() do
            display()
            if os.clock() - lastFlush >= 30 then
                stats.seconds = stats.seconds + elapsed()
                started = os.clock()
                lastFlush = os.clock()
                saveSettings()
            end
            task.wait(1)
        end
    end)

    local lighting = game:GetService("Lighting")
    local oldGraphics = {}
    local applied = false
    local function setLowGraphics(enabled)
        if enabled == applied then return end
        applied = enabled
        if enabled then
            -- Snapshot only values we modify, so OFF restores original graphics.
            local ok, shadows = pcall(function() return lighting.GlobalShadows end)
            if ok then
                oldGraphics.shadows = shadows
                pcall(function() lighting.GlobalShadows = false end)
            end
            oldGraphics.effects = {}
            for _, inst in ipairs(lighting:GetChildren()) do
                if inst:IsA("PostEffect") then
                    local ok2, value = pcall(function() return inst.Enabled end)
                    if ok2 then
                        table.insert(oldGraphics.effects, {instance = inst, enabled = value})
                        pcall(function() inst.Enabled = false end)
                    end
                end
            end
        else
            if oldGraphics.shadows ~= nil then
                pcall(function() lighting.GlobalShadows = oldGraphics.shadows end)
            end
            for _, item in ipairs(oldGraphics.effects or {}) do
                if item.instance and item.instance.Parent then
                    pcall(function() item.instance.Enabled = item.enabled end)
                end
            end
            oldGraphics = {}
        end
    end
    local function applyBoost(enabled)
        statsGui.Enabled = enabled
        setLowGraphics(enabled)
        black.Visible = enabled
        local ok, err = pcall(function()
            RunService:Set3dRenderingEnabled(not enabled)
        end)
        if not ok then warn("[SatisHub] FPS Boost: " .. tostring(err)) end
        if enabled then display() end
    end
    disableFromStats = function()
        -- Also update the Settings toggle when available.
        if type(env.SatisHubSetFpsBoostOff) == "function" then
            env.SatisHubSetFpsBoostOff()
        else
            state.fpsBoost = false
            applyBoost(false)
            saveSettings()
        end
    end
    return applyBoost, updateTheme
end
local setFpsBoost, updateFpsBoostTheme = initFarmingDashboard()

-- Main GUI container
local gui = Instance.new("ScreenGui")
gui.Name = "SatisHub"
gui.ResetOnSpawn = false
gui.DisplayOrder = 10 -- above the black overlay
gui.Parent = parent

-- ===== Helpers (corners + animated RGB borders) =====
local function corner(inst, r)
	Instance.new("UICorner", inst).CornerRadius = UDim.new(0, r or 6)
end

local rgbGradients = {} -- every RGB border registers here and is rotated by one loop

local function addRgbStroke(inst, thickness)
	local stroke = Instance.new("UIStroke")
	stroke.Color = currentPalette.accent
	stroke.Thickness = math.min(thickness or 1, 1)
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = inst
	local grad = Instance.new("UIGradient")
	grad.Color = RAINBOW
	grad.Parent = stroke
	rgbGradients[#rgbGradients + 1] = grad
	grad.Enabled = false
	return stroke, grad
end

-- UI borders are static by default. If RGB is enabled, refresh at 8 Hz,
-- not every RenderStepped (which created unnecessary work in the old build).
task.spawn(function()
    local rot = 0
    while alive() do
        task.wait(state.rgbEnabled and 0.125 or 2)
        if state.rgbEnabled then
            rot = (rot + 10) % 360
            for i = #rgbGradients, 1, -1 do
                local g = rgbGradients[i]
                if not g.Parent then
                    table.remove(rgbGradients, i)
                elseif g.Enabled then
                    g.Rotation = rot
                end
            end
        end
    end
end)

-- ===== First-time notice (only after successful key verification) =====
local function showFirstKeyNotice()
    if state.earlyNoticeSeen then return end
	local acknowledged = false

	local nCard = Instance.new("Frame")
	nCard.Size = UDim2.fromOffset(330, 0)
	nCard.AutomaticSize = Enum.AutomaticSize.Y
	nCard.AnchorPoint = Vector2.new(0.5, 0.5)
	nCard.Position = UDim2.fromScale(0.5, 0.5)
	nCard.BackgroundColor3 = currentTheme
	nCard.BorderSizePixel = 0
	nCard.Parent = gui
	corner(nCard, 14)
	addRgbStroke(nCard, 3)

	local nLayout = Instance.new("UIListLayout")
	nLayout.Padding = UDim.new(0, 10)
	nLayout.SortOrder = Enum.SortOrder.LayoutOrder
	nLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	nLayout.Parent = nCard

	local nPad = Instance.new("UIPadding")
	nPad.PaddingTop = UDim.new(0, 16)
	nPad.PaddingBottom = UDim.new(0, 16)
	nPad.PaddingLeft = UDim.new(0, 16)
	nPad.PaddingRight = UDim.new(0, 16)
	nPad.Parent = nCard

	local function nText(text, order, size, color, bold)
		local l = Instance.new("TextLabel")
		l.Size = UDim2.new(1, 0, 0, 0)
		l.AutomaticSize = Enum.AutomaticSize.Y
		l.BackgroundTransparency = 1
		l.Text = text
		l.TextWrapped = true
		l.TextColor3 = color
		l.Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham
		l.TextSize = size
		l.TextXAlignment = Enum.TextXAlignment.Center
		l.LayoutOrder = order
		l.Parent = nCard
		return l
	end

	nText("SatisHub - Early Version", 1, 20, WHITE, true)
	nText(
		"SatisHub is a new script developed and maintained by just one person.",
		2,
		14,
		Color3.fromRGB(230, 230, 230),
		false
	)
	nText(
		"Some features may have bugs, unexpected behavior, or compatibility issues. Thank you for your patience while the script is improved!",
		3,
		12,
		Color3.fromRGB(175, 175, 185),
		false
	)

	local nBtn = Instance.new("TextButton")
	nBtn.Size = UDim2.new(1, 0, 0, 36)
	nBtn.BackgroundColor3 = currentTheme:Lerp(WHITE, 0.14)
	nBtn.Text = "Continue"
	nBtn.TextColor3 = WHITE
	nBtn.Font = Enum.Font.GothamBold
	nBtn.TextSize = 14
	nBtn.BorderSizePixel = 0
	nBtn.AutoButtonColor = false
	nBtn.LayoutOrder = 5
	nBtn.Parent = nCard
	corner(nBtn, 8)
	addRgbStroke(nBtn, 1.5)
	nBtn.MouseButton1Click:Connect(function()
		acknowledged = true
	end)

	repeat
		task.wait(0.1)
	until acknowledged or not alive()

	nCard:Destroy()
	if not alive() then return end
    state.earlyNoticeSeen = true
    saveSettings()
end

local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(390, 0)
frame.AutomaticSize = Enum.AutomaticSize.Y
frame.Position = UDim2.new(0, 24, 0.5, -270)
frame.BackgroundColor3 = currentTheme
frame.BorderSizePixel = 0
frame.ClipsDescendants = true
frame.Visible = false -- shown after the loading screen
frame.Parent = gui
corner(frame, 10)
-- V3.1: static layered dark gradient (zero per-frame cost).
do
    local panelGradient = Instance.new("UIGradient")
    panelGradient.Name = "SatisV31PanelGradient"
    panelGradient.Rotation = 90
    panelGradient.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(24, 26, 34)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(16, 18, 24))
    })
    panelGradient.Parent = frame
end
do
    local st = Instance.new("UIStroke")
    st.Name = "AnimePurpleOuterGlow"
    st.Color = Color3.fromRGB(67, 72, 88)
    st.Thickness = 1
    st.Transparency = 0.04
    st.Parent = frame
end

local frameLayout = Instance.new("UIListLayout")
frameLayout.SortOrder = Enum.SortOrder.LayoutOrder
frameLayout.Parent = frame

-- Theme handling
local fields = {} -- text boxes that follow the theme (slightly lighter, can be transparent)
local plainButtons = {} -- buttons that follow the theme (always solid)
local toggleRefreshers = {} -- repaint functions of the toggles
local header
local userBar
local gameWindow
local gameHeader
local refreshTabs

local function btnColor()
	return currentPalette.control
end

local function applyTheme(c)
	currentTheme = c
	frame.BackgroundColor3 = c
	if header then
		header.BackgroundColor3 = c:Lerp(Color3.new(0, 0, 0), 0.3)
	end
	if userBar then
		userBar.BackgroundColor3 = c:Lerp(Color3.new(0, 0, 0), 0.3)
	end
	if gameWindow then
		gameWindow.BackgroundColor3 = c
	end
	if gameHeader then
		gameHeader.BackgroundColor3 = c:Lerp(Color3.new(0, 0, 0), 0.3)
	end
	for _, o in ipairs(fields) do
		o.BackgroundColor3 = currentPalette.control
	end
	for _, b in ipairs(plainButtons) do
		b.BackgroundColor3 = btnColor()
	end
	for _, fn in ipairs(toggleRefreshers) do
		fn()
	end
	if refreshTabs then
		refreshTabs()
	end
end

-- Transparent background option (buttons stay solid so they remain easy to read)
local function refreshTransparency()
	local t = state.transparent
	frame.BackgroundTransparency = t and 0.6 or 0
	if header then
		header.BackgroundTransparency = t and 0.5 or 0
	end
	if userBar then
		userBar.BackgroundTransparency = t and 0.5 or 0
	end
	for _, o in ipairs(fields) do
		o.BackgroundTransparency = t and 0.4 or 0
	end
end

local function makePage(parentObj, order)
	local p = Instance.new("Frame")
	p.Size = UDim2.new(1, 0, 0, 0)
	p.AutomaticSize = Enum.AutomaticSize.Y
	p.BackgroundTransparency = 1
	p.LayoutOrder = order or 0
	p.Parent = parentObj
	local l = Instance.new("UIListLayout")
	l.Padding = UDim.new(0, 14)
	l.SortOrder = Enum.SortOrder.LayoutOrder
	l.HorizontalAlignment = Enum.HorizontalAlignment.Center
	l.Parent = p
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 13)
	pad.PaddingBottom = UDim.new(0, 17)
	pad.Parent = p
	return p
end

-- Flat button with a thin border. rgb = true gives it an RGB border (used by toggles when ON).
local function makeButton(parentObj, text, order, rgb)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1, -24, 0, 32)
	b.BackgroundColor3 = btnColor()
	b.Text = text
	b.TextColor3 = WHITE
	b.Font = Enum.Font.GothamBold
	b.TextSize = 14
	b.BorderSizePixel = 0
	b.AutoButtonColor = false
	b.LayoutOrder = order or 0
	b.Parent = parentObj
	corner(b, 7)

	local stroke, grad
	if rgb then
		stroke, grad = addRgbStroke(b, 1.5)
		grad.Enabled = false
		stroke.Color = OFF_STROKE
	else
		stroke = Instance.new("UIStroke")
		stroke.Color = OFF_STROKE
		stroke.Thickness = 1.5
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Parent = b
		plainButtons[#plainButtons + 1] = b
	end

    -- Static button style: no hover tweens or extra UIStrokes.
	return b, stroke, grad
end

-- Returns the button and a setter (set(true/false)) so toggles can control each other.
-- "initial" restores the saved value; every change is saved to file.
-- Anime Purple row-style toggles: keep original state, storage, and callbacks.
local function makeToggle(parentObj, name, order, onChange, initial)
    local on = false
    local b, stroke, grad = makeButton(parentObj, "", order, true)
    b.Text = ""
    b.Size = UDim2.new(1, -22, 0, 40)
    b.BackgroundColor3 = Color3.fromRGB(32, 35, 44)
    stroke.Color = OFF_STROKE
    stroke.Thickness = 1.1
    grad.Enabled = false

    -- Each setting has its own restrained, monochrome icon so long pages scan quickly.
    local OPTION_SYMBOLS = {
        ["Auto Start"] = "▶", ["Auto Skip Wave"] = "≫", ["Auto Replay"] = "↻",
        ["Auto Leave (Lobby)"] = "↩", ["Auto Join Daily Challenge"] = "◈",
        ["Auto Select Card"] = "▣", ["Random Card (1-3)"] = "◇",
        ["Auto Join Event"] = "☼", ["Auto Day Stage"] = "☀", ["Auto Night Stage"] = "☾",
        ["Random Place Units"] = "⌖", ["Auto Upgrade Units"] = "↑",
        ["FPS BOOST"] = "⚡", ["Transparent Background"] = "◫",
        ["Auto Execute On Teleport"] = "➜", ["Anti-AFK"] = "◉",
        ["Auto Scan Units (20s)"] = "◎", ["Incognito Mode"] = "◌",
        ["ESP"] = "◉", ["Noclip"] = "✧",
        ["Auto Spin Special Banner x10 (gems)"] = "✦",
        ["Auto Collect Battle Pass Rewards"] = "♛",
    }
    local rowSymbol = Instance.new("TextLabel")
    rowSymbol.Name = "SettingSymbol"
    rowSymbol.BackgroundTransparency = 1
    rowSymbol.Size = UDim2.fromOffset(33, 40)
    rowSymbol.Position = UDim2.fromOffset(7, 0)
    rowSymbol.Font = Enum.Font.GothamBold
    rowSymbol.TextSize = 17
    rowSymbol.TextColor3 = currentPalette.muted
    rowSymbol.Text = OPTION_SYMBOLS[name] or "•"
    rowSymbol.Parent = b

    local nameLabel = Instance.new("TextLabel")
    nameLabel.Name = "OptionName"
    nameLabel.BackgroundTransparency = 1
    nameLabel.Position = UDim2.new(0, 42, 0, 0)
    nameLabel.Size = UDim2.new(1, -116, 1, 0)
    nameLabel.Font = Enum.Font.GothamMedium
    nameLabel.TextSize = 13
    nameLabel.TextColor3 = currentPalette.text
    nameLabel.TextXAlignment = Enum.TextXAlignment.Left
    nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
    nameLabel.Text = name
    nameLabel.Parent = b

    local switch = Instance.new("Frame")
    switch.Name = "AnimeSwitch"
    switch.AnchorPoint = Vector2.new(1, 0.5)
    switch.Position = UDim2.new(1, -14, 0.5, 0)
    switch.Size = UDim2.fromOffset(43, 22)
    switch.BorderSizePixel = 0
    switch.BackgroundColor3 = currentPalette.control
    switch.Parent = b
    corner(switch, 11)

    local knob = Instance.new("Frame")
    knob.Name = "Knob"
    knob.Size = UDim2.fromOffset(16, 16)
    knob.Position = UDim2.new(0, 3, 0.5, -8)
    knob.BackgroundColor3 = Color3.fromRGB(248, 240, 255)
    knob.BorderSizePixel = 0
    knob.Parent = switch
    corner(knob, 8)
    local knobStroke = Instance.new("UIStroke")
    knobStroke.Color = Color3.fromRGB(207, 161, 254)
    knobStroke.Thickness = 1
    knobStroke.Parent = knob

    local function paint()
        local special = (name == "Auto Join Event")
        local accent = currentPalette.accent
        local off = currentPalette.sidebar
        local target = on and accent or off
        -- Never animate on every theme refresh if there is no actual state change.
        if switch.BackgroundColor3 ~= target then
            TweenService:Create(switch, TweenInfo.new(0.24, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {BackgroundColor3 = target}):Play()
        end
        local targetPos = on and UDim2.new(1, -19, 0.5, -8) or UDim2.new(0, 3, 0.5, -8)
        if knob.Position ~= targetPos then
            TweenService:Create(knob, TweenInfo.new(0.26, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Position = targetPos}):Play()
        end
        -- Flat switches are cheaper than multiple animated icons per row.
        b.BackgroundColor3 = currentPalette.control
        nameLabel.TextColor3 = currentPalette.text
        rowSymbol.TextColor3 = currentPalette.muted
        stroke.Color = on and accent or OFF_STROKE
        grad.Enabled = false -- Preserve the screenshot's single-tone purple look.
    end
    toggleRefreshers[#toggleRefreshers + 1] = paint
    local function set(v)
        on = v and true or false
        paint()
        onChange(on)
        saveSettings()
    end
    b.MouseButton1Click:Connect(function() set(not on) end)
    if initial then set(true) else paint() end
    return b, set
end

local function makeLabel(parentObj, text, order)
	local l = Instance.new("TextLabel")
	l.Size = UDim2.new(1, -20, 0, 18)
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = Color3.fromRGB(200, 200, 200)
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.Font = Enum.Font.Gotham
	l.TextSize = 12
	l.LayoutOrder = order or 0
	l.Parent = parentObj
	return l
end

local function makeTextBox(parentObj, placeholder, text)
	local t = Instance.new("TextBox")
	t.BackgroundColor3 = currentTheme:Lerp(WHITE, 0.12)
	t.PlaceholderText = placeholder or ""
	t.Text = text or ""
	t.TextColor3 = WHITE
	t.PlaceholderColor3 = Color3.fromRGB(150, 150, 150)
	t.Font = Enum.Font.GothamBold
	t.TextSize = 13
	t.BorderSizePixel = 0
	t.ClearTextOnFocus = false
	t.Parent = parentObj
	corner(t, 8)
	local st = Instance.new("UIStroke")
	st.Color = OFF_STROKE
	st.Thickness = 1.5
	st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	st.Parent = t
	table.insert(fields, t)
	return t
end

-- Dragging (works for mouse and touch). onTap runs if the user clicked without moving.
local function makeDraggable(handle, target, onTap)
	local dragging, moved, startMouse, startPos
	handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			moved = false
			startMouse = input.Position
			startPos = target.Position
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local d = input.Position - startMouse
			if d.Magnitude > 5 then
				moved = true
			end
			target.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
			dragging = false
			if not moved and onTap then
				onTap()
			end
		end
	end)
end

-- Header (title + minimize)
header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 76)
header.BackgroundColor3 = Color3.fromRGB(16, 6, 32)
header.BorderSizePixel = 0
header.LayoutOrder = 1
header.Parent = frame

local titulo = Instance.new("TextLabel")
titulo.Size = UDim2.new(1, -122, 0, 33)
titulo.Position = UDim2.new(0, 22, 0, 10)
titulo.BackgroundTransparency = 1
titulo.Text = "SatisHub V3"
titulo.TextColor3 = WHITE
titulo.TextXAlignment = Enum.TextXAlignment.Left
titulo.Font = Enum.Font.GothamBold
titulo.TextSize = 23
titulo.Parent = header
do
    local sub = Instance.new("TextLabel")
    sub.Size = UDim2.new(1,-126,0,16)
    sub.Position = UDim2.new(0,23,0,43)
    sub.Text = "Dashboard"
    sub.TextSize = 11
    sub.Font = Enum.Font.GothamMedium
    sub.TextXAlignment = Enum.TextXAlignment.Left
    sub.BackgroundTransparency = 1
    sub.TextColor3 = currentPalette.muted
    sub.Parent = header
end

local topAccentLine = Instance.new("Frame")
topAccentLine.Name = "SatisHeaderAccent"
topAccentLine.Size = UDim2.new(1, -20, 0, 2)
topAccentLine.Position = UDim2.new(0, 10, 1, -2)
topAccentLine.BorderSizePixel = 0
topAccentLine.BackgroundColor3 = currentPalette.accent
topAccentLine.Parent = header


-- RGB title
local titleGrad = Instance.new("UIGradient")
titleGrad.Color = ColorSequence.new(Color3.fromRGB(250,235,255), Color3.fromRGB(219,170,255))
titleGrad.Parent = titulo
rgbGradients[#rgbGradients + 1] = titleGrad
titleGrad.Enabled = false

local minBtn = Instance.new("TextButton")
minBtn.Size = UDim2.fromOffset(29, 29)
minBtn.Position = UDim2.new(1, -80, 0, 20)
minBtn.BackgroundColor3 = btnColor()
minBtn.Text = "-"
minBtn.TextColor3 = WHITE
minBtn.Font = Enum.Font.GothamBold
minBtn.TextSize = 16
minBtn.BorderSizePixel = 0
minBtn.AutoButtonColor = false
minBtn.Parent = header
corner(minBtn, 11)
plainButtons[#plainButtons + 1] = minBtn
do
	local st = Instance.new("UIStroke")
	st.Color = OFF_STROKE
	st.Thickness = 1.5
	st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	st.Parent = minBtn
end

-- Visual close control (minimizes instead of stopping farming tasks).
local animeCloseBtn = Instance.new("TextButton")
animeCloseBtn.Size = UDim2.fromOffset(29, 29)
animeCloseBtn.Position = UDim2.new(1, -39, 0, 20)
animeCloseBtn.BackgroundColor3 = currentPalette.control
animeCloseBtn.Text = "X"
animeCloseBtn.TextSize = 17
animeCloseBtn.TextColor3 = WHITE
animeCloseBtn.Font = Enum.Font.GothamBold
animeCloseBtn.BorderSizePixel = 0
animeCloseBtn.AutoButtonColor = false
animeCloseBtn.Parent = header
corner(animeCloseBtn, 11)
do
    local outline = Instance.new("UIStroke")
    outline.Color = currentPalette.accent
    outline.Thickness = 1
    outline.Parent = animeCloseBtn
end

makeDraggable(header, frame)

-- Minimized icon (shows the photo)
local miniIcon = Instance.new("ImageButton")
miniIcon.Size = UDim2.fromOffset(56, 56)
miniIcon.BackgroundColor3 = Color3.fromRGB(10, 10, 10)
miniIcon.BorderSizePixel = 0
miniIcon.AutoButtonColor = false
miniIcon.ScaleType = Enum.ScaleType.Crop
miniIcon.Visible = false
miniIcon.Parent = gui
corner(miniIcon, 14)
addRgbStroke(miniIcon, 3)

local miniFallback = Instance.new("TextLabel")
miniFallback.Size = UDim2.fromScale(1, 1)
miniFallback.BackgroundTransparency = 1
miniFallback.Text = ""
miniFallback.TextColor3 = WHITE
miniFallback.Font = Enum.Font.GothamBold
miniFallback.TextSize = 26
miniFallback.Parent = miniIcon

local iconAsset = getMiniPhotoAsset() -- reuses the supplied script's hooded photo asset
if iconAsset then
    miniIcon.Image = iconAsset
    miniFallback.Visible = false
else
    miniFallback.Text = "S"
    miniFallback.Visible = true
end

-- V3.1: animated open/close. Guard against repeated hotkey presses.
local menuScale = Instance.new("UIScale")
menuScale.Name = "SatisV31MenuScale"
menuScale.Parent = frame
local miniScale = Instance.new("UIScale")
miniScale.Name = "SatisV31MiniScale"
miniScale.Parent = miniIcon
local menuTransition = 0
local function setMinimized(min)
    menuTransition = menuTransition + 1
    local token = menuTransition
    if min then
        miniIcon.Position = frame.Position
        miniIcon.Visible = true
        miniScale.Scale = 0.65
        TweenService:Create(miniScale, TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Scale = 1}):Play()
        if frame.Visible then
            local tw = TweenService:Create(menuScale, TweenInfo.new(0.17, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {Scale = 0.91})
            tw:Play()
            task.delay(0.18, function()
                if token == menuTransition and alive() then frame.Visible = false end
            end)
        else
            frame.Visible = false
        end
    else
        frame.Position = miniIcon.Position
        frame.Visible = true
        miniIcon.Visible = false
        menuScale.Scale = 0.87
        TweenService:Create(menuScale, TweenInfo.new(0.32, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Scale = 1}):Play()
    end
end

minBtn.MouseButton1Click:Connect(function()
    setMinimized(true)
end)
animeCloseBtn.MouseButton1Click:Connect(function()
    setMinimized(true)
end)

makeDraggable(miniIcon, miniIcon, function()
	setMinimized(false)
end)

-- Body (everything below the header)
local body = Instance.new("Frame")
body.Size = UDim2.new(1, 0, 0, 0)
body.AutomaticSize = Enum.AutomaticSize.Y
body.BackgroundTransparency = 1
body.LayoutOrder = 2
body.Parent = frame

local bodyLayout = Instance.new("UIListLayout")
bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
bodyLayout.Parent = body

-- Footer: user who is running the script (name + avatar)
userBar = Instance.new("Frame")
userBar.Size = UDim2.new(1, 0, 0, 61)
userBar.BackgroundColor3 = currentPalette.sidebar
userBar.BorderSizePixel = 0
userBar.LayoutOrder = 3
userBar.Parent = frame
userBar.Visible = false

local avatar = Instance.new("ImageLabel")
avatar.Size = UDim2.fromOffset(46, 46)
avatar.Position = UDim2.new(0, 14, 0, 7)
avatar.BackgroundColor3 = Color3.fromRGB(40, 40, 50)
avatar.BorderSizePixel = 0
avatar.Parent = userBar
corner(avatar, 23)
do
    local stroke, grad = addRgbStroke(avatar, 1)
    stroke.Color = currentPalette.accent
    grad.Enabled = false
end

local userLabel = Instance.new("TextLabel")
userLabel.Size = UDim2.fromOffset(196, 24)
userLabel.Position = UDim2.fromOffset(75, 6)
userLabel.BackgroundTransparency = 1
userLabel.Text = Players.LocalPlayer.Name
userLabel.TextColor3 = currentPalette.text
userLabel.TextXAlignment = Enum.TextXAlignment.Left
userLabel.TextTruncate = Enum.TextTruncate.AtEnd
userLabel.Font = Enum.Font.GothamBold
userLabel.TextSize = 13
userLabel.Parent = userBar

do
    local ready = Instance.new("TextLabel")
    ready.Name = "AnimePurpleStatus"
    ready.Size = UDim2.new(0, 208, 0, 23)
    ready.Position = UDim2.fromOffset(87, 31)
    ready.BackgroundTransparency = 1
    ready.Font = Enum.Font.GothamBold
    ready.TextColor3 = currentPalette.muted
    ready.TextSize = 12
    ready.TextXAlignment = Enum.TextXAlignment.Left
    ready.Text = "Ready"
    ready.Parent = userBar
    local light = Instance.new("Frame")
    light.Position = UDim2.fromOffset(75, 39)
    light.Size = UDim2.fromOffset(8, 8)
    light.BackgroundColor3 = Color3.fromRGB(32, 245, 110)
    light.BorderSizePixel = 0
    light.Parent = userBar
    Instance.new("UICorner", light).CornerRadius = UDim.new(1, 0)
    local version = Instance.new("TextLabel")
    version.Size = UDim2.fromOffset(82, 30)
    version.Position = UDim2.new(1, -93, 0, 15)
    version.BackgroundTransparency = 1
    version.Text = "v3.9.16"
    version.Font = Enum.Font.GothamBold
    version.TextColor3 = currentPalette.accent
    version.TextSize = 12
    version.Parent = userBar
end

-- Executor label: centered in the footer, with a safe fallback.
do
    local executorDisplay = tostring(execName or "unknown")
    if executorDisplay == "" or executorDisplay == "unknown" then
        executorDisplay = "Unknown Executor"
    end
    local executorLabel = Instance.new("TextLabel")
    executorLabel.Name = "ExecutorName"
    executorLabel.AnchorPoint = Vector2.new(0.5, 0.5)
    executorLabel.Position = UDim2.new(0.65, 0, 0.5, 0)
    executorLabel.Size = UDim2.new(0, 150, 0, 32)
    executorLabel.BackgroundTransparency = 1
    executorLabel.Text = "Executor: " .. executorDisplay
    executorLabel.Font = Enum.Font.GothamBold
    executorLabel.TextSize = 12
    executorLabel.TextColor3 = currentPalette.muted
    executorLabel.TextTruncate = Enum.TextTruncate.AtEnd
    executorLabel.TextXAlignment = Enum.TextXAlignment.Center
    executorLabel.ZIndex = 3
    executorLabel.Parent = userBar
end

-- Incognito hides account details from the SatisHub footer only.
local function refreshIncognito()
    avatar.Visible = not state.incognitoMode
    userLabel.Text = state.incognitoMode and "Hidden player" or Players.LocalPlayer.Name
    userLabel.Position = UDim2.fromOffset(state.incognitoMode and 16 or 75, 6)
    userLabel.Size = UDim2.fromOffset(206, 24)
end
refreshIncognito()

task.spawn(function()
	local ok, img = pcall(function()
		return (Players:GetUserThumbnailAsync(
			Players.LocalPlayer.UserId,
			Enum.ThumbnailType.HeadShot,
			Enum.ThumbnailSize.Size100x100
		))
	end)
	if ok and img then
		avatar.Image = img
	end
end)

-- KEY page
local keyPage = makePage(body, 1)

local caixaKey = makeTextBox(keyPage, "Enter key", "")
caixaKey.Size = UDim2.new(0, 360, 0, 42)
caixaKey.LayoutOrder = 1

local botaoKey = makeButton(keyPage, "Verify", 2)
botaoKey.Size = UDim2.new(0, 360, 0, 44)

-- Copies the official SatisHub Discord invite when the user requests a key.
local getKeyButton = makeButton(keyPage, "Get Key", 3)
getKeyButton.Size = UDim2.new(0, 360, 0, 44)
getKeyButton.MouseButton1Click:Connect(function()
    local url = "https://discord.gg/WvCUTSDSNT"
    local copy = setclipboard or toclipboard
    if type(copy) ~= "function" then
        warn("[SatisHub] Clipboard is not supported by this executor")
        return
    end
    local ok, err = pcall(copy, url)
    if ok then
        getKeyButton.Text = "Link Copied!"
        task.delay(2, function()
            if getKeyButton.Parent then getKeyButton.Text = "Get Key" end
        end)
    else
        warn("[SatisHub] Clipboard error: " .. tostring(err))
    end
end)

local msgKey = makeLabel(keyPage, "", 4)
msgKey.TextColor3 = ERROR_COLOR
msgKey.TextXAlignment = Enum.TextXAlignment.Center
msgKey.Size = UDim2.new(0, 360, 0, 25)

-- Tabs row
local tabsRow = Instance.new("Frame")
tabsRow.Size = UDim2.new(1, 0, 0, 44)
tabsRow.BackgroundTransparency = 1
tabsRow.LayoutOrder = 2
tabsRow.Visible = false
tabsRow.Parent = body

local tabsPad = Instance.new("UIPadding")
tabsPad.PaddingLeft = UDim.new(0, 10)
tabsPad.PaddingRight = UDim.new(0, 10)
tabsPad.PaddingTop = UDim.new(0, 6)
tabsPad.Parent = tabsRow

local tabsLayout = Instance.new("UIListLayout")
tabsLayout.FillDirection = Enum.FillDirection.Horizontal
tabsLayout.Padding = UDim.new(0, 6)
tabsLayout.SortOrder = Enum.SortOrder.LayoutOrder
tabsLayout.Parent = tabsRow

local tabInfo = {} -- [key] = { btn, stroke, grad }
local activeTab = "main"

local function makeTab(text, order, key)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1, -14, 0, 35)
	b.BackgroundColor3 = Color3.fromRGB(31, 34, 43)
	b.Text = ""
    b.TextXAlignment = Enum.TextXAlignment.Left
	b.TextColor3 = WHITE
	b.Font = Enum.Font.GothamBold
	b.TextSize = 13
	b.BorderSizePixel = 0
	b.AutoButtonColor = false
	b.LayoutOrder = order
	b.Parent = tabsRow
	corner(b, 7)
	local stroke, grad = addRgbStroke(b, 1.5)
	local underline = Instance.new("Frame")
    underline.Name = "SatisV31ActiveBar"
    underline.AnchorPoint = Vector2.new(0.5, 1)
    underline.Position = UDim2.new(0.5, 0, 1, -2)
    underline.Size = UDim2.new(0, 0, 0, 2)
    underline.BackgroundColor3 = Color3.fromRGB(203, 97, 255)
    underline.BorderSizePixel = 0
    underline.Parent = b
    corner(underline, 2)
    makeEventThumbnail(b, key, UDim2.fromOffset(13, 8), 19)
    local label = Instance.new("TextLabel")
    label.Name = "SidebarLabel"
    local hasIcon = true
    label.Position = UDim2.fromOffset(36, 0)
    label.Size = UDim2.new(1, -43, 1, 0)
    label.BackgroundTransparency = 1
    label.Font = Enum.Font.GothamBold
    label.TextSize = 12
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.TextYAlignment = Enum.TextYAlignment.Center
    label.TextTruncate = Enum.TextTruncate.AtEnd
    label.TextColor3 = currentPalette.muted
    label.Text = text
    label.Parent = b
    tabInfo[key] = { btn = b, stroke = stroke, grad = grad, underline=underline, label=label }
	return b
end

makeTab("Main", 1, "main")
makeTab("Summer Event", 2, "event")
makeTab("Demon Event", 3, "demon")
makeTab("Halloween Event", 4, "halloween")
makeTab("Player", 5, "player")
makeTab("Settings", 6, "settings")
makeTab("Misc", 7, "misc")
makeTab("About", 8, "about")

refreshTabs = function()
    for key, info in pairs(tabInfo) do
        local active = (key == activeTab)
        info.btn.BackgroundColor3 = active and currentPalette.panel or currentPalette.control
        info.grad.Enabled = false
        info.label.TextColor3 = active and currentPalette.text or currentPalette.muted
        info.stroke.Color = active and currentPalette.accent or OFF_STROKE
        info.underline.BackgroundColor3 = currentPalette.accent
        info.underline.Size = active and UDim2.new(0.7, 0, 0, 2) or UDim2.new(0, 0, 0, 2)
    end
end

-- MAIN page
local mainPage = makePage(body, 3)
mainPage.Visible = false

-- Event page contains event joining and both card options.
local eventPage = makePage(body, 3)
eventPage.Visible = false

-- Dedicated Demon Event tab, preserving the existing Summer Event feature.
local demonPage = makePage(body, 3)
demonPage.Visible = false
local halloweenPage = makePage(body, 3)
halloweenPage.Visible = false
-- The Halloween tab has no guessed automation; the icon is ready for future event controls.
-- Halloween event has its own icon/tab; no game remote has been supplied for it.

local setAutoCard, setRandomCard
local _

makeToggle(mainPage, "Auto Start", 1, function(v)
	state.autoStart = v
end, state.autoStart)

makeToggle(mainPage, "Auto Skip Wave", 2, function(v)
	state.autoSkip = v
end, state.autoSkip)

makeToggle(mainPage, "Auto Replay", 3, function(v)
	state.autoReplay = v
end, state.autoReplay)

-- Auto Leave sends the lobby vote after the actual end-of-match event.
makeToggle(mainPage, "Auto Leave (Lobby)", 3.5, function(v)
    state.autoLeave = v
end, state.autoLeave)

-- Daily Challenge matchmaking. Keep this on Main, separate from Event matchmaking.
-- When both toggles are ON, Daily Challenge takes priority to prevent overlapping teleports.
do
    makeToggle(mainPage, "Auto Join Daily Challenge", 3.6, function(v)
        state.autoJoinDailyChallenge = v
        -- If both modes are enabled, Daily Challenge takes priority.
    end, state.autoJoinDailyChallenge)
    -- Manual completion lock also covers runs finished before SatisHub was launched.
    local dailyLockButton = makeButton(mainPage, "Mark Daily Completed", 3.65)
    dailyLockButton.MouseButton1Click:Connect(function()
        dailyChallenge.markCompleted('manual')
        dailyLockButton.Text = "Daily Completed - Locked"
    end)
    task.spawn(function()
        while alive() do
            dailyLockButton.Text = dailyChallenge.completed() and "Daily Completed - Locked" or "Mark Daily Completed"
            task.wait(5)
        end
    end)


end

-- Auto Select Card and Random Card are mutually exclusive:
-- turning one on turns the other one off.

_, setAutoCard = makeToggle(eventPage, "Auto Select Card", 4, function(v)
	state.autoCard = v
	if v and state.randomCard and setRandomCard then
		setRandomCard(false)
	end
end, state.autoCard)

_, setRandomCard = makeToggle(eventPage, "Random Card (1-3)", 5, function(v)
	state.randomCard = v
	if v and state.autoCard and setAutoCard then
		setAutoCard(false)
	end
end, state.randomCard)

local optRow = Instance.new("Frame")
optRow.Size = UDim2.new(1, -20, 0, 26)
optRow.BackgroundTransparency = 1
optRow.LayoutOrder = 6
optRow.Parent = eventPage

local optLabel = makeLabel(optRow, "Card option:", 0)
optLabel.Size = UDim2.new(0.6, 0, 1, 0)

local caixaOpcao = makeTextBox(optRow, "2", state.cardOption)
caixaOpcao.Size = UDim2.new(0, 60, 1, 0)
caixaOpcao.Position = UDim2.new(1, -60, 0, 0)

caixaOpcao.FocusLost:Connect(function()
	local t = caixaOpcao.Text:gsub("%s+", "")
	if t == "" then
		t = "2"
	end
	state.cardOption = t
	caixaOpcao.Text = t
	saveSettings()
end)

makeToggle(eventPage, "Auto Join Event", 1, function(v)
    state.autoJoinEvent = v
    -- Daily Challenge takes priority over event queues.
end, state.autoJoinEvent)

-- Demon event: only one of Day / Night can run at once.
do
local daySetter, nightSetter
local _dayButton, _nightButton
_dayButton, daySetter = makeToggle(demonPage, "Auto Day Stage", 1, function(v)
    state.autoDayStage = v
    if v and state.autoNightStage and nightSetter then nightSetter(false) end
end, state.autoDayStage)
_nightButton, nightSetter = makeToggle(demonPage, "Auto Night Stage", 2, function(v)
    state.autoNightStage = v
    if v and state.autoDayStage and daySetter then daySetter(false) end
end, state.autoNightStage)
-- Night matching identifier stays in saved settings; no editable input is shown.
end

makeToggle(mainPage, "Random Place Units", 9, function(v)
	state.randomPlace = v
end, state.randomPlace)

local radiusRow = Instance.new("Frame")
radiusRow.Size = UDim2.new(1, -20, 0, 26)
radiusRow.BackgroundTransparency = 1
radiusRow.LayoutOrder = 10
radiusRow.Parent = mainPage

local radiusLabel = makeLabel(radiusRow, "Place radius (studs):", 0)
radiusLabel.Size = UDim2.new(0.6, 0, 1, 0)

local caixaRadius = makeTextBox(radiusRow, "15", state.placeRadius)
caixaRadius.Size = UDim2.new(0, 60, 1, 0)
caixaRadius.Position = UDim2.new(1, -60, 0, 0)

caixaRadius.FocusLost:Connect(function()
	local n = tonumber(caixaRadius.Text)
	if not n or n < 0 then
		n = 15
	end
	state.placeRadius = tostring(n)
	caixaRadius.Text = state.placeRadius
	saveSettings()
end)

local placeStatus = makeLabel(mainPage, "Auto Place: scanning unit IDs...", 12)
placeStatus.TextSize = 11
placeStatus.TextWrapped = true
placeStatus.Size = UDim2.new(1, -20, 0, 34)
placeStatus.Visible = false -- remove the extra text beneath the option; keep status updates internally

makeToggle(mainPage, "Auto Upgrade Units", 14, function(v)
	state.autoUpgrade = v
end, state.autoUpgrade)

-- PLAYER page (ESP + Noclip + mini games)
local setEsp, setNoclip

do
	local LocalPlayer = Players.LocalPlayer
	local ESP_COLOR = Color3.fromRGB(255, 70, 70)

	local espFolder = Instance.new("Folder")
	espFolder.Name = "SatisHubESP"
	espFolder.Parent = parent

	local espEnabled = false
	local espObjects = {} -- [player] = { highlight, billboard, label }

	local function removeEsp(plr)
		local o = espObjects[plr]
		if o then
			pcall(function()
				o.highlight:Destroy()
				o.billboard:Destroy()
			end)
			espObjects[plr] = nil
		end
	end

	local function applyEsp(plr)
		if not espEnabled or plr == LocalPlayer then
			return
		end
		local char = plr.Character
		if not char then
			return
		end
		local root = char:FindFirstChild("HumanoidRootPart") or char:WaitForChild("HumanoidRootPart", 5)
		if not root or not espEnabled then
			return
		end
		removeEsp(plr)

		local hl = Instance.new("Highlight")
		hl.Name = "SatisESP"
		hl.Adornee = char
		hl.FillColor = ESP_COLOR
		hl.FillTransparency = 0.6
		hl.OutlineColor = Color3.new(1, 1, 1)
		hl.OutlineTransparency = 0
		hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		hl.Parent = espFolder

		local bb = Instance.new("BillboardGui")
		bb.Name = "SatisESPLabel"
		bb.Adornee = root
		bb.AlwaysOnTop = true
		bb.Size = UDim2.fromOffset(140, 20)
		bb.StudsOffset = Vector3.new(0, 3.5, 0)
		bb.Parent = espFolder

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.fromScale(1, 1)
		lbl.BackgroundTransparency = 1
		lbl.Text = plr.Name
		lbl.TextColor3 = Color3.new(1, 1, 1)
		lbl.TextStrokeTransparency = 0.3
		lbl.Font = Enum.Font.GothamBold
		lbl.TextSize = 13
		lbl.Parent = bb

		espObjects[plr] = { highlight = hl, billboard = bb, label = lbl }
	end

	local function trackPlayer(plr)
		if plr == LocalPlayer then
			return
		end
		plr.CharacterAdded:Connect(function()
			task.spawn(applyEsp, plr)
		end)
	end

	for _, plr in ipairs(Players:GetPlayers()) do
		trackPlayer(plr)
	end
	Players.PlayerAdded:Connect(trackPlayer)
	Players.PlayerRemoving:Connect(removeEsp)

	setEsp = function(v)
		espEnabled = v
		if v then
			for _, plr in ipairs(Players:GetPlayers()) do
				task.spawn(applyEsp, plr)
			end
		else
			for plr in pairs(espObjects) do
				removeEsp(plr)
			end
		end
	end

	-- Keeps the distance shown on each name up to date
	task.spawn(function()
		while alive() do
			task.wait(0.25)
			if espEnabled then
				local myChar = LocalPlayer.Character
				local myRoot = myChar and myChar:FindFirstChild("HumanoidRootPart")
				for plr, o in pairs(espObjects) do
					local char = plr.Character
					local root = char and char:FindFirstChild("HumanoidRootPart")
					if myRoot and root then
						o.label.Text = plr.Name .. " [" .. math.floor((root.Position - myRoot.Position).Magnitude) .. "m]"
					end
				end
			end
		end
	end)

    -- Noclip caches body parts instead of scanning the entire character on each physics step.
    local noclipConn, noclipAdded = nil, nil
    local noclipParts = {}
    local noclipCharacter = nil
    local function rememberNoclipPart(part)
        if part:IsA("BasePart") and part.CanCollide then
            noclipParts[part] = true
            part.CanCollide = false
        end
    end
    local function loadNoclipCharacter(char)
        if noclipAdded then noclipAdded:Disconnect(); noclipAdded = nil end
        noclipCharacter = char
        if char then
            for _, part in ipairs(char:GetDescendants()) do rememberNoclipPart(part) end
            noclipAdded = char.DescendantAdded:Connect(rememberNoclipPart)
        end
    end
    setNoclip = function(v)
        if v then
            if noclipConn then return end
            loadNoclipCharacter(LocalPlayer.Character)
            noclipConn = RunService.Stepped:Connect(function()
                if LocalPlayer.Character ~= noclipCharacter then
                    loadNoclipCharacter(LocalPlayer.Character)
                end
                for part in pairs(noclipParts) do
                    if part.Parent then
                        if part.CanCollide then part.CanCollide = false end
                    else
                        noclipParts[part] = nil
                    end
                end
            end)
        else
            if noclipConn then noclipConn:Disconnect(); noclipConn = nil end
            if noclipAdded then noclipAdded:Disconnect(); noclipAdded = nil end
            for part in pairs(noclipParts) do
                if part.Parent then part.CanCollide = true end
            end
            noclipParts = {}
            noclipCharacter = nil
        end
    end
end

local playerPage = makePage(body, 5)
playerPage.Visible = false

makeToggle(playerPage, "ESP", 1, function(v)
	setEsp(v)
end)

makeToggle(playerPage, "Noclip", 2, function(v)
	setNoclip(v)
end)

-- ===== MINI GAMES (Player tab) =====
-- Small Lua games that run inside the hub GUI. They do not touch the game itself.
local gameTitle, gameContent, gameBackBtn, gameCloseBtn
local stopCurrentGame
local gameSession = 0

gameWindow = Instance.new("Frame")
gameWindow.Name = "SatisHubGames"
gameWindow.Size = UDim2.fromOffset(360, 430)
gameWindow.Position = UDim2.new(0.5, -180, 0.5, -215)
gameWindow.BackgroundColor3 = currentTheme
gameWindow.BorderSizePixel = 0
gameWindow.Visible = false
gameWindow.ZIndex = 30
gameWindow.Parent = gui
corner(gameWindow, 14)
addRgbStroke(gameWindow, 3)

gameHeader = Instance.new("Frame")
gameHeader.Size = UDim2.new(1, 0, 0, 36)
gameHeader.BackgroundColor3 = currentTheme:Lerp(Color3.new(0, 0, 0), 0.3)
gameHeader.BorderSizePixel = 0
gameHeader.ZIndex = 31
gameHeader.Parent = gameWindow

gameTitle = Instance.new("TextLabel")
gameTitle.Size = UDim2.new(1, -100, 1, 0)
gameTitle.Position = UDim2.fromOffset(12, 0)
gameTitle.BackgroundTransparency = 1
gameTitle.Text = "Mini Games"
gameTitle.TextColor3 = WHITE
gameTitle.TextXAlignment = Enum.TextXAlignment.Left
gameTitle.Font = Enum.Font.GothamBold
gameTitle.TextSize = 16
gameTitle.ZIndex = 32
gameTitle.Parent = gameHeader

gameBackBtn = Instance.new("TextButton")
gameBackBtn.Size = UDim2.fromOffset(28, 26)
gameBackBtn.Position = UDim2.new(1, -68, 0, 5)
gameBackBtn.BackgroundColor3 = btnColor()
gameBackBtn.Text = "<"
gameBackBtn.TextColor3 = WHITE
gameBackBtn.Font = Enum.Font.GothamBold
gameBackBtn.TextSize = 16
gameBackBtn.BorderSizePixel = 0
gameBackBtn.AutoButtonColor = false
gameBackBtn.Visible = false
gameBackBtn.ZIndex = 32
gameBackBtn.Parent = gameHeader
corner(gameBackBtn, 6)
plainButtons[#plainButtons + 1] = gameBackBtn

gameCloseBtn = Instance.new("TextButton")
gameCloseBtn.Size = UDim2.fromOffset(28, 26)
gameCloseBtn.Position = UDim2.new(1, -34, 0, 5)
gameCloseBtn.BackgroundColor3 = btnColor()
gameCloseBtn.Text = "X"
gameCloseBtn.TextColor3 = WHITE
gameCloseBtn.Font = Enum.Font.GothamBold
gameCloseBtn.TextSize = 14
gameCloseBtn.BorderSizePixel = 0
gameCloseBtn.AutoButtonColor = false
gameCloseBtn.ZIndex = 32
gameCloseBtn.Parent = gameHeader
corner(gameCloseBtn, 6)
plainButtons[#plainButtons + 1] = gameCloseBtn

for _, b in ipairs({ gameBackBtn, gameCloseBtn }) do
	local st = Instance.new("UIStroke")
	st.Color = OFF_STROKE
	st.Thickness = 1.5
	st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	st.Parent = b
end

gameContent = Instance.new("Frame")
gameContent.Name = "Content"
gameContent.Position = UDim2.fromOffset(0, 36)
gameContent.Size = UDim2.new(1, 0, 1, -36)
gameContent.BackgroundTransparency = 1
gameContent.ClipsDescendants = true
gameContent.ZIndex = 31
gameContent.Parent = gameWindow

makeDraggable(gameHeader, gameWindow)

local function clearGameContent()
	if stopCurrentGame then
		local fn = stopCurrentGame
		stopCurrentGame = nil
		if env.SatisHubGameCleanup == fn then
			env.SatisHubGameCleanup = nil
		end
		pcall(fn)
	end
	for _, child in ipairs(gameContent:GetChildren()) do
		child:Destroy()
	end
end

local function setGameCleanup(fn)
	stopCurrentGame = fn
	env.SatisHubGameCleanup = fn
end

local function gameLabel(parentObj, text, size, position, textSize, color, bold)
	local l = Instance.new("TextLabel")
	l.Size = size
	l.Position = position
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = color or WHITE
	l.Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham
	l.TextSize = textSize or 13
	l.TextWrapped = true
	l.ZIndex = 32
	l.Parent = parentObj
	return l
end

local function gameButton(parentObj, text, size, position, color)
	local b = Instance.new("TextButton")
	b.Size = size
	b.Position = position
	b.BackgroundColor3 = color or Color3.fromRGB(45, 48, 60)
	b.Text = text
	b.TextColor3 = WHITE
	b.Font = Enum.Font.GothamBold
	b.TextSize = 13
	b.BorderSizePixel = 0
	b.AutoButtonColor = false
	b.ZIndex = 32
	b.Parent = parentObj
	corner(b, 8)
	local st = Instance.new("UIStroke")
	st.Color = OFF_STROKE
	st.Thickness = 1.5
	st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	st.Parent = b
	return b
end

local function showGameOver(parentObj, titleText, subtitleText, onRestart)
	local overlay = Instance.new("Frame")
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundColor3 = Color3.new(0, 0, 0)
	overlay.BackgroundTransparency = 0.35
	overlay.BorderSizePixel = 0
	overlay.ZIndex = 40
	overlay.Parent = parentObj
	corner(overlay, 8)

	local t = gameLabel(overlay, titleText, UDim2.new(1, -20, 0, 30), UDim2.new(0, 10, 0.5, -55), 22, WHITE, true)
	t.ZIndex = 41
	t.TextXAlignment = Enum.TextXAlignment.Center

	local s = gameLabel(overlay, subtitleText, UDim2.new(1, -20, 0, 24), UDim2.new(0, 10, 0.5, -20), 14, Color3.fromRGB(220, 220, 220), false)
	s.ZIndex = 41
	s.TextXAlignment = Enum.TextXAlignment.Center

	local b = gameButton(overlay, "Play Again", UDim2.fromOffset(130, 34), UDim2.new(0.5, -65, 0.5, 15))
	b.ZIndex = 41
	b.MouseButton1Click:Connect(onRestart)
	return overlay
end

local gameActionName = "SatisHubMiniGame"

local function bindGameKeys(keys)
	local cas = game:GetService("ContextActionService")
	pcall(function()
		cas:BindActionAtPriority(gameActionName, function()
			return Enum.ContextActionResult.Sink
		end, false, 3000, table.unpack(keys))
	end)
end

local function unbindGameKeys()
	local cas = game:GetService("ContextActionService")
	pcall(function()
		cas:UnbindAction(gameActionName)
	end)
end

local function keyDown(...)
	for _, key in ipairs({ ... }) do
		if UserInputService:IsKeyDown(key) then
			return true
		end
	end
	return false
end

-- ===== Snake =====
local function startSnake()
	clearGameContent()
	gameTitle.Text = "Snake"
	gameBackBtn.Visible = true
	local session = gameSession + 1
	gameSession = session

	local running = true
	local gridSize = 15
	local cellSize = 20

	local scoreLabel = gameLabel(gameContent, "Score: 0", UDim2.new(1, -20, 0, 24), UDim2.new(0, 10, 0, 8), 14, WHITE, true)
	scoreLabel.TextXAlignment = Enum.TextXAlignment.Center

	local grid = Instance.new("Frame")
	grid.Size = UDim2.fromOffset(gridSize * cellSize, gridSize * cellSize)
	grid.Position = UDim2.new(0.5, -(gridSize * cellSize) / 2, 0, 40)
	grid.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
	grid.BorderSizePixel = 0
	grid.ClipsDescendants = true
	grid.ZIndex = 32
	grid.Parent = gameContent
	corner(grid, 8)

	local cells = {}
	for y = 1, gridSize do
		cells[y] = {}
		for x = 1, gridSize do
			local c = Instance.new("Frame")
			c.Size = UDim2.fromOffset(cellSize - 1, cellSize - 1)
			c.Position = UDim2.fromOffset((x - 1) * cellSize, (y - 1) * cellSize)
			c.BackgroundColor3 = Color3.fromRGB(24, 27, 36)
			c.BorderSizePixel = 0
			c.ZIndex = 33
			c.Parent = grid
			cells[y][x] = c
		end
	end

	local snake = { { x = 8, y = 8 }, { x = 7, y = 8 }, { x = 6, y = 8 } }
	local dir = { x = 1, y = 0 }
	local nextDir = { x = 1, y = 0 }
	local food = { x = 12, y = 8 }
	local score = 0

	local function render()
		for y = 1, gridSize do
			for x = 1, gridSize do
				cells[y][x].BackgroundColor3 = Color3.fromRGB(24, 27, 36)
			end
		end
		cells[food.y][food.x].BackgroundColor3 = Color3.fromRGB(255, 90, 90)
		for i, p in ipairs(snake) do
			if p.x >= 1 and p.x <= gridSize and p.y >= 1 and p.y <= gridSize then
				cells[p.y][p.x].BackgroundColor3 = (i == 1) and Color3.fromRGB(90, 255, 140) or Color3.fromRGB(40, 200, 100)
			end
		end
	end

	local function placeFood()
		local free = {}
		local occupied = {}
		for _, p in ipairs(snake) do
			occupied[p.y * 100 + p.x] = true
		end
		for y = 1, gridSize do
			for x = 1, gridSize do
				if not occupied[y * 100 + x] then
					free[#free + 1] = { x = x, y = y }
				end
			end
		end
		if #free > 0 then
			food = free[math.random(1, #free)]
		end
	end

	local function gameOver()
		running = false
		showGameOver(grid, "Game Over", "Score: " .. score, function()
			if gameSession == session then
				startSnake()
			end
		end)
	end

	local function step()
		if not running then
			return
		end
		dir = nextDir
		local head = { x = snake[1].x + dir.x, y = snake[1].y + dir.y }
		if head.x < 1 or head.x > gridSize or head.y < 1 or head.y > gridSize then
			gameOver()
			return
		end
		local eating = (head.x == food.x and head.y == food.y)
		local limit = eating and #snake or (#snake - 1)
		for i = 1, limit do
			if snake[i].x == head.x and snake[i].y == head.y then
				gameOver()
				return
			end
		end
		table.insert(snake, 1, head)
		if eating then
			score = score + 1
			scoreLabel.Text = "Score: " .. score
			placeFood()
		else
			table.remove(snake)
		end
		render()
	end

	render()

	local inputConn = UserInputService.InputBegan:Connect(function(input)
		local focused = UserInputService:GetFocusedTextBox()
		if focused and focused.Parent and focused.Parent.Visible then
			return
		end
		local key = input.KeyCode
		local newDir
		if key == Enum.KeyCode.W or key == Enum.KeyCode.Up then
			newDir = { x = 0, y = -1 }
		elseif key == Enum.KeyCode.S or key == Enum.KeyCode.Down then
			newDir = { x = 0, y = 1 }
		elseif key == Enum.KeyCode.A or key == Enum.KeyCode.Left then
			newDir = { x = -1, y = 0 }
		elseif key == Enum.KeyCode.D or key == Enum.KeyCode.Right then
			newDir = { x = 1, y = 0 }
		end
		if newDir and not (newDir.x == -dir.x and newDir.y == -dir.y) then
			nextDir = newDir
		end
	end)

	-- On-screen arrows (mobile)
	local pad = Instance.new("Frame")
	pad.Size = UDim2.fromOffset(180, 32)
	pad.Position = UDim2.new(0.5, -90, 1, -42)
	pad.BackgroundTransparency = 1
	pad.ZIndex = 32
	pad.Parent = gameContent
	local padLayout = Instance.new("UIListLayout")
	padLayout.FillDirection = Enum.FillDirection.Horizontal
	padLayout.Padding = UDim.new(0, 6)
	padLayout.SortOrder = Enum.SortOrder.LayoutOrder
	padLayout.Parent = pad
	local arrows = {
		{ "←", -1, 0 },
		{ "↑", 0, -1 },
		{ "↓", 0, 1 },
		{ "→", 1, 0 },
	}
	for i, a in ipairs(arrows) do
		local b = gameButton(pad, a[1], UDim2.fromOffset(40, 32), UDim2.fromOffset(0, 0))
		b.TextSize = 18
		b.LayoutOrder = i
		b.MouseButton1Click:Connect(function()
			local newDir = { x = a[2], y = a[3] }
			if not (newDir.x == -dir.x and newDir.y == -dir.y) then
				nextDir = newDir
			end
		end)
	end

	bindGameKeys({ Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D, Enum.KeyCode.Up, Enum.KeyCode.Down, Enum.KeyCode.Left, Enum.KeyCode.Right })

	task.spawn(function()
		while running and gameSession == session do
			task.wait(0.16)
			step()
		end
	end)

	setGameCleanup(function()
		running = false
		inputConn:Disconnect()
		unbindGameKeys()
	end)
end

-- ===== Pong =====
local function startPong()
	clearGameContent()
	gameTitle.Text = "Pong"
	gameBackBtn.Visible = true
	local session = gameSession + 1
	gameSession = session

	local running = true
	local W, H = 320, 220

	local scoreLabel = gameLabel(gameContent, "You 0  x  0 CPU", UDim2.new(1, -20, 0, 24), UDim2.new(0, 10, 0, 8), 14, WHITE, true)
	scoreLabel.TextXAlignment = Enum.TextXAlignment.Center

	local canvas = Instance.new("Frame")
	canvas.Size = UDim2.fromOffset(W, H)
	canvas.Position = UDim2.new(0.5, -W / 2, 0, 42)
	canvas.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
	canvas.BorderSizePixel = 0
	canvas.ClipsDescendants = true
	canvas.ZIndex = 32
	canvas.Parent = gameContent
	corner(canvas, 8)

	local paddleW, paddleH = 8, 48
	local playerPaddle = Instance.new("Frame")
	playerPaddle.Size = UDim2.fromOffset(paddleW, paddleH)
	playerPaddle.BackgroundColor3 = Color3.fromRGB(90, 255, 140)
	playerPaddle.BorderSizePixel = 0
	playerPaddle.ZIndex = 33
	playerPaddle.Parent = canvas
	corner(playerPaddle, 3)

	local aiPaddle = Instance.new("Frame")
	aiPaddle.Size = UDim2.fromOffset(paddleW, paddleH)
	aiPaddle.BackgroundColor3 = Color3.fromRGB(255, 120, 120)
	aiPaddle.BorderSizePixel = 0
	aiPaddle.ZIndex = 33
	aiPaddle.Parent = canvas
	corner(aiPaddle, 3)

	local ball = Instance.new("Frame")
	ball.Size = UDim2.fromOffset(10, 10)
	ball.BackgroundColor3 = WHITE
	ball.BorderSizePixel = 0
	ball.ZIndex = 33
	ball.Parent = canvas
	corner(ball, 5)

	local playerY = H / 2 - paddleH / 2
	local aiY = playerY
	local targetPlayerY = playerY
	local ballPos = Vector2.new(W / 2 - 5, H / 2 - 5)
	local ballVel = Vector2.new(150, 100)
	local playerScore, aiScore = 0, 0

	local function resetBall(direction)
		ballPos = Vector2.new(W / 2 - 5, H / 2 - 5)
		ballVel = Vector2.new(160 * direction, math.random(-80, 80))
		if math.abs(ballVel.Y) < 40 then
			ballVel = Vector2.new(ballVel.X, 60)
		end
	end

	local function updateScore()
		scoreLabel.Text = ("You %d  x  %d CPU"):format(playerScore, aiScore)
	end

	local function finish()
		running = false
		local won = playerScore > aiScore
		showGameOver(canvas, won and "You win!" or "CPU wins", ("%d x %d"):format(playerScore, aiScore), function()
			if gameSession == session then
				startPong()
			end
		end)
	end

	local inputConn = UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		local abs = canvas.AbsolutePosition
		local relY = input.Position.Y - abs.Y
		targetPlayerY = math.clamp(relY - paddleH / 2, 0, H - paddleH)
	end)

	bindGameKeys({ Enum.KeyCode.W, Enum.KeyCode.S, Enum.KeyCode.Up, Enum.KeyCode.Down })

	task.spawn(function()
		while running and gameSession == session do
			local dt = RunService.RenderStepped:Wait()
			if not running then
				break
			end
			local speed = 260
			if keyDown(Enum.KeyCode.W, Enum.KeyCode.Up) then
				targetPlayerY = math.clamp(targetPlayerY - speed * dt, 0, H - paddleH)
			elseif keyDown(Enum.KeyCode.S, Enum.KeyCode.Down) then
				targetPlayerY = math.clamp(targetPlayerY + speed * dt, 0, H - paddleH)
			end
			playerY = playerY + (targetPlayerY - playerY) * math.min(1, dt * 20)

			local aiTarget = ballPos.Y - paddleH / 2
			local aiSpeed = 150
			if aiTarget > aiY then
				aiY = math.min(aiY + aiSpeed * dt, aiTarget)
			else
				aiY = math.max(aiY - aiSpeed * dt, aiTarget)
			end
			aiY = math.clamp(aiY, 0, H - paddleH)

			ballPos = ballPos + ballVel * dt
			if ballPos.Y <= 0 then
				ballPos = Vector2.new(ballPos.X, 0)
				ballVel = Vector2.new(ballVel.X, math.abs(ballVel.Y))
			end
			if ballPos.Y >= H - 10 then
				ballPos = Vector2.new(ballPos.X, H - 10)
				ballVel = Vector2.new(ballVel.X, -math.abs(ballVel.Y))
			end

			if ballVel.X < 0 and ballPos.X <= 10 + paddleW and ballPos.X >= 0 then
				if ballPos.Y + 10 >= playerY and ballPos.Y <= playerY + paddleH then
					ballPos = Vector2.new(10 + paddleW, ballPos.Y)
					local rel = ((ballPos.Y + 5) - (playerY + paddleH / 2)) / (paddleH / 2)
					ballVel = Vector2.new(math.abs(ballVel.X) * 1.05, rel * 220)
					if math.abs(ballVel.X) > 420 then
						ballVel = Vector2.new(420, ballVel.Y)
					end
				end
			end

			if ballVel.X > 0 and ballPos.X + 10 >= W - 10 - paddleW and ballPos.X <= W - 10 then
				if ballPos.Y + 10 >= aiY and ballPos.Y <= aiY + paddleH then
					ballPos = Vector2.new(W - 10 - paddleW - 10, ballPos.Y)
					local rel = ((ballPos.Y + 5) - (aiY + paddleH / 2)) / (paddleH / 2)
					ballVel = Vector2.new(-math.abs(ballVel.X) * 1.05, rel * 220)
					if math.abs(ballVel.X) > 420 then
						ballVel = Vector2.new(-420, ballVel.Y)
					end
				end
			end

			if ballPos.X < -10 then
				aiScore = aiScore + 1
				updateScore()
				if aiScore >= 5 then
					finish()
					break
				end
				resetBall(1)
			elseif ballPos.X > W + 10 then
				playerScore = playerScore + 1
				updateScore()
				if playerScore >= 5 then
					finish()
					break
				end
				resetBall(-1)
			end

			playerPaddle.Position = UDim2.fromOffset(10, playerY)
			aiPaddle.Position = UDim2.fromOffset(W - 10 - paddleW, aiY)
			ball.Position = UDim2.fromOffset(ballPos.X, ballPos.Y)
		end
	end)

	setGameCleanup(function()
		running = false
		inputConn:Disconnect()
		unbindGameKeys()
	end)
end

-- ===== Memory =====
local function startMemory()
	clearGameContent()
	gameTitle.Text = "Memory"
	gameBackBtn.Visible = true
	local session = gameSession + 1
	gameSession = session

	local running = true
	local accepting = false
	local sequence = {}
	local inputIndex = 1
	local level = 0

	local status = gameLabel(gameContent, "Watch the sequence...", UDim2.new(1, -20, 0, 24), UDim2.new(0, 10, 0, 8), 14, WHITE, true)
	status.TextXAlignment = Enum.TextXAlignment.Center

	local grid = Instance.new("Frame")
	grid.Size = UDim2.fromOffset(260, 220)
	grid.Position = UDim2.new(0.5, -130, 0, 48)
	grid.BackgroundTransparency = 1
	grid.ZIndex = 32
	grid.Parent = gameContent

	local colors = {
		Color3.fromRGB(230, 70, 70),
		Color3.fromRGB(70, 200, 120),
		Color3.fromRGB(70, 130, 230),
		Color3.fromRGB(230, 200, 70),
	}
	local positions = {
		UDim2.fromOffset(0, 0),
		UDim2.fromOffset(135, 0),
		UDim2.fromOffset(0, 115),
		UDim2.fromOffset(135, 115),
	}
	local buttons = {}

	local function flash(i, duration)
		local original = colors[i]
		buttons[i].BackgroundColor3 = original:Lerp(WHITE, 0.55)
		task.delay(duration, function()
			if buttons[i] and buttons[i].Parent then
				buttons[i].BackgroundColor3 = original
			end
		end)
	end

	local showSequence
	showSequence = function()
		accepting = false
		inputIndex = 1
		status.Text = "Watch..."
		task.spawn(function()
			task.wait(0.5)
			for _, idx in ipairs(sequence) do
				if not running or gameSession ~= session then
					return
				end
				flash(idx, 0.35)
				task.wait(0.55)
			end
			if running and gameSession == session then
				status.Text = "Your turn!"
				accepting = true
			end
		end)
	end

	for i = 1, 4 do
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromOffset(125, 105)
		b.Position = positions[i]
		b.BackgroundColor3 = colors[i]
		b.Text = ""
		b.BorderSizePixel = 0
		b.AutoButtonColor = false
		b.ZIndex = 33
		b.Parent = grid
		corner(b, 13)
		local st = Instance.new("UIStroke")
		st.Color = Color3.fromRGB(20, 20, 26)
		st.Thickness = 2
		st.Parent = b
		buttons[i] = b
		b.MouseButton1Click:Connect(function()
			if not running or not accepting then
				return
			end
			if i == sequence[inputIndex] then
				flash(i, 0.18)
				inputIndex = inputIndex + 1
				if inputIndex > #sequence then
					accepting = false
					level = level + 1
					status.Text = "Level " .. level .. "! Next..."
					task.delay(0.7, function()
						if running and gameSession == session then
							sequence[#sequence + 1] = math.random(1, 4)
							showSequence()
						end
					end)
				end
			else
				running = false
				accepting = false
				status.Text = "Wrong! Score: " .. level
				showGameOver(grid, "Game Over", "Level reached: " .. level, function()
					if gameSession == session then
						startMemory()
					end
				end)
			end
		end)
	end

	sequence = { math.random(1, 4) }
	showSequence()

	setGameCleanup(function()
		running = false
		accepting = false
	end)
end

-- ===== Tic-Tac-Toe =====
local function startTicTacToe()
	clearGameContent()
	gameTitle.Text = "Tic-Tac-Toe"
	gameBackBtn.Visible = true
	local session = gameSession + 1
	gameSession = session

	local running = true
	local status = gameLabel(gameContent, "You are X. Your turn!", UDim2.new(1, -20, 0, 24), UDim2.new(0, 10, 0, 8), 14, WHITE, true)
	status.TextXAlignment = Enum.TextXAlignment.Center

	local grid = Instance.new("Frame")
	grid.Size = UDim2.fromOffset(270, 270)
	grid.Position = UDim2.new(0.5, -135, 0, 42)
	grid.BackgroundTransparency = 1
	grid.ZIndex = 32
	grid.Parent = gameContent

	local board = {}
	local cells = {}
	local gameOver = false
	local playerTurn = true

	local function checkWinner(b)
		local lines = {
			{ 1, 2, 3 }, { 4, 5, 6 }, { 7, 8, 9 },
			{ 1, 4, 7 }, { 2, 5, 8 }, { 3, 6, 9 },
			{ 1, 5, 9 }, { 3, 5, 7 },
		}
		for _, l in ipairs(lines) do
			if b[l[1]] and b[l[1]] == b[l[2]] and b[l[2]] == b[l[3]] then
				return b[l[1]]
			end
		end
		for i = 1, 9 do
			if not b[i] then
				return nil
			end
		end
		return "draw"
	end

	local function finish(result)
		gameOver = true
		running = false
		local title
		if result == "X" then
			title = "You win!"
		elseif result == "O" then
			title = "CPU wins"
		else
			title = "Draw"
		end
		showGameOver(grid, title, "Tic-Tac-Toe", function()
			if gameSession == session then
				startTicTacToe()
			end
		end)
	end

	local function aiMove()
		if gameOver or not running then
			return
		end
		local function findMove(mark)
			for i = 1, 9 do
				if not board[i] then
					board[i] = mark
					local w = checkWinner(board)
					board[i] = nil
					if w == mark then
						return i
					end
				end
			end
			return nil
		end
		local move = findMove("O") or findMove("X")
		if not move then
			if not board[5] then
				move = 5
			else
				local corners = { 1, 3, 7, 9 }
				local freeCorners = {}
				for _, i in ipairs(corners) do
					if not board[i] then
						freeCorners[#freeCorners + 1] = i
					end
				end
				if #freeCorners > 0 then
					move = freeCorners[math.random(1, #freeCorners)]
				else
					local free = {}
					for i = 1, 9 do
						if not board[i] then
							free[#free + 1] = i
						end
					end
					move = free[math.random(1, #free)]
				end
			end
		end
		if move then
			board[move] = "O"
			cells[move].Text = "O"
			cells[move].TextColor3 = Color3.fromRGB(255, 120, 120)
		end
		local w = checkWinner(board)
		if w then
			finish(w)
		else
			playerTurn = true
			status.Text = "Your turn!"
		end
	end

	local function playerMove(i)
		if gameOver or not running or not playerTurn or board[i] then
			return
		end
		board[i] = "X"
		cells[i].Text = "X"
		cells[i].TextColor3 = Color3.fromRGB(120, 220, 255)
		local w = checkWinner(board)
		if w then
			finish(w)
			return
		end
		playerTurn = false
		status.Text = "CPU thinking..."
		task.delay(0.35, function()
			if running and gameSession == session then
				aiMove()
			end
		end)
	end

	for i = 1, 9 do
		local row = math.floor((i - 1) / 3)
		local col = (i - 1) % 3
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromOffset(86, 86)
		b.Position = UDim2.fromOffset(col * 92, row * 92)
		b.BackgroundColor3 = Color3.fromRGB(32, 35, 46)
		b.Text = ""
		b.TextColor3 = WHITE
		b.Font = Enum.Font.GothamBold
		b.TextSize = 38
		b.BorderSizePixel = 0
		b.AutoButtonColor = false
		b.ZIndex = 33
		b.Parent = grid
		corner(b, 8)
		local st = Instance.new("UIStroke")
		st.Color = Color3.fromRGB(70, 75, 90)
		st.Thickness = 1.5
		st.Parent = b
		cells[i] = b
		b.MouseButton1Click:Connect(function()
			playerMove(i)
		end)
	end

	setGameCleanup(function()
		running = false
	end)
end

-- ===== Game menu =====
local function openGameMenu()
	clearGameContent()
	gameTitle.Text = "Mini Games"
	gameBackBtn.Visible = false
	gameWindow.Visible = true

	local list = Instance.new("Frame")
	list.Size = UDim2.new(1, -24, 1, -24)
	list.Position = UDim2.fromOffset(12, 12)
	list.BackgroundTransparency = 1
	list.ZIndex = 32
	list.Parent = gameContent

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 8)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = list

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, 0, 0, 24)
	title.BackgroundTransparency = 1
	title.Text = "Choose a game:"
	title.TextColor3 = Color3.fromRGB(200, 205, 220)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Font = Enum.Font.GothamBold
	title.TextSize = 13
	title.LayoutOrder = 0
	title.ZIndex = 32
	title.Parent = list

	local games = {
		{ name = "Snake", desc = "Eat apples and don't hit the walls", start = startSnake },
		{ name = "Pong", desc = "First to 5 points wins", start = startPong },
		{ name = "Memory", desc = "Repeat the color sequence", start = startMemory },
		{ name = "Tic-Tac-Toe", desc = "You are X, beat the CPU", start = startTicTacToe },
	}

	for i, g in ipairs(games) do
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, 0, 0, 42)
		b.BackgroundColor3 = btnColor()
		b.Text = g.name .. "  -  " .. g.desc
		b.TextColor3 = WHITE
		b.Font = Enum.Font.GothamBold
		b.TextSize = 12
		b.TextWrapped = true
		b.BorderSizePixel = 0
		b.AutoButtonColor = false
		b.LayoutOrder = i
		b.ZIndex = 33
		b.Parent = list
		corner(b, 8)
		local st = Instance.new("UIStroke")
		st.Color = OFF_STROKE
		st.Thickness = 1.5
		st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		st.Parent = b
		b.MouseButton1Click:Connect(function()
			g.start()
		end)
	end
end

gameBackBtn.MouseButton1Click:Connect(function()
	openGameMenu()
end)

gameCloseBtn.MouseButton1Click:Connect(function()
	clearGameContent()
	gameWindow.Visible = false
end)

local playGameBtn = makeButton(playerPage, "Play Game", 3)
playGameBtn.Name = "PlayGame"
playGameBtn.MouseButton1Click:Connect(function()
	openGameMenu()
end)

-- Switch RGB animations and borders globally without changing toggle ON/OFF states.
local function refreshRgb()
    for _, grad in ipairs(rgbGradients) do
        if grad and grad.Parent then
            -- Toggle gradients are restored below according to their actual state.
            grad.Enabled = false
        end
    end
    for _, paint in ipairs(toggleRefreshers) do
        paint()
    end
end

-- SETTINGS page
local settingsPage = makePage(body, 4)
settingsPage.Visible = false

-- Keep FPS Boost enabled across queued teleports; a fresh/manual execution starts with it OFF.
if not fromQueue then
    state.fpsBoost = false
    saveSettings()
end
local fpsToggleButton, fpsToggleSetter = makeToggle(settingsPage, "FPS BOOST", 0, function(v)
    state.fpsBoost = v
    saveSettings()
    setFpsBoost(v)
end, fromQueue and state.fpsBoost == true)
env.SatisHubSetFpsBoostOff = function()
    if alive() then fpsToggleSetter(false) end
end
-- A manual launch must also restore the 3D renderer, which can remain disabled
-- from a prior execution or a teleport when a previous GUI was destroyed.
if not (fromQueue and state.fpsBoost == true) then
    pcall(function() RunService:Set3dRenderingEnabled(true) end)
end

-- Preset themes remain available in About; manual hex colors and old swatches removed.



makeToggle(settingsPage, "Transparent Background", 5, function(v)
	state.transparent = v
	refreshTransparency()
end, state.transparent)

local autoExecReady = false
makeToggle(settingsPage, "Auto Execute On Teleport", 6, function(v)
	state.autoExecTeleport = v
	if autoExecReady then
		setAutoExecTeleport(v)
	end
end, state.autoExecTeleport)
autoExecReady = true

-- Display the new settings first so they are easy to find.

makeToggle(settingsPage, "Anti-AFK", 8.5, function(v)
    state.antiAfk = v
end, state.antiAfk)

makeToggle(settingsPage, "Auto Scan Units (20s)", 9, function(v)
    state.autoScanUnits = v
    if v then requestAutoScan() end
end, state.autoScanUnits)

makeToggle(settingsPage, "Incognito Mode", 10, function(v)
    state.incognitoMode = v
    refreshIncognito()
end, state.incognitoMode)

state.rgbEnabled = false
refreshRgb()

-- ===== Configurable minimize / restore keybind =====
-- Runs in its own scope to avoid adding locals to the main chunk.
do
    local function keyName()
        local stored = tostring(state.minimizeKey or "RightShift")
        return Enum.KeyCode[stored] and stored or "RightShift"
    end

    local capture = false
    local keyButton = makeButton(settingsPage, "Minimize Key: " .. keyName(), 12)

    keyButton.MouseButton1Click:Connect(function()
        capture = true
        keyButton.Text = "Press a key (Esc to cancel)"
    end)

    UserInputService.InputBegan:Connect(function(input, processed)
        if not alive() or input.UserInputType ~= Enum.UserInputType.Keyboard then
            return
        end
        if capture then
            capture = false
            if input.KeyCode ~= Enum.KeyCode.Escape and input.KeyCode ~= Enum.KeyCode.Unknown then
                state.minimizeKey = input.KeyCode.Name
                saveSettings()
            end
            keyButton.Text = "Minimize Key: " .. keyName()
            return
        end
        -- Don't toggle while typing a key or using another game's menu.
        if processed or UserInputService:GetFocusedTextBox() then
            return
        end
        if input.KeyCode.Name == keyName() and gui.Enabled and not keyPage.Visible then
            setMinimized(not miniIcon.Visible)
        end
    end)
end

-- Misc: optional ten-at-a-time special banner spins. GEMS ARE SPENT.
local miscPage = makePage(body, 6)
miscPage.Visible = false
makeToggle(miscPage, "Auto Spin Special Banner x10 (gems)", 1, function(v)
    state.autoSpinSpecialBanner10 = v
end, state.autoSpinSpecialBanner10)
makeToggle(miscPage, "Auto Collect Battle Pass Rewards", 2, function(v)
    state.autoCollectBattlePass = v
end, state.autoCollectBattlePass)


-- ABOUT page
local aboutPage = makePage(body, 7)
aboutPage.Visible = false

local function makeText(parentObj, text, order, size, color, bold)
	local l = Instance.new("TextLabel")
	l.Size = UDim2.new(1, -20, 0, 0)
	l.AutomaticSize = Enum.AutomaticSize.Y
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextWrapped = true
	l.TextColor3 = color or Color3.fromRGB(220, 220, 220)
	l.Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham
	l.TextSize = size or 12
	l.TextXAlignment = Enum.TextXAlignment.Center
	l.LayoutOrder = order
	l.Parent = parentObj
	return l
end

makeText(aboutPage, "SatisHub V3.9.16  |  Clean Edition", 1, 16, WHITE, true)
makeText(aboutPage, "Discord: satis1x", 2, 14, Color3.fromRGB(210, 210, 220), true)

local copyBtn = makeButton(aboutPage, "Copy Discord", 3)
copyBtn.MouseButton1Click:Connect(function()
	local clip = setclipboard or toclipboard or (syn and syn.write_clipboard)
	local ok = clip and pcall(clip, "satis1x")
	copyBtn.Text = ok and "Copied!" or "Not supported"
	task.delay(1.5, function()
		copyBtn.Text = "Copy Discord"
	end)
end)

local refreshFullTheme -- assigned after the main shell is built
local presetItems = {}
local presetFrame -- referenced by the theme repaint function below
do
local themesTitle = makeText(aboutPage, "TEMAS", 6, 13, WHITE, true)
themesTitle.TextXAlignment = Enum.TextXAlignment.Center
presetFrame = Instance.new("Frame")
presetFrame.Name = "PresetThemeGrid"
presetFrame.Size = UDim2.new(1, -22, 0, 426)
presetFrame.BackgroundTransparency = 1
presetFrame.LayoutOrder = 7
presetFrame.Parent = aboutPage
local presetGrid = Instance.new("UIGridLayout")
presetGrid.FillDirectionMaxCells = 1
presetGrid.CellSize = UDim2.new(1, -4, 0, 40)
presetGrid.CellPadding = UDim2.fromOffset(0, 7)
presetGrid.SortOrder = Enum.SortOrder.LayoutOrder
presetGrid.Parent = presetFrame
for i, preset in ipairs(THEME_PRESETS) do
    local button = Instance.new("TextButton")
    button.Name = "Theme_" .. preset.id
    button.LayoutOrder = i
    button.Size = UDim2.new(1, -4, 0, 40)
    button.BackgroundColor3 = preset.panel
    button.Text = ""
    button.AutoButtonColor = true
    button.BorderSizePixel = 0
    button.Parent = presetFrame
    corner(button, 9)
    local outline = Instance.new("UIStroke")
    outline.Thickness = 1
    outline.Color = preset.control
    outline.Parent = button
    local colorDot = Instance.new("Frame")
    colorDot.Name = "ColorDot"
    colorDot.Size = UDim2.fromOffset(12, 12)
    colorDot.Position = UDim2.fromOffset(13, 14)
    colorDot.BackgroundColor3 = preset.accent
    colorDot.BorderSizePixel = 0
    colorDot.Parent = button
    corner(colorDot, 6)
    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, -47, 1, 0)
    label.Position = UDim2.fromOffset(38, 0)
    label.BackgroundTransparency = 1
    label.Font = Enum.Font.GothamMedium
    label.TextSize = 11
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Text = preset.name
    label.TextColor3 = preset.text
    label.Parent = button
    button.MouseButton1Click:Connect(function()
        currentPalette = preset
        state.themePreset = preset.id
        state.themeColor = ""
        if refreshFullTheme then refreshFullTheme() end
        saveSettings()
    end)
    presetItems[#presetItems + 1] = {button=button, outline=outline, id=preset.id, color=preset.accent}
end
end

-- ===== V3.7 ANIME PURPLE: layout only. All pages and their callbacks are kept. =====
local animeUI = {}
do
    -- The key page stays outside the app shell until authentication succeeds.
    animeUI.shell = Instance.new("Frame")
    animeUI.shell.Name = "AnimePurpleShell"
    animeUI.shell.LayoutOrder = 2
    animeUI.shell.Size = UDim2.new(1, 0, 0, 393)
    animeUI.shell.BackgroundTransparency = 1
    animeUI.shell.Visible = false
    animeUI.shell.Parent = body

    local side = Instance.new("Frame")
    side.Name = "AnimePurpleSidebar"
    side.Size = UDim2.new(0, 151, 1, 0)
    side.Position = UDim2.fromOffset(0, 0)
    side.BackgroundColor3 = Color3.fromRGB(22, 24, 31)
    side.BorderSizePixel = 0
    side.Parent = animeUI.shell
    local sideLine = Instance.new("Frame")
    sideLine.Name = "PurpleDivider"
    sideLine.Position = UDim2.new(1, -1, 0, 13)
    sideLine.Size = UDim2.new(0, 1, 1, -26)
    sideLine.BackgroundColor3 = Color3.fromRGB(58, 63, 76)
    sideLine.BorderSizePixel = 0
    sideLine.Parent = side

    tabsRow.Parent = side
    tabsRow.Position = UDim2.fromOffset(0, 8)
    tabsRow.Size = UDim2.new(1, 0, 0, 340)
    tabsRow.BackgroundTransparency = 1
    tabsLayout.FillDirection = Enum.FillDirection.Vertical
    tabsLayout.Padding = UDim.new(0, 5)
    tabsLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
    tabsLayout.VerticalAlignment = Enum.VerticalAlignment.Top
    tabsPad.PaddingTop = UDim.new(0, 5)
    tabsPad.PaddingLeft = UDim.new(0, 9)
    tabsPad.PaddingRight = UDim.new(0, 9)

    local sideDecoration = Instance.new("TextLabel")
    sideDecoration.Name = "SidebarCaption"
    sideDecoration.Position = UDim2.new(0, 25, 1, -53)
    sideDecoration.Size = UDim2.new(1, -30, 0, 29)
    sideDecoration.BackgroundTransparency = 1
    sideDecoration.Text = ""
    sideDecoration.Font = Enum.Font.GothamBold
    sideDecoration.TextSize = 10
    sideDecoration.TextColor3 = Color3.fromRGB(135, 145, 164)
    sideDecoration.TextXAlignment = Enum.TextXAlignment.Left
    sideDecoration.Parent = side

    local right = Instance.new("Frame")
    right.Name = "AnimePurpleContent"
    right.Position = UDim2.fromOffset(159, 7)
    right.Size = UDim2.new(1, -167, 1, -14)
    right.BackgroundColor3 = Color3.fromRGB(25, 28, 36)
    right.BorderSizePixel = 0
    right.ClipsDescendants = true
    right.Parent = animeUI.shell
    corner(right, 9)
    local rStroke = Instance.new("UIStroke")
    rStroke.Color = Color3.fromRGB(60, 67, 80)
    rStroke.Thickness = 1
    rStroke.Parent = right

    local backdrop = Instance.new("Frame")
    backdrop.Size = UDim2.new(1, 0, 0, 0)
    backdrop.BackgroundTransparency = 1
    backdrop.BackgroundColor3 = Color3.fromRGB(31, 35, 44)
    backdrop.BorderSizePixel = 0
    backdrop.Parent = right
    local bgGradient = Instance.new("UIGradient")
    bgGradient.Rotation = 0
    bgGradient.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(35, 39, 49)),
        ColorSequenceKeypoint.new(0.55, Color3.fromRGB(31, 35, 44)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(25, 28, 36))
    })
    bgGradient.Parent = backdrop

    local bannerAsset = nil -- Simple layout: no decorative banner
    if bannerAsset then
        local banner = Instance.new("ImageLabel")
        banner.Name = "MeliodasAnimeBackground"
        banner.Size = UDim2.new(1, 0, 0, 186)
        banner.Position = UDim2.fromOffset(0, 0)
        banner.BackgroundTransparency = 1
        banner.Image = bannerAsset
        banner.ImageTransparency = 0.08
        banner.ScaleType = Enum.ScaleType.Crop
        banner.Parent = right
    end
    -- Soft fade under the character, so controls remain legible.
    local fade = Instance.new("Frame")
    fade.Name = "AnimePurpleBannerFade"
    fade.Position = UDim2.fromOffset(0, 60)
    fade.Size = UDim2.new(1, 0, 0, 0)
    fade.BackgroundColor3 = Color3.fromRGB(24, 7, 45)
    fade.BorderSizePixel = 0
    fade.Parent = right
    local fadeG = Instance.new("UIGradient")
    fadeG.Rotation = 90
    fadeG.Transparency = NumberSequence.new({
        NumberSequenceKeypoint.new(0, 1),
        NumberSequenceKeypoint.new(1, 0)
    })
    fadeG.Parent = fade

    animeUI.pageTitle = Instance.new("TextLabel")
    animeUI.pageTitle.Name = "AnimePageTitle"
    animeUI.pageTitle.Size = UDim2.new(1, -66, 0, 34)
    animeUI.pageTitle.Position = UDim2.fromOffset(0, 10)
    animeUI.pageTitle.BackgroundTransparency = 1
    animeUI.pageTitle.Text = "Main"
    animeUI.pageTitle.TextXAlignment = Enum.TextXAlignment.Center
    animeUI.pageTitle.TextColor3 = Color3.fromRGB(250, 238, 255)
    animeUI.pageTitle.Font = Enum.Font.GothamBold
    animeUI.pageTitle.TextSize = 20
    animeUI.pageTitle.TextStrokeColor3 = Color3.fromRGB(17, 4, 29)
    animeUI.pageTitle.TextStrokeTransparency = 1
    animeUI.pageTitle.Parent = right
    animeUI.pageIcon = nil -- no page icons outside Demon Event

    animeUI.pageDesc = Instance.new("TextLabel")
    animeUI.pageDesc.Name = "AnimePageDesc"
    animeUI.pageDesc.Position = UDim2.fromOffset(0, 43)
    animeUI.pageDesc.Size = UDim2.new(1, -45, 0, 27)
    animeUI.pageDesc.BackgroundTransparency = 1
    animeUI.pageDesc.Text = "Core automation features"
    animeUI.pageDesc.Font = Enum.Font.GothamMedium
    animeUI.pageDesc.TextSize = 11
    animeUI.pageDesc.TextXAlignment = Enum.TextXAlignment.Left
    animeUI.pageDesc.TextColor3 = Color3.fromRGB(161, 170, 184)
    animeUI.pageDesc.Parent = right

    animeUI.scroll = Instance.new("ScrollingFrame")
    animeUI.scroll.Name = "AnimePurplePageScroll"
    animeUI.scroll.Position = UDim2.fromOffset(10, 49)
    animeUI.scroll.Size = UDim2.new(1, -22, 1, -58)
    animeUI.scroll.BackgroundTransparency = 1
    animeUI.scroll.BorderSizePixel = 0
    animeUI.scroll.ScrollBarThickness = 3
    animeUI.scroll.ScrollBarImageColor3 = currentPalette.accent
    animeUI.scroll.CanvasSize = UDim2.new(0,0,0,0)
    animeUI.scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
    animeUI.scroll.ScrollingDirection = Enum.ScrollingDirection.Y
    animeUI.scroll.Parent = right
    local pagesLayout = Instance.new("UIListLayout")
    pagesLayout.SortOrder = Enum.SortOrder.LayoutOrder
    pagesLayout.Padding = UDim.new(0, 5)
    pagesLayout.Parent = animeUI.scroll
    for _, p in ipairs({mainPage, eventPage, demonPage, halloweenPage, playerPage, settingsPage, miscPage, aboutPage}) do
        p.Parent = animeUI.scroll
        p.Size = UDim2.new(1, -4, 0, 0)
        p.BackgroundTransparency = 1
    end
end

-- Apply all theme swatches consistently, including the sidebar, content and footer.
refreshFullTheme = function()
    local p = currentPalette
    OFF_STROKE = p.accent:Lerp(p.control, 0.66)
    applyTheme(p.base)
    header.BackgroundColor3 = p.sidebar
    topAccentLine.BackgroundColor3 = p.accent
    if updateFpsBoostTheme then updateFpsBoostTheme() end
    black.BackgroundColor3 = p.base
    userBar.BackgroundColor3 = p.sidebar
    userLabel.TextColor3 = p.text
    local avatarOutline = avatar:FindFirstChildOfClass("UIStroke")
    if avatarOutline then avatarOutline.Color = p.accent end
    local executorField = userBar:FindFirstChild("ExecutorName")
    if executorField then executorField.TextColor3 = p.muted end
    local ready = userBar:FindFirstChild("AnimePurpleStatus")
    if ready then ready.TextColor3 = p.muted end
    local topGradient = frame:FindFirstChild("SatisV31PanelGradient")
    if topGradient then
        topGradient.Color = ColorSequence.new(p.sidebar, p.base)
    end
    local shell = animeUI.shell
    local side = shell:FindFirstChild("AnimePurpleSidebar")
    local right = shell:FindFirstChild("AnimePurpleContent")
    if side then
        side.BackgroundColor3 = p.sidebar
        local caption = side:FindFirstChild("SidebarCaption")
        if caption then caption.TextColor3 = p.muted end
        local divider = side:FindFirstChild("PurpleDivider")
        if divider then divider.BackgroundColor3 = p.control end
    end
    if right then
        right.BackgroundColor3 = p.panel
        for _, child in ipairs(right:GetChildren()) do
            if child:IsA("Frame") and child.BackgroundTransparency == 0 then
                child.BackgroundColor3 = p.control
                local grad = child:FindFirstChildOfClass("UIGradient")
                if grad then grad.Color = ColorSequence.new(p.control, p.panel) end
            end
        end
    end
    animeUI.pageTitle.TextColor3 = p.text
    animeUI.pageDesc.TextColor3 = p.muted
    animeUI.pageDesc.Visible = false
    animeUI.scroll.ScrollBarImageColor3 = p.accent
    for _, info in pairs(tabInfo) do
        info.btn.BackgroundColor3 = p.control
        info.label.TextColor3 = p.muted
        info.underline.BackgroundColor3 = p.accent
    end
    local mainBorder = frame:FindFirstChild("AnimePurpleOuterGlow")
    if mainBorder then
        mainBorder.Color = p.accent
        mainBorder.Transparency = 0.18
    end
    local contentBorder = right and right:FindFirstChildOfClass("UIStroke")
    if contentBorder then
        contentBorder.Color = p.accent
        contentBorder.Transparency = 0.38
    end
    animeCloseBtn.BackgroundColor3 = p.control
    minBtn.BackgroundColor3 = p.control
    titulo.TextColor3 = p.text
    titleGrad.Color = ColorSequence.new(p.text, p.accent)
    miniIcon.BackgroundColor3 = p.panel
    gameWindow.BackgroundColor3 = p.panel
    gameHeader.BackgroundColor3 = p.sidebar
    for _, elem in ipairs(gui:GetDescendants()) do
        if elem:IsA("TextButton") and elem:FindFirstChild("OptionName") then
            elem.BackgroundColor3 = p.control
            local nameText = elem:FindFirstChild("OptionName")
            if nameText then nameText.TextColor3 = p.text end
        elseif elem:IsA("UIStroke") then
            local owner = elem.Parent
            if owner and not owner:IsDescendantOf(presetFrame) then
                if owner.Name == "Knob" then
                    elem.Color = p.accent
                elseif owner == frame or owner == gameWindow or owner == animeCloseBtn
                        or owner == miniIcon or owner == right then
                    elem.Color = p.accent
                elseif owner:IsA("TextButton") and owner:FindFirstChild("OptionName") then
                    -- Toggle outlines are repainted by their own ON/OFF refresher below.
                else
                    -- Neutral outline from the selected palette; no persistent violet borders.
                    elem.Color = p.accent:Lerp(p.control, 0.55)
                end
            end
        end
    end
    -- Keep event/photo icon frames light while selecting a new preset.
    for _, fn in ipairs(toggleRefreshers) do fn() end
    for _, item in ipairs(presetItems) do
        item.outline.Thickness = item.id == state.themePreset and 2 or 1
        item.outline.Color = item.id == state.themePreset and item.color or currentPalette.control:Lerp(item.color, 0.18)
    end
    refreshTabs()
    refreshTransparency()
end

-- Tab switching
local function showTab(name)
    -- V3: short scale/fade-feel transition without delaying functionality.
    -- A per-page UIScale avoids modifying the size of the automatic layout.
    if activeTab == name and ((name == "main" and mainPage.Visible) or
        (name == "event" and eventPage.Visible) or
        (name == "demon" and demonPage.Visible) or
        (name == "halloween" and halloweenPage.Visible) or
        (name == "player" and playerPage.Visible) or
        (name == "settings" and settingsPage.Visible) or
        (name == "misc" and miscPage.Visible) or
        (name == "about" and aboutPage.Visible)) then
        return
    end
    activeTab = name
    mainPage.Visible = (name == "main")
    eventPage.Visible = (name == "event")
    demonPage.Visible = (name == "demon")
    halloweenPage.Visible = (name == "halloween")
    playerPage.Visible = (name == "player")
    settingsPage.Visible = (name == "settings")
    miscPage.Visible = (name == "misc")
    aboutPage.Visible = (name == "about")
    refreshTabs()
    if animeUI.pageTitle then
        local titleData = ({
            main = {"Main", "Core automation features"},
            event = {"Summer Event", "Summer matchmaking and cards"},
            demon = {"Demon Event", "Swordsmith day / night stages"},
            halloween = {"Halloween Event", ""},
            player = {"Player", "Player tools and mini games"},
            settings = {"Settings", "Customize your SatisHub"},
            misc = {"Misc", "Special banner and extras"},
            about = {"About", "Script information and credits"}
        })[name]
        animeUI.pageTitle.Text = titleData[1]
        if animeUI.pageIcon then animeUI.pageIcon:Destroy(); animeUI.pageIcon = nil end
        animeUI.pageTitle.Position = UDim2.fromOffset(0, 10)
        animeUI.pageTitle.Size = UDim2.new(1, 0, 0, 29)
        animeUI.pageTitle.TextXAlignment = Enum.TextXAlignment.Center
        -- Keep the page header clean; event pictograms live only in the sidebar.
        animeUI.pageDesc.Text = ""
        animeUI.pageDesc.Visible = false
        animeUI.scroll.CanvasPosition = Vector2.new(0, 0)
        -- Keep title static to reduce UI work on switching.
    end
    -- No page-scale tween: faster switching and fewer rendering updates.

end

tabInfo.main.btn.MouseButton1Click:Connect(function()
	showTab("main")
end)
tabInfo.event.btn.MouseButton1Click:Connect(function()
	showTab("event")
end)
tabInfo.demon.btn.MouseButton1Click:Connect(function()
    showTab("demon")
end)
tabInfo.halloween.btn.MouseButton1Click:Connect(function()
    showTab("halloween")
end)
tabInfo.player.btn.MouseButton1Click:Connect(function()
	showTab("player")
end)
tabInfo.settings.btn.MouseButton1Click:Connect(function()
	showTab("settings")
end)
tabInfo.misc.btn.MouseButton1Click:Connect(function()
    showTab("misc")
end)
tabInfo.about.btn.MouseButton1Click:Connect(function()
	showTab("about")
end)

-- Key session: valid for 24 hours OR until a new script version is published.
-- Existing users must verify once to create the new session record.
local function hasValidKeySession()
    return state.savedKey == KEY
        and state.keyAuthVersion == KEY_AUTH_VERSION
        and tonumber(state.keyValidUntil) ~= nil
        and os.time() < tonumber(state.keyValidUntil)
end

local keyVerified = false
local function unlockMenu()
    keyPage.Visible = false
    animeUI.shell.Visible = true
    userBar.Visible = true
    frame.Size = UDim2.fromOffset(700, 0)
    tabsRow.Visible = true
    showTab("main")
    setMinimized(true)
end

local function verificar()
    if keyVerified then return end
    if normalizeKey(caixaKey.Text) == KEY then
        keyVerified = true
        msgKey.Text = "Success!"
        msgKey.TextColor3 = Color3.fromRGB(80, 230, 130)
        botaoKey.Text = "Success!"
        caixaKey.TextEditable = false
        state.savedKey = KEY
        state.keyAuthVersion = KEY_AUTH_VERSION
        state.keyValidUntil = os.time() + KEY_SESSION_SECONDS
        saveSettings()

        task.spawn(function()
            task.wait(2)
            if not alive() or not gui.Parent then return end
            -- Early Version notice is shown ONLY after the first correct key.
            -- It never appears again once Continue has been clicked.
            showFirstKeyNotice()
            if not alive() or not gui.Parent then return end
            unlockMenu()
        end)
    else
        msgKey.TextColor3 = ERROR_COLOR
        msgKey.Text = "Invalid key"
    end
end

botaoKey.MouseButton1Click:Connect(verificar)
caixaKey.FocusLost:Connect(function(enter)
    if enter then verificar() end
end)

-- Manual launches and queued teleports both reuse the same verified session.
if hasValidKeySession() then
    keyVerified = true
    unlockMenu()
else
    -- Leave the key on screen when the 24h period expires or the build changes.
    state.savedKey = ""
    state.keyAuthVersion = ""
    state.keyValidUntil = 0
    saveSettings()
end

-- Restore a saved custom background without losing its other palette colors.
if false and state.themePreset == "Custom" and tostring(state.themeColor or "") ~= "" then
    local ok, value = pcall(Color3.fromHex, state.themeColor)
    if ok and value then
        currentPalette = {id="Custom", base=value, sidebar=currentPalette.sidebar, panel=currentPalette.panel,
            control=currentPalette.control, accent=currentPalette.accent, muted=currentPalette.muted, text=currentPalette.text}
    end
end
refreshFullTheme()
refreshRgb()

-- ===== Anti-spam: votes and card selection =====
-- These remotes were previously called every 1.5 seconds even if the game had
-- already accepted the vote. Use a single start vote per activation and strict
-- cooldowns for wave/card actions. Never issue these while leaving the match.
local matchEnding = false
local startVoted = false
local cardNextAt = 0
local skipNextAt = 0
local replayVoted = false
local CARD_COOLDOWN = 30
local SKIP_COOLDOWN = 15

-- Auto Start: once per activation. Switching OFF arms it for the next activation.
task.spawn(function()
    while alive() do
        if not state.autoStart then
            startVoted = false
        elseif not matchEnding and not startVoted then
            startVoted = true
            invoke("vote_start")
            print("[SatisHub] Auto Start: sent once (anti-spam)")
        end
        task.wait(1)
    end
end)

-- Card selection: at most one request per 30 seconds. Never spam the server.
task.spawn(function()
    while alive() do
        local opt
        if state.randomCard then
            opt = tostring(math.random(1, 3))
        elseif state.autoCard then
            opt = tostring(state.cardOption)
        end
        if not opt then
            cardNextAt = 0
        elseif not matchEnding and os.clock() >= cardNextAt then
            cardNextAt = os.clock() + CARD_COOLDOWN
            invoke("select_roguelike_option", opt)
        end
        task.wait(1)
    end
end)

-- Skip Wave: maximum one request every 15 seconds.
task.spawn(function()
    while alive() do
        if not state.autoSkip then
            skipNextAt = 0
        elseif not matchEnding and os.clock() >= skipNextAt then
            skipNextAt = os.clock() + SKIP_COOLDOWN
            invoke("vote_wave_skip")
        end
        task.wait(1)
    end
end)

-- Replay vote only when game_finished fires (if Auto Leave is disabled).
-- This avoids casting a replay vote repeatedly during an active match.
do
    local s2cFolder = endpoints and endpoints:FindFirstChild("server_to_client")
    local finishedRemote = s2cFolder and s2cFolder:FindFirstChild("game_finished")
    if finishedRemote and finishedRemote:IsA("RemoteEvent") then
        finishedRemote.OnClientEvent:Connect(function()
            if alive() and state.autoReplay and not state.autoLeave and not replayVoted then
                replayVoted = true
                task.delay(2, function()
                    if alive() and state.autoReplay and not state.autoLeave then
                        invoke("set_game_finished_vote", "replay")
                    end
                end)
            end
        end)
    end
end

-- ===== Auto Leave V3.9.5: event + real results GUI + controlled recovery =====
-- Game returns to lobby using ReplicatedStorage.endpoints.client_to_server.teleport_back_to_lobby.
-- Server decides whether teleport can occur. Never hammer the server or hide failures.
-- Every new script execution gets a fresh per-round state; the old run exits through alive().
local function startAutoLeave()
    local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui", 15)
    if not playerGui then
        warn("[SatisHub] Auto Leave: PlayerGui unavailable")
        return
    end

    local active = false
    local teleporting = false
    local endSource = nil
    local endedAt = 0
    local resultsWereVisible = false
    local resultsGoneAt = nil
    local matchSequence = 0
    local remoteAttempts = 0
    local guiAttempts = 0
    local remotePending = false
    local remotePendingAt = 0
    local remoteRequestedAt = 0
    local nextRemoteLookupAt = 0
    local remoteRejected = false
    local pendingTimeoutLogged = false
    local finalWarningLogged = false

    local FIRST_DELAY = 3
    local GUI_FALLBACK_DELAY = 14
    local REMOTE_RETRY_DELAY = 28
    local MAX_REMOTE_REQUESTS = 2

    local function note(s)
        print("[SatisHub] Auto Leave V3.9.5: " .. s)
    end

    local function isVisible(obj)
        local node = obj
        while node and node ~= playerGui do
            if node:IsA("ScreenGui") and not node.Enabled then return false end
            if node:IsA("GuiObject") and not node.Visible then return false end
            node = node.Parent
        end
        return node == playerGui
    end

    -- Some games put text inside a separate TextLabel rather than on the clickable button.
    local function findButtonParent(obj)
        local node = obj
        while node and node ~= playerGui do
            if node:IsA("GuiButton") then return node end
            node = node.Parent
        end
        return nil
    end

    -- Return: end-of-match UI visible, actual clickable Return to Lobby button (if found).
    local function inspectResults()
        local lobby, replay, waiting = false, false, false
        local lobbyButton = nil
        for _, obj in ipairs(playerGui:GetDescendants()) do
            if (obj:IsA("TextLabel") or obj:IsA("TextButton")) and isVisible(obj) then
                local label = tostring(obj.Text):lower():gsub("%s+", " ")
                if label:find("return to lobby", 1, true) then
                    lobby = true
                    lobbyButton = lobbyButton or findButtonParent(obj)
                elseif label == "replay" then
                    replay = true
                elseif label:find("waiting for players", 1, true)
                    or label:find("waiting for server", 1, true) then
                    waiting = true
                end
            end
        end
        return (lobby and (replay or waiting)), lobbyButton
    end

    local function armNextMatch(reason)
        matchSequence = matchSequence + 1 -- invalidates callbacks from earlier matches
        active = false
        endSource = nil
        endedAt = 0
        resultsWereVisible = false
        resultsGoneAt = nil
        remoteAttempts = 0
        guiAttempts = 0
        remotePending = false
        remotePendingAt = 0
        remoteRequestedAt = 0
        nextRemoteLookupAt = 0
        remoteRejected = false
        pendingTimeoutLogged = false
        finalWarningLogged = false
        matchEnding = false
        replayVoted = false
        startVoted = false
        cardNextAt = 0
        skipNextAt = 0
        note("ready for another match (" .. tostring(reason) .. ")")
    end

    local function markFinished(reason)
        if not alive() or teleporting or active or not state.autoLeave then return end
        active = true
        endSource = reason
        endedAt = os.clock()
        resultsGoneAt = nil
        matchEnding = true -- pause auto start, wave, cards, place and upgrade
        note("match ended via " .. reason .. "; waiting for lobby action")
    end

    -- Roblox confirms the teleport via this event, not by the return value of InvokeServer().
    pcall(function()
        Players.LocalPlayer.OnTeleport:Connect(function(phase)
            if phase == Enum.TeleportState.Started or phase == Enum.TeleportState.InProgress then
                teleporting = true
                note("teleport started")
            elseif phase == Enum.TeleportState.Failed then
                teleporting = false
                warn("[SatisHub] Auto Leave: teleport failed (server/client)")
            end
        end)
    end)

    -- Hook the event even if ReplicatedStorage creates it a little after this script runs.
    task.spawn(function()
        local eps = ReplicatedStorage:WaitForChild("endpoints", 20)
        local events = eps and eps:WaitForChild("server_to_client", 20)
        local remote = events and events:WaitForChild("game_finished", 20)
        if remote and remote:IsA("RemoteEvent") then
            remote.OnClientEvent:Connect(function()
                if not alive() or not state.autoLeave then return end
                if not active then markFinished("game_finished") end
            end)
            note("game_finished listener attached")
        else
            warn("[SatisHub] Auto Leave: game_finished event missing, using results UI")
        end
    end)

    local function sendRemote()
        if not alive() or teleporting or not active or not state.autoLeave then return end
        if remoteAttempts >= MAX_REMOTE_REQUESTS or remotePending then return end
        if os.clock() < nextRemoteLookupAt then return end
        local eps = ReplicatedStorage:FindFirstChild("endpoints")
        local cts = eps and eps:FindFirstChild("client_to_server")
        local remote = cts and cts:FindFirstChild("teleport_back_to_lobby")
        if not (remote and remote:IsA("RemoteFunction")) then
            nextRemoteLookupAt = os.clock() + 5 -- no console spam if created late
            warn("[SatisHub] Auto Leave: teleport_back_to_lobby RemoteFunction not found")
            return
        end
        remoteAttempts = remoteAttempts + 1
        remoteRequestedAt = os.clock()
        remotePendingAt = remoteRequestedAt
        remotePending = true
        pendingTimeoutLogged = false
        local thisSequence = matchSequence
        local attemptNumber = remoteAttempts
        note("sending lobby request " .. attemptNumber .. "/" .. MAX_REMOTE_REQUESTS)
        task.spawn(function()
            local ok, reply = pcall(function() return remote:InvokeServer() end)
            if not alive() or matchSequence ~= thisSequence then return end
            if remoteAttempts == attemptNumber then remotePending = false end
            if ok then
                if reply == false then remoteRejected = true end
                note("server returned " .. tostring(reply) .. " (not a teleport confirmation)")
            else
                remoteRejected = true
                warn("[SatisHub] Auto Leave: remote error " .. tostring(reply))
            end
        end)
    end

    -- Fallback: activate the *game's own* green Return to Lobby GUI button,
    -- which can perform extra UI checks before calling its server remote.
    -- Uses Roblox testing-input services ONLY if accessible; never hooks __namecall.
    local function clickLobbyButton(button)
        if not button or not button.Parent or not isVisible(button) then
            warn("[SatisHub] Auto Leave: results button not clickable/visible")
            return false
        end
        local pos = button.AbsolutePosition + button.AbsoluteSize * 0.5
        if button.AbsoluteSize.X < 10 or button.AbsoluteSize.Y < 10 then return false end

        -- Preferred API on clients that expose VirtualInput (often unavailable in executors).
        local canCreate, virtualInput = pcall(function()
            return UserInputService:CreateVirtualInput()
        end)
        if canCreate and virtualInput then
            local ok = pcall(function()
                virtualInput:SendMousePosition(pos)
                virtualInput:SendMouseButton(pos, Enum.UserInputType.MouseButton1, true, 0)
                task.wait(0.08)
                virtualInput:SendMouseButton(pos, Enum.UserInputType.MouseButton1, false, 0)
            end)
            if ok then return true end
        end

        local okManager, vim = pcall(function()
            return game:GetService("VirtualInputManager")
        end)
        if okManager and vim then
            local x, y = math.floor(pos.X), math.floor(pos.Y)
            local downOk = pcall(function()
                vim:SendMouseButtonEvent(x, y, 0, true, game, 0)
            end)
            if downOk then
                task.wait(0.08)
                pcall(function() vim:SendMouseButtonEvent(x, y, 0, false, game, 0) end)
                return true
            end
        end
        warn("[SatisHub] Auto Leave: virtual GUI click unavailable in this executor")
        return false
    end

    task.spawn(function()
        local visibleTicks = 0
        local lastToggle = state.autoLeave
        note("monitor started; Auto Leave=" .. tostring(lastToggle))
        while alive() do
            if not teleporting then
                local now = os.clock()
                -- Full PlayerGui descendant scans are expensive in the lobby.
                -- Only inspect results if the user actually enabled Auto Leave,
                -- or a result-handling sequence is already active.
                local shown, lobbyButton = false, nil
                if state.autoLeave or active then
                    shown, lobbyButton = inspectResults()
                end
                visibleTicks = shown and visibleTicks + 1 or 0

                if state.autoLeave ~= lastToggle then
                    lastToggle = state.autoLeave
                    if not lastToggle then armNextMatch("toggle off") end
                end

                if shown then
                    resultsWereVisible = true
                    resultsGoneAt = nil
                elseif active then
                    resultsGoneAt = resultsGoneAt or now
                end

                if state.autoLeave and not active and visibleTicks >= 2 then
                    markFinished("results GUI")
                end

                if state.autoLeave and active then
                    local elapsed = now - endedAt
                    if remotePending and now - remotePendingAt >= 12 and not pendingTimeoutLogged then
                        pendingTimeoutLogged = true
                        remotePending = false -- a hung InvokeServer must not block the fallback forever
                        warn("[SatisHub] Auto Leave: remote did not answer within 12s")
                    end

                    if remoteAttempts == 0 and elapsed >= FIRST_DELAY then
                        sendRemote()
                    end

                    if shown and guiAttempts == 0
                        and (elapsed >= GUI_FALLBACK_DELAY or (remoteRejected and elapsed >= 5))
                        and not teleporting then
                        guiAttempts = 1 -- never click more than once per end screen
                        if clickLobbyButton(lobbyButton) then
                            note("tried the game's Return to Lobby button")
                        end
                    end

                    if shown and remoteAttempts == 1 and not remotePending
                        and elapsed >= REMOTE_RETRY_DELAY then
                        warn("[SatisHub] Auto Leave: game still on results; final remote retry")
                        sendRemote()
                    end

                    if elapsed >= 42 and not teleporting and shown and not finalWarningLogged then
                        finalWarningLogged = true
                        warn("[SatisHub] Auto Leave: server has not teleported this player; manual Return to Lobby may be required")
                    end

                    -- Same-server replay/new-match case: re-arm only after results
                    -- disappear for several seconds, not after a brief GUI flicker.
                    if resultsWereVisible and not shown and resultsGoneAt
                        and now - resultsGoneAt >= 9 then
                        armNextMatch("result screen closed")
                        visibleTicks = 0
                    end
                end
            end
            task.wait((state.autoLeave or active) and 2 or 5) -- no background GUI scanning when disabled
        end
    end)
end
startAutoLeave()

-- Unit automation lives in a separate function to keep the main Luau chunk below the 200-local-register limit.
local function startUnitAutomation()
-- ===== Unit helpers (placement / upgrade) =====
local function getUnitsFolder()
	return workspace:FindFirstChild("_UNITS")
end

-- true = mine, false = someone else's, nil = cannot tell
local function unitOwnedByMe(unit)
	local me = Players.LocalPlayer
	local stats = unit:FindFirstChild("_stats")
	local owner = stats and stats:FindFirstChild("player")
	if owner then
		if owner:IsA("ObjectValue") then
			return owner.Value == me
		elseif owner:IsA("StringValue") then
			return owner.Value == me.Name or owner.Value == tostring(me.UserId)
		end
	end
	for _, key in ipairs({ "Owner", "owner", "Player", "player", "OwnerId", "UserId" }) do
		local v = unit:GetAttribute(key)
		if v ~= nil then
			return v == me or v == me.Name or v == me.UserId or tostring(v) == tostring(me.UserId)
		end
	end
	return nil
end

local function myUnits()
	local list = {}
	local folder = getUnitsFolder()
	if folder then
		for _, u in ipairs(folder:GetChildren()) do
			if unitOwnedByMe(u) ~= false then
				list[#list + 1] = u
			end
		end
	end
	return list
end

-- Auto Upgrade V3.2: rotate units and give each unit its own cooldown.
-- One request at a time; one rejection no longer pauses every other unit.
local UPGRADE_INTERVALO = 3.0
local UPGRADE_REJECT_COOLDOWN = 18
local upgradeIndex = 0
local upgradeNextAt = 0
local upgradeWasOn = false
local upgradeRetryAt = {}

task.spawn(function()
    while alive() do
        if state.autoUpgrade and not matchEnding then
            if not upgradeWasOn then
                upgradeNextAt = 0
                upgradeIndex = 0
                upgradeRetryAt = {}
            end
            if os.clock() >= upgradeNextAt then
                local units = myUnits()
                local chosen
                -- Skip units on cooldown, instead of blocking the whole loop.
                for _ = 1, #units do
                    upgradeIndex = (upgradeIndex % #units) + 1
                    local candidate = units[upgradeIndex]
                    if candidate and candidate.Parent and (upgradeRetryAt[candidate] or 0) <= os.clock() then
                        chosen = candidate
                        break
                    end
                end
                if chosen then
                    local ok, result = invokeRet("upgrade_unit_ingame", chosen)
                    if not ok or result == false then
                        upgradeRetryAt[chosen] = os.clock() + UPGRADE_REJECT_COOLDOWN
                        upgradeNextAt = os.clock() + 4
                    else
                        -- A nil response does not prove success: leave a moderate delay.
                        upgradeNextAt = os.clock() + UPGRADE_INTERVALO
                    end
                else
                    upgradeNextAt = os.clock() + 3
                end
            end
        else
            upgradeNextAt = 0
        end
        upgradeWasOn = state.autoUpgrade
        task.wait(0.4)
    end
end)

-- ===== Smart random placement =====
-- Learns what kind of floor the spots you used are on, then picks random spots only on that floor,
-- away from other units and from spots that failed. When a spot fails it moves on to another one.
local PLACE_INTERVALO = 0.7
local MIN_SPACING = 3.5 -- minimum distance (studs) from other units
local BAD_SPOT_RADIUS = 3 -- area blocked around a spot where placing failed
local BAD_SPOT_TTL = 120 -- seconds a failed spot stays blocked
local ATTEMPTS_PER_CYCLE = 2 -- different spots tried per cycle when one fails
local NO_MONEY_AFTER = 5 -- this many failures in a row = probably no money / unit limit

local badSpots = {} -- confirmed bad spots { pos, t }
local pendingBad = {} -- failures not confirmed yet (could just be no money)
local goodSpots = {} -- positions where a unit was placed successfully
local idFails = {} -- consecutive failures per unit ID
local failStreak = 0
local placedCount = 0
local placeLastError = ""
local lastPlaceNotice = 0
local function placeNotice(message)
    placeLastError = tostring(message)
    if os.clock() - lastPlaceNotice > 4 then
        warn("[SatisHub Auto Place] " .. placeLastError)
        lastPlaceNotice = os.clock()
    end
end

local function flatDist(a, b)
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

-- Returns a point at the bottom of a unit model (the ground under it).
-- Using the bounding box instead of the pivot also works for tall units.
local function unitGroundPosition(unit)
	local ok, cf, size = pcall(function()
		return unit:GetBoundingBox()
	end)
	if ok and cf and size then
		return Vector3.new(cf.Position.X, cf.Position.Y - size.Y / 2, cf.Position.Z)
	end
	local ok2, pivot = pcall(function()
		return unit:GetPivot()
	end)
	if ok2 and pivot then
		return pivot.Position
	end
	return nil
end

-- The unit's origin / pivot, which is what spawn_unit expects as CFrame.Position.
local function unitPivotPosition(unit)
	local ok, pivot = pcall(function()
		return unit:GetPivot()
	end)
	if ok and pivot then
		return pivot.Position
	end
	return unitGroundPosition(unit)
end

local function farFrom(list, pos, dist)
	for _, p in ipairs(list) do
		if flatDist(p, pos) < dist then
			return false
		end
	end
	return true
end

local function isBad(pos)
	local now = os.clock()
	for i = #badSpots, 1, -1 do
		local b = badSpots[i]
		if now - b.t > BAD_SPOT_TTL then
			table.remove(badSpots, i)
		elseif flatDist(b.pos, pos) < BAD_SPOT_RADIUS then
			return true
		end
	end
	for _, b in ipairs(pendingBad) do
		if flatDist(b.pos, pos) < BAD_SPOT_RADIUS then
			return true
		end
	end
	return false
end

-- If the script has not learned a valid placement area yet, look for likely
-- placement pads / plots / bases in the map and use them as search centers.
local autoCenterCache = { time = 0, list = {} }

local function findAutoCenters()
	local now = os.clock()
	if now - autoCenterCache.time < 8 then
		return autoCenterCache.list
	end
	autoCenterCache.time = now
	local list = {}
	local keywords = { "place", "placement", "pad", "plot", "base", "tower", "unit", "zone", "platform", "spawn" }
	local function relevant(name)
		local n = name:lower()
		for _, k in ipairs(keywords) do
			if n:find(k, 1, true) then
				return true
			end
		end
		return false
	end
	local function add(pos)
		for _, p in ipairs(list) do
			if flatDist(p, pos) < 4 then
				return
			end
		end
		list[#list + 1] = pos
	end
	local function addInstance(inst)
		if inst:IsA("BasePart") and relevant(inst.Name) then
			-- Use the top surface of pads / baseplates, not their center.
			add(inst.Position + Vector3.new(0, inst.Size.Y / 2, 0))
		elseif inst:IsA("Model") and relevant(inst.Name) then
			local ok, cf, size = pcall(function()
				return inst:GetBoundingBox()
			end)
			if ok and cf and size then
				add(Vector3.new(cf.Position.X, cf.Position.Y - size.Y / 2, cf.Position.Z))
			end
		end
	end
	-- Check the top level first, so a baseplate / plot is found even in a big map.
	for _, inst in ipairs(workspace:GetChildren()) do
		addInstance(inst)
	end
	local stack = { workspace }
	local visited = 0
	while #stack > 0 and visited < 3000 do
		local inst = table.remove(stack)
		visited = visited + 1
		addInstance(inst)
		for _, child in ipairs(inst:GetChildren()) do
			if not child:IsA("Terrain") and not child:IsA("Player") then
				stack[#stack + 1] = child
			end
		end
	end
	autoCenterCache.list = list
	return list
end

-- Finds the local player's own units / plot / base, so auto place does not
-- try to use another player's plot when the game has per-player plots.
local playerCenterCache = { time = 0, list = {} }

local function findPlayerCenters()
	local list = {}
	local function add(pos)
		for _, p in ipairs(list) do
			if flatDist(p, pos) < 4 then
				return
			end
		end
		list[#list + 1] = pos
	end
	local me = Players.LocalPlayer
	local folder = getUnitsFolder()
	if folder then
		for _, u in ipairs(folder:GetChildren()) do
			if unitOwnedByMe(u) == true then
				local p = unitPivotPosition(u)
				if p then
					add(p)
				end
			end
		end
	end
	local char = me.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if root then
		add(root.Position)
	end

	local now = os.clock()
	if now - playerCenterCache.time < 8 then
		for _, p in ipairs(playerCenterCache.list) do
			add(p)
		end
		return list
	end
	playerCenterCache.time = now

	local found = {}
	local function addFound(pos)
		for _, p in ipairs(found) do
			if flatDist(p, pos) < 4 then
				return
			end
		end
		found[#found + 1] = pos
	end
	local charSet = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr.Character then
			charSet[plr.Character] = true
		end
	end
	local myName = me.Name:lower()
	local myId = tostring(me.UserId)
	local function nameHasToken(name, token)
		if token == "" then
			return false
		end
		local start = 1
		while true do
			local s, e = name:find(token, start, true)
			if not s then
				return false
			end
			local before = s > 1 and name:sub(s - 1, s - 1) or ""
			local after = e < #name and name:sub(e + 1, e + 1) or ""
			if (before == "" or not before:match("[%w]")) and (after == "" or not after:match("[%w]")) then
				return true
			end
			start = e + 1
		end
	end
	local queue = {}
	for _, child in ipairs(workspace:GetChildren()) do
		queue[#queue + 1] = child
	end
	local index = 1
	local visited = 0
	while index <= #queue and visited < 1500 do
		local inst = queue[index]
		index = index + 1
		visited = visited + 1
		if inst ~= char and inst ~= folder and not charSet[inst] and not inst:IsA("Player") and not inst:IsA("Terrain") then
			local owned = false
			local name = inst.Name:lower()
			local relevantName = name:find("plot", 1, true) or name:find("base", 1, true) or name:find("unit", 1, true) or name:find("tower", 1, true) or name:find("place", 1, true) or name:find("spawn", 1, true) or name:find("zone", 1, true)
			if name == myName or nameHasToken(name, myId) or (relevantName and nameHasToken(name, myName)) then
				owned = true
			end
			if not owned then
				for _, key in ipairs({ "Owner", "owner", "Player", "player", "OwnerId", "UserId" }) do
					local v = inst:GetAttribute(key)
					if v ~= nil and (v == me or v == me.Name or v == me.UserId or tostring(v) == myId) then
						owned = true
						break
					end
				end
			end
			if not owned then
				for _, child in ipairs(inst:GetChildren()) do
					if child:IsA("ObjectValue") and child.Value == me then
						owned = true
						break
					end
				end
			end
			if owned then
				if inst:IsA("BasePart") then
					addFound(inst.Position + Vector3.new(0, inst.Size.Y / 2, 0))
				elseif inst:IsA("Model") then
					local ok, cf, size = pcall(function()
						return inst:GetBoundingBox()
					end)
					if ok and cf and size then
						addFound(Vector3.new(cf.Position.X, cf.Position.Y - size.Y / 2, cf.Position.Z))
					end
				else
					-- A folder named after the player: keep looking inside it.
					for _, child in ipairs(inst:GetChildren()) do
						if not child:IsA("Player") and not child:IsA("Terrain") then
							queue[#queue + 1] = child
						end
					end
				end
			else
				for _, child in ipairs(inst:GetChildren()) do
					if not child:IsA("Player") and not child:IsA("Terrain") then
						queue[#queue + 1] = child
					end
				end
			end
		end
	end
	playerCenterCache.list = found
	for _, p in ipairs(found) do
		add(p)
	end
	return list
end

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

local function prepareRay()
	local ignore = {}
	local folder = getUnitsFolder()
	if folder then
		ignore[#ignore + 1] = folder
	end
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr.Character then
			ignore[#ignore + 1] = plr.Character
		end
	end
	rayParams.FilterDescendantsInstances = ignore
end

local function rayDown(pos, up, len)
	return workspace:Raycast(pos + Vector3.new(0, up, 0), Vector3.new(0, -len, 0), rayParams)
end

-- Learns what kind of floor the valid spots (the ones you used + the ones that worked) are on
local function buildGroundFilter()
	local f = { parts = {}, parents = {}, names = {}, mats = {} }
	local any = false
	local function learnFrom(p)
		local hit = rayDown(p, 35, 100)
		if hit and hit.Instance then
			any = true
			local inst = hit.Instance
			if inst:IsA("Terrain") then
				f.mats[hit.Material] = true
			else
				f.parts[inst] = true
				f.names[inst.Name] = true
				if inst.Parent and inst.Parent ~= workspace then
					f.parents[inst.Parent] = true
				end
			end
		end
	end
	for _, p in ipairs(learned.positions) do
		learnFrom(p)
	end
	for _, p in ipairs(goodSpots) do
		learnFrom(p)
	end
	-- Before the script has a learned spot, learn from the player's own area
	-- and from units already on the map (they are standing on valid ground).
	if #learned.positions == 0 and #goodSpots == 0 then
		local okPC, pcList = pcall(findPlayerCenters)
		if okPC and type(pcList) == "table" then
			for _, p in ipairs(pcList) do
				learnFrom(p)
			end
		end
		local folder = getUnitsFolder()
		if folder then
			local n = 0
			for _, u in ipairs(folder:GetChildren()) do
				n = n + 1
				if n > 30 then
					break
				end
				local p = unitGroundPosition(u)
				if p then
					learnFrom(p)
				end
			end
		end
	end
	return any and f or nil
end

local function groundOk(hit, filter)
	if not hit or not hit.Instance then
		return false
	end
	if hit.Normal.Y < 0.85 then -- too steep
		return false
	end
	if not filter then
		return true
	end
	local inst = hit.Instance
	if inst:IsA("Terrain") then
		return filter.mats[hit.Material] == true
	end
	return filter.parts[inst] == true or (filter.parents[inst.Parent] == true and filter.names[inst.Name] == true)
end

local function pickSpot()
    -- Search from actual successful placements first, then owned units, then
    -- map/other-unit anchors. A tiny UI radius cannot trap placement forever.
    local centers = {}
    local function addCenter(p)
        if typeof(p) ~= "Vector3" then return end
        for _, previous in ipairs(centers) do
            if flatDist(previous, p) < 2.5 then return end
        end
        if #centers < 65 then centers[#centers + 1] = p end
    end
    for _, p in ipairs(goodSpots) do addCenter(p) end
    for _, p in ipairs(learned.positions) do addCenter(p) end

    local folder = getUnitsFolder()
    if folder then
        for _, unit in ipairs(folder:GetChildren()) do
            if unitOwnedByMe(unit) == true then
                addCenter(unitGroundPosition(unit) or unitPivotPosition(unit))
            end
        end
    end
    local okPC, pcList = pcall(findPlayerCenters)
    if okPC and type(pcList) == "table" then
        for _, p in ipairs(pcList) do addCenter(p) end
    end

    -- Other units provide known navigable surfaces. They're fallback anchors,
    -- not evidence that the local player is allowed to place on that plot.
    if #centers < 3 or failStreak >= 2 then
        if folder then
            local n = 0
            for _, unit in ipairs(folder:GetChildren()) do
                n = n + 1
                if n > 45 then break end
                addCenter(unitGroundPosition(unit) or unitPivotPosition(unit))
            end
        end
        local okAuto, autoList = pcall(findAutoCenters)
        if okAuto and type(autoList) == "table" then
            for _, p in ipairs(autoList) do addCenter(p) end
        end
    end
    local char = Players.LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if root then addCenter(root.Position) end
    if #centers == 0 then return nil end

    prepareRay()
    local occupied = {}
    if folder then
        for _, unit in ipairs(folder:GetChildren()) do
            local p = unitGroundPosition(unit)
            if p then occupied[#occupied + 1] = p end
        end
    end
    local radiusSetting = math.clamp(tonumber(state.placeRadius) or 15, 1, 65)
    local radius = math.min(75, math.max(15, radiusSetting) + math.min(failStreak, 7) * 6)
    -- First sample useful nearby spots; progressively cover a larger region.
    for attempt = 1, 64 do
        local center = centers[math.random(1, #centers)]
        local angle = (attempt * 2.39996323) + math.random() * 0.25
        local ring = math.sqrt((attempt % 23 + 1) / 23)
        local dist = math.max(3.5, ring * radius)
        local flat = Vector3.new(center.X + math.cos(angle) * dist, center.Y, center.Z + math.sin(angle) * dist)
        local hit = rayDown(flat, 170, 480)
        if hit and hit.Instance and hit.Normal.Y >= 0.72 then
            local pos = hit.Position
            -- Learned placement positions preserve the CFrame height convention.
            local offset = 0
            if #goodSpots > 0 then
                local nearest = goodSpots[1]
                local nearestDist = flatDist(nearest, pos)
                for _, known in ipairs(goodSpots) do
                    local d = flatDist(known, pos)
                    if d < nearestDist then nearest, nearestDist = known, d end
                end
                if nearestDist < 18 then
                    local knownHit = rayDown(nearest, 170, 480)
                    if knownHit then offset = math.clamp(nearest.Y - knownHit.Position.Y, -4, 8) end
                end
            end
            pos = Vector3.new(pos.X, pos.Y + offset, pos.Z)
            if farFrom(occupied, pos, MIN_SPACING) and not isBad(pos) then
                return pos
            end
        end
    end
    return nil
end

-- Cycle through the available IDs rather than randomly picking the same one.
-- A rejected ID is cooled down briefly, while other IDs still get a turn.
local nextUnitIndex = 0
local idRetryAfter = {}
-- Unit limits vary by character. Learn the limit from the game's own notification.
-- Once an ID reaches its limit, skip it for this match instead of retrying forever.
local unitCaps = {}
local unitAtCap = {}
local activePlaceId = nil
local activePlaceAt = 0
local activePlacePosition = nil
local playerGuiForCaps = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
local function observePlaceNotice(text)
    if type(text) ~= "string" then return end
    local max = tonumber(text:lower():match("cannot place more than%s+(%d+)%s+of this unit"))
    if text:lower():find("cannot place unit here", 1, true)
        and activePlacePosition and os.clock() - activePlaceAt < 4 then
        badSpots[#badSpots + 1] = {pos = activePlacePosition, t = os.clock()}
        if #badSpots > 250 then table.remove(badSpots, 1) end
        placeNotice("Invalid ground; trying another position")
    end
    if max and activePlaceId and os.clock() - activePlaceAt < 4 then
        unitCaps[activePlaceId] = max
        unitAtCap[activePlaceId] = true
        idRetryAfter[activePlaceId] = math.huge
        placeNotice(("Unit limit reached (%d). Skipping this unit for the match."):format(max))
    end
end
-- Event-based notification reader: does not disable any game connections.
-- Covers new labels and text updates on labels reused by the game's UI.
local seenNoticeLabels = setmetatable({}, {__mode = "k"})
local function observeNoticeLabel(obj)
    if not (obj:IsA("TextLabel") or obj:IsA("TextButton")) or seenNoticeLabels[obj] then return end
    seenNoticeLabels[obj] = true
    observePlaceNotice(obj.Text)
    obj:GetPropertyChangedSignal("Text"):Connect(function()
        if alive() then observePlaceNotice(obj.Text) end
    end)
end
if playerGuiForCaps then
    for _, obj in ipairs(playerGuiForCaps:GetDescendants()) do
        observeNoticeLabel(obj)
    end
    playerGuiForCaps.DescendantAdded:Connect(function(obj)
        if alive() then observeNoticeLabel(obj) end
    end)
end
local function pickId(ids)
    if #ids == 0 then return nil end
    for _ = 1, #ids do
        nextUnitIndex = (nextUnitIndex % #ids) + 1
        local id = ids[nextUnitIndex]
        if not unitAtCap[id] and (idRetryAfter[id] or 0) <= os.clock() then
            return id
        end
    end
    return nil
end

-- Places one unit and checks if it really appeared (your unit count goes up)
-- Returns success, reason. Do not treat a nil server response as confirmed placement.
local function tryPlace(id, pos)
    if unitAtCap[id] then return false, "Unit placement limit reached" end
    local before = #myUnits()
    activePlaceId = id
    activePlaceAt = os.clock()
    activePlacePosition = pos
    env.SatisHubAutoPlacing = true
    local ok, res = invokeRet("spawn_unit", id, CFrame.new(pos))
    env.SatisHubAutoPlacing = nil
    -- Let client notifications arrive without spamming additional requests.
    task.wait(0.12)
    if unitAtCap[id] then return false, "Unit placement limit reached" end
    if not ok then
        return false, "Remote failed or unavailable: " .. tostring(res)
    end
    if res == false then
        return false, "Server rejected placement"
    end
    if getUnitsFolder() then
        for _ = 1, 9 do
            if not (alive() and state.randomPlace) then
                return false, "Placement cancelled"
            end
            task.wait(0.13)
            if unitAtCap[id] then return false, "Unit placement limit reached" end
            if #myUnits() > before then
                addUnitId(id, true, true)
                return true
            end
        end
        return false, "No new unit detected (server reply: " .. tostring(res) .. ")"
    end
    -- Without the units folder there is no trustworthy way to verify success.
    return false, "_UNITS folder not found; cannot confirm placement"
end

local function collectUnitIds()
    local list, seen = {}, {}
    local function add(id)
        if type(id) ~= "string" or not id:match(UUID_PATTERN) or seen[id] then return end
        seen[id] = true
        list[#list + 1] = id
    end
    -- Explicit unit IDs take priority; do not mix unrelated IDs from the world.
    for token in tostring(state.unitIds or ""):gmatch("[^,;%s]+") do
        local id = token
        if id:sub(1, 1) ~= "{" then id = "{" .. id .. "}" end
        if id:match(UUID_PATTERN) then
            add(id)
            learned.manual[id] = true
            learned.likely[id] = true
        end
    end
    if #list > 0 then return list end
    -- If no manual ID was set, only use IDs gathered from the player's own UI / inventory.
    for id in pairs(learned.likely) do add(id) end
    for id in pairs(learned.confirmed) do add(id) end
    table.sort(list)
    return list
end

task.spawn(function()
	local wasOn = false
    while alive() do
        if not state.randomPlace then
            if wasOn then
                placeStatus.Text = "Auto Place: OFF"
                wasOn = false
            end
            task.wait(3)
        else
        local ids = collectUnitIds()
        if state.randomPlace and not matchEnding and os.clock() - lastScan > 15 then
			-- Scan while we still have no confirmed unit ID, or while we have no IDs at all.
			-- This catches the inventory once it loads / after the shop is opened.
			if #ids == 0 or next(learned.confirmed) == nil then
				task.spawn(scanUnitIds, false)
			end
		end
		if #ids == 0 then
			placeStatus.Text = "No unit IDs found automatically"
		else
			placeStatus.Text = ("IDs: %d | Spots: %d | Placed: %d | %s"):format(#ids, #learned.positions + #goodSpots, placedCount, placeLastError:sub(1, 35))
		end

		-- fresh start every time the option is turned on
		if state.randomPlace and not wasOn then
			badSpots = {}
			pendingBad = {}
			idFails = {}
            idRetryAfter = {}
            -- Keep learned unit limits when toggling Auto Place in the same match.
            nextUnitIndex = 0
			failStreak = 0
		end

		wasOn = state.randomPlace

		if state.randomPlace and not matchEnding and #ids > 0 then
			for _ = 1, ATTEMPTS_PER_CYCLE do
				if not (alive() and state.randomPlace) then
					break
				end
				local pos = pickSpot()
				if not pos then
                    placeNotice("No free ground found nearby; expanding search. If this persists, place one manually.")
					failStreak = failStreak + 1
					break
				end
				local id = pickId(ids)
                if not id then
                    placeNotice("All unit IDs temporarily on cooldown (money, cap, or invalid IDs)")
                    break
                end
                local placed, reason = tryPlace(id, pos)
				if placed then
					failStreak = 0
                    placeLastError = "OK"
					idFails[id] = 0
                    idRetryAfter[id] = nil
					placedCount = placedCount + 1
					goodSpots[#goodSpots + 1] = pos
					if #goodSpots > 30 then
						table.remove(goodSpots, 1)
					end
					-- it worked, so the spots that failed just before really were bad
					for _, b in ipairs(pendingBad) do
						badSpots[#badSpots + 1] = b
					end
					pendingBad = {}
					if #badSpots > 300 then
						table.remove(badSpots, 1)
					end
					break
				else
                    placeNotice(reason or "Placement not confirmed")
                    if reason and (reason:find("Remote failed", 1, true) or reason:find("_UNITS folder", 1, true)) then
                        break
                    end
					-- this spot did not work: move on to another one right away
					failStreak = failStreak + 1
					idFails[id] = (idFails[id] or 0) + 1
                    -- Avoid retrying one failing unit endlessly. Do not permanently ban it.
                    if not unitAtCap[id] then
                        idRetryAfter[id] = os.clock() + math.min(12, 2 * idFails[id])
                    end
					pendingBad[#pendingBad + 1] = { pos = pos, t = os.clock() }
					if failStreak >= NO_MONEY_AFTER then
						-- many fails in a row: probably no money / unit limit, not the spots
						pendingBad = {}
                        placeNotice("Multiple failed placements: check money, unit cap, and available ground")
						break
					end
				end
			end
		end
		-- when it keeps failing (probably no money) slow down
        task.wait(PLACE_INTERVALO * ((failStreak >= NO_MONEY_AFTER) and 5 or 1))
        end -- Auto Place enabled
    end
end)

end
task.spawn(startUnitAutomation)

-- Auto Join Event: restored the previously working direct matchmaking logic.
-- Do not infer match state by scanning unrelated UI text: lobby labels can
-- otherwise be mistaken for match/results and silently block matchmaking.
task.spawn(function()
    local requested = false
    local busy = false
    local retryAt = 0
    local lastInfo = 0
    local attempts = 0
    local wasEnabled = false

    print("[SatisHub] Auto Join Event: direct monitor started")
    while alive() do
        local enabled = state.autoJoinEvent and not state.autoDayStage and not state.autoNightStage and not
            (state.autoJoinDailyChallenge and dailyChallenge.canJoin())

        if not enabled then
            requested = false
            busy = false
            retryAt = 0
            attempts = 0
        elseif not wasEnabled then
            requested = false
            retryAt = 0
            attempts = 0
        end
        wasEnabled = enabled

        if enabled and not matchEnding and not requested and not busy
            and os.clock() >= retryAt and attempts < 3 then
            requested = true
            busy = true
            attempts = attempts + 1
            local thisAttempt = attempts
            print("[SatisHub] Auto Join Event: sending matchmaking request " .. thisAttempt)

            -- Do not block the monitor if InvokeServer yields indefinitely.
            task.spawn(function()
                local ep = ReplicatedStorage:FindFirstChild("endpoints")
                local folder = ep and ep:FindFirstChild("client_to_server")
                local remote = folder and folder:FindFirstChild("request_matchmaking")
                local ok, reply = false, "request_matchmaking missing"
                if remote and remote:IsA("RemoteFunction") then
                    ok, reply = pcall(function()
                        return remote:InvokeServer("summer2_event")
                    end)
                end
                if not alive() or not state.autoJoinEvent then return end
                busy = false
                if not ok or reply == false then
                    requested = false
                    retryAt = os.clock() + 20
                    warn("[SatisHub] Auto Join Event: request failed: " .. tostring(reply))
                else
                    -- A successful InvokeServer response is not proof of a
                    -- completed teleport. Avoid repeated requests while queued.
                    print("[SatisHub] Auto Join Event: request sent; response=" .. tostring(reply))
                end
            end)
        elseif enabled and matchEnding and os.clock() - lastInfo > 15 then
            print("[SatisHub] Auto Join Event: waiting for end-of-match state to clear")
            lastInfo = os.clock()
        end
        task.wait(1)
    end
end)

-- Demon Event queue: one monitor for Day and Night (never both simultaneously).
-- Day ID comes from Cobalt. Night's default is a guess and is editable in the tab.
task.spawn(function()
    local requested, busy, attempts, retryAt = false, false, 0, 0
    local previousMode = nil
    local finishedGeneration = 0
    local handledGeneration = 0
    -- The same enabled toggle must keep working after completing a stage.
    task.spawn(function()
        local eps = ReplicatedStorage:WaitForChild("endpoints", 25)
        local s2c = eps and eps:WaitForChild("server_to_client", 25)
        local finished = s2c and s2c:WaitForChild("game_finished", 25)
        if finished and finished:IsA("RemoteEvent") then
            finished.OnClientEvent:Connect(function()
                if alive() then finishedGeneration = finishedGeneration + 1 end
            end)
        end
    end)
    local rearmAt = 0
    while alive() do
        local mode = nil
        if not (state.autoJoinDailyChallenge and dailyChallenge.canJoin()) then
            if state.autoNightStage then
                mode = tostring(state.nightMatchmakingId or "swordsmith_night")
            elseif state.autoDayStage then
                mode = "swordsmith_day"
            end
        end
        if mode ~= previousMode then
            requested, busy, attempts, retryAt = false, false, 0, 0
            previousMode = mode
            rearmAt = 0
            handledGeneration = finishedGeneration
        end
        -- Reset after an actual game-finished signal, with a short return-to-lobby grace period.
        if finishedGeneration ~= handledGeneration then
            handledGeneration = finishedGeneration
            rearmAt = os.clock() + 18
            requested, busy, attempts = false, false, 0
        end
        if rearmAt ~= 0 and os.clock() >= rearmAt then
            retryAt = 0
            rearmAt = 0
        end
        if mode and rearmAt == 0 and not matchEnding and not busy and not requested and os.clock() >= retryAt and attempts < 3 then
            requested, busy = true, true
            attempts = attempts + 1
            local requestedMode = mode
            task.spawn(function()
                local ok, reply = invokeRet("request_matchmaking", requestedMode)
                if not alive() or requestedMode ~= previousMode then return end
                busy = false
                if not ok or reply == false then
                    requested = false
                    retryAt = os.clock() + 20
                    warn("[SatisHub] Demon matchmaking failed (" .. requestedMode .. "): " .. tostring(reply))
                else
                    print("[SatisHub] Demon matchmaking requested: " .. requestedMode .. "; monitor remains enabled")
                end
            end)
        end
        task.wait(1.25)
    end
end)

-- Misc / Auto Collect Battle Pass Rewards.
-- Claim endpoint supplied by the user: claim_battlepass_rewards:InvokeServer()
-- Hard 5-minute cooldown, persisted across teleports so queued executions
-- do not accidentally trigger claims more often than requested.
task.spawn(function()
    local busy = false
    while alive() do
        if state.autoCollectBattlePass and not busy then
            local now = os.time()
            local last = tonumber(state.battlePassLastClaimAt) or 0
            -- If the saved value is corrupted or in the future, safely reset it.
            if last > now then
                last = now
                state.battlePassLastClaimAt = last
                saveSettings()
            end
            if now - last >= 300 then
                busy = true
                -- Record BEFORE starting a possibly-yielding server call.
                state.battlePassLastClaimAt = now
                saveSettings()
                task.spawn(function()
                    local ok, response = invokeRet("claim_battlepass_rewards")
                    if not alive() then return end
                    busy = false
                    if state.autoCollectBattlePass then
                        if not ok or response == false then
                            warn("[SatisHub] Battle Pass claim failed: " .. tostring(response))
                        else
                            print("[SatisHub] Battle Pass rewards claim requested")
                        end
                    end
                end)
            end
        end
        task.wait(2)
    end
end)

-- Misc / Auto Spin Special Banner x10. Cobalt remote signature:
-- buy_from_banner:InvokeServer("EventClover", "gems10")
-- This spends in-game currency. One request at a time, max once per 30 seconds;
-- only runs after the user deliberately enables the toggle.
task.spawn(function()
    local nextRequestAt, busy, pendingSince = 0, false, 0
    local previouslyEnabled = false
    local requestSerial = 0
    while alive() do
        local enabled = state.autoSpinSpecialBanner10 == true
        if not enabled then
            nextRequestAt = 0
            previouslyEnabled = false
        else
            if not previouslyEnabled then
                nextRequestAt = os.clock() + 1
                previouslyEnabled = true
            end
            -- Guard against a hung RemoteFunction leaving the toggle permanently stuck.
            -- Do not start a parallel call immediately: allow a 90s recovery window.
            if busy and os.clock() - pendingSince >= 90 then
                warn("[SatisHub] Banner request timed out; retrying on next cooldown")
                busy = false
                requestSerial = requestSerial + 1
                nextRequestAt = math.max(nextRequestAt, os.clock() + 5)
            end
            if not busy and os.clock() >= nextRequestAt then
                busy = true
                pendingSince = os.clock()
                requestSerial = requestSerial + 1
                local thisSerial = requestSerial
                nextRequestAt = pendingSince + 30
                task.spawn(function()
                    local ok, response = invokeRet("buy_from_banner", "EventClover", "gems10")
                    if not alive() then return end
                    -- An old hung response must not clear a newer request's busy flag.
                    if thisSerial ~= requestSerial then return end
                    busy = false
                    if state.autoSpinSpecialBanner10 then
                        if not ok or response == false then
                            warn("[SatisHub] Special banner x10 rejected: " .. tostring(response) .. "; check gems and banner availability")
                        else
                            print("[SatisHub] Special banner x10 invoked; next attempt in >=30s")
                        end
                    end
                end)
            end
        end
        task.wait(2)
    end
end)

-- Daily Challenge: send exactly one matchmaking request for each activation.
-- Do not issue requests while the match is ending; Daily Challenge has priority over Event.
local function runDailyChallengeJoin()
    local requested = false
    while alive() do
        if not state.autoJoinDailyChallenge then
            requested = false
        elseif not dailyChallenge.canJoin() then
            requested = false -- Completed: block requests, then permit a fresh attempt after reset.
        elseif not requested and not matchEnding then
            requested = true
            local ok, result = invokeRet("request_matchmaking", "__DAILY_CHALLENGE")
            if not ok or result == false then
                warn("[SatisHub] Daily Challenge: matchmaking failed: " .. tostring(result))
            else
                dailyChallenge.requested()
                print("[SatisHub] Daily Challenge: matchmaking requested; waiting for server.")
            end
        end
        task.wait(1)
    end
end
task.spawn(runDailyChallengeJoin)

-- LOADING screen (shown after the notice / when the script is executed)
task.spawn(function()
	local card = Instance.new("Frame")
	card.Size = UDim2.fromOffset(300, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.BackgroundColor3 = currentTheme
	card.BorderSizePixel = 0
	card.Parent = gui
	corner(card, 14)
	addRgbStroke(card, 3)

	local cardLayout = Instance.new("UIListLayout")
	cardLayout.Padding = UDim.new(0, 8)
	cardLayout.SortOrder = Enum.SortOrder.LayoutOrder
	cardLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	cardLayout.Parent = card

	local cardPad = Instance.new("UIPadding")
	cardPad.PaddingTop = UDim.new(0, 18)
	cardPad.PaddingBottom = UDim.new(0, 18)
	cardPad.Parent = card

	if iconAsset then
		local logo = Instance.new("ImageLabel")
		logo.Size = UDim2.fromOffset(64, 64)
		logo.BackgroundTransparency = 1
		logo.Image = iconAsset
		logo.ScaleType = Enum.ScaleType.Crop
		logo.LayoutOrder = 1
		logo.Parent = card
		corner(logo, 14)
	end

	local function line(text, order, size, color, font)
		local l = Instance.new("TextLabel")
		l.Size = UDim2.new(1, -30, 0, size + 6)
		l.BackgroundTransparency = 1
		l.Text = text
		l.TextColor3 = color
		l.Font = font
		l.TextSize = size
		l.LayoutOrder = order
		l.Parent = card
		return l
	end

	line("SatisHub", 2, 20, WHITE, Enum.Font.GothamBold)
	line("Thank you for using my script!", 3, 13, Color3.fromRGB(200, 205, 220), Enum.Font.Gotham)

	local track = Instance.new("Frame")
	track.Size = UDim2.new(1, -50, 0, 8)
	track.BackgroundColor3 = Color3.fromRGB(45, 45, 58)
	track.BorderSizePixel = 0
	track.LayoutOrder = 4
	track.Parent = card
	corner(track, 4)

	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = WHITE
	fill.BorderSizePixel = 0
	fill.Parent = track

	local fillGrad = Instance.new("UIGradient")
	fillGrad.Color = ColorSequence.new(currentPalette.accent, currentPalette.accent)
	fillGrad.Parent = fill
	corner(fill, 4)

	local status = line("Loading...", 5, 11, Color3.fromRGB(150, 155, 170), Enum.Font.Gotham)

	local steps = {
		{ 0.35, "Loading modules..." },
		{ 0.7, "Preparing menu..." },
		{ 1, "Ready!" },
	}
	for _, st in ipairs(steps) do
		status.Text = st[2]
		TweenService:Create(
			fill,
			TweenInfo.new(0.8, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Size = UDim2.fromScale(st[1], 1) }
		):Play()
		task.wait(0.9)
	end

	card:Destroy()
	-- Start minimized after loading, except when the user must enter the key.
    if keyPage.Visible then
        frame.Visible = true
        miniIcon.Visible = false
    else
        setMinimized(true)
    end
end)
