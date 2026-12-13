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
	autoRedeemAllCodes = false,
	redeemedCodes = {},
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
local SCRIPT_BUILD = "SatisHub-V3.9.18-Theme-Outlines"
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

-- Minimized icon: user-supplied stylized S logo, round PNG.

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
        main = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABSklEQVR4nO2ZsQ4CIRBE0Vxt5/9/oJ21iVYkxhwcu+zOYG5eY3PC7DBwwJUihBBCCCGEQPN4vt7fvwwurI73ir7fNrieK7rDUtojzkgC1HFLgag0wBJgHV1UGiAG9IrpjTTChPSYtYrYK9zybBRpDWeMeoYRKVNgpgj0lAg3IGIEkSaERipjDmevC2EJyBLa+n9UEqZdRC1aWf1MJQC5YmetC24D0K+ro3a9JriEMjYsWRpMDzNGvUeEnuEpcBQx9FE2Ss+QAcwbmxlGdA8ZsBcnRuR7eDW63gKrFV/x6Bo2oDa+avEVq05TAlYvvmLRSbkUXQkZwBbAZmN0evR+Rq418ASMbE6QGy9NAWbnv1FnbLlPnwAZwBbARgawBbCRAWwBbE5vAHUjtMJd49ShY4UCKt4D1OmnwJQBq1yR0T6OCiGEEEII8b98AFnOsALpmd8jAAAAAElFTkSuQmCC",
        player = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABLElEQVR4nO2Yuw7CMAxFDerMxv9/IFtnJJi6BNrmYV8jcs6IaGzf2I4TMwAAAACAKblkGX6sz1f52/22yP2RG/wWeIlSiKvKkFld8C3/80AmQGtQKhEkqVZb7xl9QVoCG3tBZTTBcAFGUzm6FOQZcLbL6ixIKYFfAgGyHchGLsBZU1MOQWYCAUab2l/OAXu7rN59M+FlqCc4xZEoy4DWYFTzgLQEaoNSDkPTP4hMz/QvQuGGPI62SEHCFo440yOEcF9QMcx4CuG2UG3gNc57rnWGiwBHDns4Gbl+mHMR9Rpha2gSVAZ/tO5I31n63flEcX5vNryabXcGlA6ox9jSXq8gXQJk3Ntr6PHL5TaYdYnxsMujaOsH2bVfMtoLyIBsBwAAAAAAAAAAALS8AX45jGO8A/A7AAAAAElFTkSuQmCC",
        settings = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABdUlEQVR4nO2ZuQ7CMBBEHZQ6Hf//gXTUSFAhRRHkWM8RxLwujWc9sddrb2shhBBCCH/K4BC93R/P+fd1Gi1xtNbaxSV8FmKAOwA3MaB3gGVCU4LQ7jLgHYDDBJR22YClsNIEpHbZgE9nt8KETxo9dUR3AYIOSK3VnQRVK4FlNOQYZJvAXGWwOmAZEHIbMMeGw0yEjLFtTiqT5xpywT1/UWmETKiyfBVGSC5D1b2rKKxGtsA3XJXkEvoKOJLsHKbI3wO29rX6JNglVs3cPY+fqodTWw5AgDhS8yTmDsDNri1w6stHJ/SJVZKZsnMk3wJbiUtdDNENOFLcOG6ItmPQ2U+YI9kC1b+oSL5//x4AXwFbE7xO47B2GVqb/OmfxOYBov8ia2zYCmC2yphjQwxgH1/MdwJKe5yRxFgmQNrjc5gZnGFCOVjE5Ks1P9J4WHtceXYjtbu2wFvYcV1GaVPa4ypO0x7/ZWKAOwA3McAdQAghhBCCixdvcuhbY88ncgAAAABJRU5ErkJggg==",
        misc = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAAyElEQVR4nO3Yuw7CMBSD4YA6s/H+D8jGjARTV6r4pLLh/N9e1XFzU8cAAAAAAABAL5fKw4/n670qSNX9tkljuaovTBr8GHoeqYC0we+UXNMFpA5+N5tvq75QXXsrVT6KvAf8CwpwB3CjAHcAt/IpkH4sHmk/AyjAHcCNm+DKIL+IAtwB3CjAHcCtfAp8s/KWeNZp034GUIA7gNupe0DCLfFI+xlAAe4Abu0L4JfY7APpO/tsPmkJpJag5JL3gLQS0vIAAAAAQLQPyMAwJqKcF2QAAAAASUVORK5CYII=",
        about = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABSElEQVR4nO2asQ7DIAxEaZW5W///A7t1rtROkRCCJNhnm8r35mCfD4egQCmEEEIIIYSQjNy8E77en+/ZM8/H5qbLJdGVokdYm2EaXFN4i5URJkGRhbegjYAbcFb8lQIQMa4CNeBIuEQ0Ol4PmAEjsQihlrEhBvQEWixaFnnumsGl+BU/iqtdcFVCtcXX46XjJONr1B0gFdEWMTOTyA4TG2D5rZcg1QPrAM/9OzKfyADE7LcFWH4ujxAlbRN5zz5SC3QR/EemDVhp9nv5Z1+D9B2wRSZfoZvSdwANiBYQDQ2IFhANDZgdoN14oOFWWAnEgKguQOQVGRC9/x8h0QV7Bby7AJVPbMBqXbDET1GvLkDmMfkNZdkd6HzqDrA4rBhhYTbPBrUBalKfDu+kvh+wk/qGSE3aO0ItaW+J9VjtniAhhBBCCCFJ+QHdbMfzwWxorwAAAABJRU5ErkJggg==",
        demon = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABfklEQVR4nO2avY7CMBAGhxM1He//gHTUSFx1jZW/tdfeb087FSQIMiPjBBwoiqIoiqIoiiIDr/fn6/l+P55vNps/ec8IaQK00l4R0gR4Pu63dptHhDQBYE6EVAHAP0K6AHv0RkgX4Ei0J0KqAFcErRHSBNgSez7ut9E5IUWAPfmtx1vPj5APcCbfbrPIA5hevJqr8iPIjoAV8iAaYJU8CAZYKQ9iAVbLg1CACHkQCRAlDwIBIuUhOEC0PAQGUJCHoAAq8hAQQEkeFgdQk4eFARTlYVEAVXlYEEBZHiYHUJeHiQEyyMOkAFnkYUKAvX9kvZe1vXANcCapGKE7wJXl6lkrup50BWhvVDiSV49gnpiuHPxVaYWJ0TwCzg56b7/qSOj6Clgkz/ZHR+ieBHtl1CIMTYL/IYI5QDvzZ49gCrB37s8cwRTg6IB71+ijI7icBtsI1vP7yA0Oo3R/0IwLm9f78119cTR8wO02has7C0O/BiOHrhTRV3NFURRFJ78J5hsobmYnHAAAAABJRU5ErkJggg==",
        event = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABiUlEQVR4nO2Zu4rDMBBFtUvq7fL/H5gudSCpAkbYWB7dh83e0yUYzfhKGs+jtRBCCCGEf8qPw+jj+Xovf9//bhY/Wmvt12X4LEQAtwNuIsDsAn1AU4KwPSXA1wGHCCjbZQF6w0oRkLbLAqx9uxUirNmYySOmroBaBPTLtwbKBBmOqWxAPoPsk8AUGJYHsERgny5oItQ7hnCUseYSShX2eL7ee44e3dmRNSvIy9CRa6Esj2WGKvFAIYSkGKoGQ0VidWMb2MKVSfbQT8CRYOcQRd4P2LvX6v7gkLHRXeidn2l+qhqnthgwS3VTetISczvgZugKOAcXbOgvVglmysmR/ArsBS91MkQX4Ehyo+gs9dg+g855whLJFaju4mWrwa2jPPpCa8+yTgxc4aWjex2e/r+t50fXrHD61vVlmqIsR9klMkQA9i4xRaCMxxnRmyWC9X4i0uSjNntg4/FZR0ZBnwTYeFxZMSJtQ8bjjnIZZXs6CDp7BacZj1+ZCOB2wE0EcDsQQgghhODiA/tC8U0AELZ8AAAAAElFTkSuQmCC",
        halloween = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABuUlEQVR4nO2ava6EQAiF8cbazvd/QDtrE29lYsy48nOASYavXgGPIOwgUVEURVEURVEMyZQdwJ1tP86v36zLDI35D2lMC+fGvehCAKI8EdIFyHz6RERzpvMW6Br/Ij0DsikBMp0/6z86/YkqA2IHIckbPyob3J0g2pynGC6GPXs7WgyoscihBiUETADuzXMCR9r6wmzgK1hEkJ4+TMH9CszjxeXhTx3kWzAR7QvpGzoIRfVupB+VAK0nED3GtvxpupBYgB5u/pdfqQjmEsi6eZR/kQCSf28eQxH35Sfx7fJv8AoAKYKHTSKBAFzHz99t+3Fagm5dz7HH9anOAEntWeqUe63WB7QEvDoEquW1gAmQcbyN8AkTYF3m6fmkkC2yZRthH94FrqA85gMP2y5t0HM46mY5mr3SeqKNhy1A9sgrhRvv8HsBkQCamdtaKhofkmw1ZwA3QKkQ3GusAqvqmjvxaY6uJNcgJk/omaCmRNZlnjTfBqHG7pBDUUuaojLrjfBjccuXYF0di19olxaSFO52MXJHu87a9uPUHml1sRq7M/Ry9M6w6/EWQ34g8UaPn8gURVEURTEu/7bsM2leSIHpAAAAAElFTkSuQmCC",
        mini = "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",
    }
    local assets = {}
    local function getImageAsset(kind)
        if assets[kind] ~= nil then return assets[kind] or nil end
        assets[kind] = false
        local ok, result = pcall(function()
            local assetFn = getcustomasset or getsynasset
            if type(writefile) ~= "function" or type(assetFn) ~= "function" then return nil end
            local name = "satishub_v318_" .. kind .. (".png")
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
            fallback.Text = ""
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

    -- Raster outline icon; no unicode emoji, SVG, or particle effects.
    local optionKind = "misc"
    if name:find("Spin", 1, true) then optionKind = "misc"
    elseif name:find("Leave", 1, true) or name:find("Replay", 1, true) then optionKind = "main"
    elseif name:find("Event", 1, true) or name:find("Stage", 1, true) then optionKind = "event"
    elseif name:find("Player", 1, true) or name == "ESP" or name == "Noclip" then optionKind = "player"
    elseif name:find("Settings", 1, true) or name:find("Background", 1, true) then optionKind = "settings"
    end
    local rowSymbol = makeEventThumbnail(b, optionKind, UDim2.fromOffset(14, 11), 18)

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
corner(miniIcon, 28)
addRgbStroke(miniIcon, 1.5)

local miniFallback = Instance.new("TextLabel")
miniFallback.Size = UDim2.fromScale(1, 1)
miniFallback.BackgroundTransparency = 1
miniFallback.Text = ""
miniFallback.TextColor3 = WHITE
miniFallback.Font = Enum.Font.GothamBold
miniFallback.TextSize = 26
miniFallback.Parent = miniIcon

local iconAsset = getMiniPhotoAsset() -- user-provided stylized white S, circular PNG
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
	b.Size = UDim2.new(1, -14, 0, 38)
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
    makeEventThumbnail(b, key, UDim2.fromOffset(13, 9), 20)
    local label = Instance.new("TextLabel")
    label.Name = "SidebarLabel"
    local hasIcon = true
    label.Position = UDim2.fromOffset(41, 0)
    label.Size = UDim2.new(1, -46, 1, 0)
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
makeToggle(miscPage, "Auto Redeem All Codes", 3, function(v)
    state.autoRedeemAllCodes = v
end, state.autoRedeemAllCodes)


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

makeText(aboutPage, "SatisHub V3.9.18", 1, 16, WHITE, true)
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
local presetFrame
local presetItems = {}
local themeSelector
local themeDropdownOpen = false
local themesTitle = makeText(aboutPage, "Themes", 6, 13, WHITE, true)
themesTitle.TextXAlignment = Enum.TextXAlignment.Left
local themeSection = Instance.new("Frame")
themeSection.Name = "ThemeSelectorSection"
themeSection.Size = UDim2.new(1, -22, 0, 40)
themeSection.BackgroundTransparency = 1
themeSection.LayoutOrder = 7
themeSection.Parent = aboutPage
local selection = Instance.new("TextButton")
selection.Name = "SelectedTheme"
selection.Size = UDim2.new(1, 0, 0, 38)
selection.BackgroundColor3 = currentPalette.control
selection.TextColor3 = currentPalette.text
selection.Text = currentPalette.name .. "      v"
selection.Font = Enum.Font.GothamMedium
selection.TextSize = 13
selection.TextXAlignment = Enum.TextXAlignment.Center
selection.BorderSizePixel = 0
selection.Parent = themeSection
corner(selection, 8)
themeSelector = selection
presetFrame = Instance.new("Frame")
presetFrame.Name = "PresetThemeGrid"
presetFrame.Size = UDim2.new(1, -22, 0, 0)
presetFrame.BackgroundTransparency = 1
presetFrame.ClipsDescendants = true
presetFrame.LayoutOrder = 8
presetFrame.Parent = aboutPage
local presetGrid = Instance.new("UIListLayout")
presetGrid.Padding = UDim.new(0, 5)
presetGrid.SortOrder = Enum.SortOrder.LayoutOrder
presetGrid.Parent = presetFrame
local function setDropdown(open)
    themeDropdownOpen = open
    presetFrame.Size = UDim2.new(1, -22, 0, open and (#THEME_PRESETS * 39 + 6) or 0)
    selection.Text = (currentPalette.name or "GitHub") .. (open and "      ^" or "      v")
end
selection.MouseButton1Click:Connect(function() setDropdown(not themeDropdownOpen) end)
for i, preset in ipairs(THEME_PRESETS) do
    local button = Instance.new("TextButton")
    button.Name = "Theme_" .. preset.id
    button.LayoutOrder = i
    button.Size = UDim2.new(1, -2, 0, 34)
    button.BackgroundColor3 = currentPalette.control
    button.Text = preset.name
    button.TextColor3 = preset.text
    button.Font = Enum.Font.GothamMedium
    button.TextSize = 12
    button.BorderSizePixel = 0
    button.Parent = presetFrame
    corner(button, 7)
    local dot = Instance.new("Frame")
    dot.Size = UDim2.fromOffset(12, 12)
    dot.Position = UDim2.fromOffset(13, 11)
    dot.BackgroundColor3 = preset.accent
    dot.BorderSizePixel = 0
    dot.Parent = button
    corner(dot, 6)
    button.MouseButton1Click:Connect(function()
        currentPalette = preset
        state.themePreset = preset.id
        state.themeColor = ""
        setDropdown(false)
        if refreshFullTheme then refreshFullTheme() end
        saveSettings()
    end)
    presetItems[#presetItems + 1] = {button=button, id=preset.id, color=preset.accent}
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
    tabsRow.Size = UDim2.new(1, 0, 0, 394)
    tabsRow.BackgroundTransparency = 1
    tabsLayout.FillDirection = Enum.FillDirection.Vertical
    tabsLayout.Padding = UDim.new(0, 8)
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
        item.button.BackgroundColor3 = item.id == state.themePreset and p.accent:Lerp(p.panel, 0.8) or p.control
        item.button.TextColor3 = p.text
    end
    if themeSelector then
        themeSelector.BackgroundColor3 = p.control
        themeSelector.TextColor3 = p.text
        themeSelector.Text = p.name .. (themeDropdownOpen and "      ^" or "      v")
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

    -- In the lobby, never traverse every GUI descendant repeatedly.
    -- An end-of-match event arms the monitor; result screen creation can also arm it.
    local resultsUiHint = false
    playerGui.DescendantAdded:Connect(function(obj)
        if not alive() or not state.autoLeave then return end
        if obj:IsA("TextLabel") or obj:IsA("TextButton") then
            local name = tostring(obj.Name):lower()
            if name:find("result", 1, true) or name:find("lobby", 1, true) or name:find("replay", 1, true) then
                resultsUiHint = true
            end
        end
    end)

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
        resultsUiHint = false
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
        resultsUiHint = true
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
                if active or (state.autoLeave and resultsUiHint) then
                    shown, lobbyButton = inspectResults()
                    if not shown and not active then resultsUiHint = false end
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
            task.wait(active and 1 or 3) -- lobby: no full GUI scans without an end-of-match hint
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

-- Redeem known codes once each, storing progress across server changes.
-- The server decides whether codes are still valid or already used.
local redeemableCodes = {
    "HEAVENSSTADIUM", "MATCHMAKINGFIX1226", "SORRY4SHUTDOWN",
    "NIGHTMAREARENA", "SWORDSMITH", "2MILLIONFAVES",
    "CELESTIALCOMPASSU21", "SUMMERCOMEBACK", "AACOMEBACK",
}
task.spawn(function()
    local busy = false
    while alive() do
        if state.autoRedeemAllCodes and not busy then
            busy = true
            task.spawn(function()
                if type(state.redeemedCodes) ~= "table" then state.redeemedCodes = {} end
                for _, code in ipairs(redeemableCodes) do
                    if not alive() or not state.autoRedeemAllCodes then break end
                    if not state.redeemedCodes[code] then
                        local ok = invokeRet("redeem_code", code)
                        if ok then
                            state.redeemedCodes[code] = true
                            saveSettings()
                        end
                        task.wait(2) -- no request flooding
                    end
                end
                busy = false
            end)
        end
        task.wait(4)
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
-- This spends in-game currency. One request at a time, 5s success cooldown;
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
                nextRequestAt = pendingSince + 5 -- fast sequential spins, never overlapping
                task.spawn(function()
                    local ok, response = invokeRet("buy_from_banner", "EventClover", "gems10")
                    if not alive() then return end
                    -- An old hung response must not clear a newer request's busy flag.
                    if thisSerial ~= requestSerial then return end
                    busy = false
                    if state.autoSpinSpecialBanner10 then
                        if not ok or response == false then
                            nextRequestAt = math.max(nextRequestAt, os.clock() + 20)
                            warn("[SatisHub] Special banner x10 rejected: " .. tostring(response) .. "; retry in 20s (check gems/banner)")
                        else
                            nextRequestAt = math.max(nextRequestAt, os.clock() + 5)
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
