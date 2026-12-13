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
	autoSpinHalloweenBanner10 = false,
    autoEnterTower = false,
    autoClimbFloor = false,
    autoPlaceNearStar = false, -- standalone: locate goal star + red path and place nearby
    climbFloor = 2,
    climbPhase = "idle",      -- idle -> entering -> opening -> requested -> in_run -> completed
    climbFlowVersion = 0,
    climbEntryStartedAt = 0,
    climbHomePlaceId = 0,
    climbLobbyPlaceId = 0,
    climbLobbyJobId = "",
    climbCompletedPlaceId = 0,
    climbCompletedJobId = "",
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
    welcomeChangelogSeen = false, -- legacy initial changelog flag
    welcomeChristmasShown = false, -- 2026 Christmas welcome panel shown once per user
    christmasThemeInitialized = false, -- switch to seasonal theme once; honor choices afterward
	rgbEnabled = false,
	themeColor = "",
	themePreset = "Christmas",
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
if state.autoPlaceNearStar and state.randomPlace then
    state.randomPlace = false -- near-star placement has priority; no duplicate spawn loops
end

-- Welcome existing installations to the seasonal theme exactly once.
-- Subsequent theme selections (including non-Christmas ones) are persisted.
if not state.christmasThemeInitialized then
    state.christmasThemeInitialized = true
    state.themePreset = "Christmas"
    state.themeColor = ""
    saveSettings()
end

-- V3.9.35: older releases stored "requested" BEFORE entering the tower, so
-- a slow enter could leave Auto Climb stuck, resuming only Start calls with no
-- actual portal. Recover once, in the same lobby, keeping the selected floor.
do
    local FLOW_VERSION = 35
    if tonumber(state.climbFlowVersion) ~= FLOW_VERSION then
        local phase = tostring(state.climbPhase or "idle")
        local sameLobby = tonumber(state.climbLobbyPlaceId) == tonumber(game.PlaceId) and
            tostring(state.climbLobbyJobId or "") == tostring(game.JobId or "")
        if state.autoClimbFloor and sameLobby and
            (phase == "requested" or phase == "error" or
             phase == "entering" or phase == "opening") then
            state.climbPhase = "idle"
            state.climbEntryStartedAt = 0
            state.climbLobbyPlaceId = 0
            state.climbLobbyJobId = ""
            print("[SatisHub] Tower: resetting incomplete setup from previous build; selected floor kept")
        end
        state.climbFlowVersion = FLOW_VERSION
        saveSettings()
    end
end

-- Halloween arena progression survives server transitions via existing settings.
-- Advance ONLY after receiving game_finished during a requested climb, then
-- returning to the place where the user first enabled Auto Climb Floor.
-- This avoids skipping floors during failed portals, reconnects or ordinary hops.
do
    local currentPlace = tonumber(game.PlaceId) or 0
    local currentJob = tostring(game.JobId or "")
    local lobbyPlace = tonumber(state.climbLobbyPlaceId) or 0
    local homePlace = tonumber(state.climbHomePlaceId) or 0
    local phase = tostring(state.climbPhase or "idle")
    if state.autoClimbFloor and lobbyPlace > 0 then
        local fromFinishedServer =
            currentPlace ~= (tonumber(state.climbCompletedPlaceId) or 0) or
            currentJob ~= tostring(state.climbCompletedJobId or "")
        if phase == "completed" and
            (currentPlace == lobbyPlace or (homePlace > 0 and currentPlace == homePlace)) and
            fromFinishedServer then
            state.climbFloor = math.max(1, math.floor(tonumber(state.climbFloor) or 2) + 1)
            state.climbPhase = "idle"
            state.climbCompletedPlaceId = 0
            state.climbCompletedJobId = ""
            state.climbLobbyPlaceId = currentPlace
            state.climbLobbyJobId = currentJob
            state.climbEntryStartedAt = 0
            saveSettings()
            print("[SatisHub] Halloween climb: returned to lobby; next floor " .. tostring(state.climbFloor))
        elseif phase == "entering" and
            (currentPlace ~= lobbyPlace or currentJob ~= tostring(state.climbLobbyJobId or "")) then
            -- Some places move players to a separate tower lobby on Enter.
            -- Do not classify that first move as the climb match, and do not
            -- call arena_lobby_enter for a second time in the new server.
            state.climbLobbyPlaceId = currentPlace
            state.climbLobbyJobId = currentJob
            saveSettings()
            print("[SatisHub] Tower: entered a separate lobby; continuing portal setup")
        elseif phase == "opening" and
            (currentPlace ~= lobbyPlace or currentJob ~= tostring(state.climbLobbyJobId or "")) then
            state.climbPhase = "in_run"
            saveSettings()
        elseif phase == "requested" and
            (currentPlace ~= lobbyPlace or currentJob ~= tostring(state.climbLobbyJobId or "")) then
            state.climbPhase = "in_run"
            saveSettings()
            print("[SatisHub] Halloween climb: entered arena instance")
        end
    end
end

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
local SCRIPT_BUILD = "SatisHub-V3.9.35-Tower-Flow-Restored"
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
    {id="Christmas", name="Christmas", base=Color3.fromRGB(17,30,26), sidebar=Color3.fromRGB(15,48,35), panel=Color3.fromRGB(35,27,30), control=Color3.fromRGB(46,45,43), accent=Color3.fromRGB(211,56,66), muted=Color3.fromRGB(182,208,188), text=Color3.fromRGB(251,251,244)},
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
        main = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAEqUlEQVR42u2cTWgcdRiHn3cSNe3sbHY3EUSoNnoqXipWvRghYlFbe7Ct4EFSELSCih+QKnhpL6IV9CAeKtSL9WQEIQe1FYsNPYhKBA8poo3SixSz22QnsbHZeT0krR5M8p+d2exM9n0gp+x87PvM/ze/LLMBwzAMwzAMwzA6DcnridfqOoSwBwBlrBzIadO5Dkyp9tRCPV4NVf/7Uwv1+JRqj62AFlL9S2+RBp8o3LPCS370utlX6pHzeXlPXm6GP6e7aDCxyvABtkeLTNTm9TETkBKqKtVQX0UZAyoOmxQ14tNqqG+qapdFUAJmZ7Vv0eME8HCTuzh9nfJEEMhFExCTS3N6V6SMAlsT7uo3T9hf8uUHiyDXihnqcKSMpzB8gK2RcrYW6ou2AhwqZmmO9xWecr26rw7Z8c1+eMnnuQGRyyYgfsX833yPIhYbXXwc4z6RqaqaiQhyrJjXihHwVtnnwSCQi729Ui377AJeAyKH7TNVVdu6AlRVanMcAt5wvBhmRThQ9uWzFUQ+gnLCsa4qcLTs87qINDpOQBMVc8LrZv9a0TE9r1u8iNG4UdauqtqWCKrN6Z2LHt/FGP5Hl33uc8ntvs1yoeRzP8oHjvseuiJ8/+e83tsRAmqhDqtyFhhwePmCwEuVggzfLDLvvKxFFiqBHBQ4ALhst8WL+KYdVXXdIkhVb6iFvIfwtOMmFyKPx/s3y7dJV5tGjCLcFmO1PRtHeOYFNFsx08rlmRmtZLWqtjyCklTMtM4hy1VVWhg5qVbMFC+ITFXVlghoVcVMiyxV1dQjqJUVMy2yVFVTFbAeFTO1pZ+RqppKBLWrYqa5attVVRMLaHfFTIt2VdVEEZSFipn3qipNRk4mK2Yeq2psAVmvmHmrqrEiKA8VM29V1VlAnipmnqqqOA7/HYWXHfeZ6cdAmiXuYzIC75YL8kpiAbW6DqnwteN5ftEd8WSxKNNsQOLe/0R5YK2ntj0HlY86HCtS5UjZZ/dGHT5AsSjTZZ/dqhxxqqoOs1tTgCoFh4q5ry+QwyISscERkagvkMPLw60mnF3iz4LOeV1sz0u/T5OKL597XewAzrXtL2GUM6VNMkWHUtokUyhn2ifASIwJMAEmwDABnUt3Vk6kOquDeOxB6W1tkWeGiLFKUcZNwNXhh3oUGFke0Hqs+5FqqG9XCnKo4yOoOquD14a/vowsH7vD7wGe02dNG+/YmRGglDry2NaCrIYaWaqhKzDJ0veFk9TOQWCbCWguo8crgRxM1LLqegzJrgCLIBNgAgwTYAIME2ACDBNgAgwTYAIME2ACDBNgAgwTYAIME2ACDBNgAgwTYAKMFtDtoOgKusLvhJ3Vuh5LeA6rPaE8mPn9Cw+tMruFxAJUOb/KI/sDCM+07PJYeqBqW173L8qviSNI4JQFRXM0lJOJBVQK8pPi/M86jH852R/IZCo3YVWeRwhtps7UGxEvpNaC+gOZVGWvSXAbfgR7byzKz6nW0L6CnIoa3C3wlc14Rb5sROzoL4jzjJr6TuJ0Xe/whJ0q3E7E9ekUEm5CuHUp8/hd4Y90C0+L9u/xtyi/NNQt8w3DMAzDMAzDMP4B1HFgKlP3p+UAAAAASUVORK5CYII=",
        player = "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",
        settings = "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",
        misc = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAACoklEQVR42u2cPYsTURhGn3dmg2DcTciuhcoiIsTCbexsbF1BGxUs7NUf4B/wD1gJ2msh9ja7vYWChWDh4ifCKriwIYlBhGReCy3NziQbc2eu57STmTx3ztzLDUkeCQAAAAAA/jdsmpN2et5eMK3LdMJd9Rkn6sr0PjM9XTlo27O4ZJnzTiSg2/XWKNU9Sdfn8HCMJD2uuW4vLtq3aS5QhbyFBez2/JwSPZF0ZM6z9HOWaX1lyd5MclJV8hYS0Ol402t6LelYoKVya1DXmVWzH7HlTYpczWu6H3AwknSqPtCdoi+uUt7cGbDT83aaaKsEG4bRyLR6uG5fY8qbOwMWTBdKsmNLE+lidHkLzJHjexz9JNfmjLd1VyUt//WQqx1b3lwB7jo0dqFybbYW7dYsx7Pbd5Ppxpj3a8SWN1H58Ip9mN1X3kQQFAQgAAGAAAQAAhAACEAAIAABgAAEAAIQAAhAQB5WsfGWLm/ud8KWaNt97HCu7PbdZ3yLzo89ZOrHljdXQOZ6vsdjsyzTzXk9Le76GFve3CUoHeqFfv/wNDhppo3Y8uYKaDatI+luCcbzsNGwd7HltWJTyQ90Bnop6XSgwXxJhlr7c3OjyltoF2RmP9ORLkt6FWIwynSt6M2vWt7C29BGw9526zor04M5rrGPkqHWWkv2bNITq5J3ur8oDfxoKl2S66RczZnu6kzf3fUhzbRRZA2NMS8AAAAAAMQNXRGB89IVETgvXRGB89IVETgvXRGB89IVETgvXRGh8xaYI3RF/MO8dEUEzktXROC8/DY0MAhAAAIAAQgABCAAEIAAQAACAAEIAAQgABCAgDzoitgndEUEzktXROC8dEUEzktXROC8dEUEzktXROC8dEUEzktXRAnzAgAAAABA3PwCcOvQRguEWkMAAAAASUVORK5CYII=",
        about = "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",
        demon = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAFg0lEQVR42u1dz28bRRh93yhckrqKLXHkyD8RBKo4cCjlhrhxolIbOUSNUG9IgLilQNM0kQXtlVMlLrSHXpCaCDjREyf4C1CVddTYliqBHwc7YnHt9czuePcb7zwpl8TjzL73/Zhvfi0QEREREVFXSKTAD7pnvETBZQDAED+2LspxZKUEnPT4TnLGn5MeOfGzGz1gwcQL8RkEGzM/NMRb8zzBRCrzWbwAjzPJH7F7Zd73reTtSPKcb8LgvbrEvNMzvj0EvgSw4TNuOH8VSUn62BNg+3+/B/Zba7ghIlwm4knKaR9fEdhx5UuIS82GPPEmAEnpDnAXRHvGP7y/fgHXRGS4LORnPW92Y/zaasjGvI8Zn52h4OppD9+SNEtC/mEu8kdcfO4tBLlaQuieUMjyHazfygPydCZkTyhq+S7WP9cDUp3ZzJniO81VtENJzIWfd2T9v7Qa8obtx42F5RfpzOZpD9+F4AleyB9Z/xeFh6G+OhOKJxSO+Tlif6YHJH3sWZEv6EDQsfGE7gCHJEWx5beLfpUBPnVttDK1wp0osrKsGgC6gxHJFiKApBpP8OnpAtxeb8hPru1MnvmLdEgRETZX0Q7NE7zkuP+e6976Gm7maVp+clQggreYPya/eQHX89Y8LwswxEMXEnO5cYUiaCJ/5ijopMc7YpkHzgkNYXSkjfx5w9B9EFuLJqWsaQuN5M/MAePEug3BwcKtsoRpC63kZybhlAidAv5lVSdQcLU7wMEicoJm8qfWAZMikGx3B/jHORwR95pr2AJAq/ajaYtXSHoLR9rJn5kDChcsE8nVqb2nxBwC+dZ1QKrYOrDq7Cq20gQ6ti88gRcK+U6FmFVizuisS2IvkphDIt+5Ej4nkcD+y33FfnPOcNIlsedJzKGRb50DpqHItpRF5ASvU+glFohVz8dYFXs2xVpyxi0I7oZEfqUC+BbhpMc/BHg9JPKdc4B39T0mZgFeC438ygXwKQKB30MjX4UA5yLIEA9E8DSPCCRFBH+FRv7cqYiykPS4S+AmLCkYiwCS18ZTHYcg3g2N/MqTcGo4e5Sr88R9GvwN4nqI5OvwAJs16AxPAMMLO+pyQMk+r2qPUvUC2KxB5yf7EYDfALwg8CeIj7VtEFOxUcp6DTpgS1ctgO816JC2x6upA7yuQUs4pz/VJGGfIhD4KJTzCao66FWEQA6JqHRVr5tmlecDzdbhZ2eEck8wSq3fz7JiACKYZSdfuwimDuRrFsHUhXytImg5qWK9Q2I80F+a0dGKEsufT6jrXlM7T4DPvahBhSCnsJPaJLVsxZpRT/4oTn6fttJlEsFURP6h490TlzOmLTohi2AqIt/LCXynI7JKRTBBkJ+xaha6CEY7+QT25m38dRDhqTYRSvkn1ndPTBn9tNbwia9wJMTOos8nqKsDrO+eyBh6uuQEku2kjxcC3Jj4861mQ45IHo/vttjSUCeslOBjV8ogPy0CgJ3kOX+Ydn5hLNK2FhFUbE30RX4aY8KPMzxFhQgLj3FCPCqbfIecsV11TlioACSFBh9oI1+TCDquB6iAfC0imDqTnxZBhngA4JmNCD6vVTB1Jx8Yn08QPAHwqmW43Ez6+MaL+LUnv8D5BJv3A5TmASGSn7tO8dHWpwDBkq8ApvbkFzmf4OFsg6m75bcuyvG0uy8scMvHW0OkzuRPPIvtdPkzId5vNuSoshC0bDHf6T6j0VD1Q1/FWK4vGc/vty38q9MM5KSK61U6SR9fV1IHWI+bA3t3QK5wVEkd4Hi3dGjDQqc1Zi11wLKQn0uE0gXIGvsuAflOIizyjHNmHuhxd/LllSc93tH4ggYfOeGkx9t5X9a5sDqgbq8yrNvzRkRERERERERERERERERERET4x7+D0S3yfJIotwAAAABJRU5ErkJggg==",
        event = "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",
        halloween = "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAABuUlEQVR4nO2ava6EQAiF8cbazvd/QDtrE29lYsy48nOASYavXgGPIOwgUVEURVEURVEMyZQdwJ1tP86v36zLDI35D2lMC+fGvehCAKI8EdIFyHz6RERzpvMW6Br/Ij0DsikBMp0/6z86/YkqA2IHIckbPyob3J0g2pynGC6GPXs7WgyoscihBiUETADuzXMCR9r6wmzgK1hEkJ4+TMH9CszjxeXhTx3kWzAR7QvpGzoIRfVupB+VAK0nED3GtvxpupBYgB5u/pdfqQjmEsi6eZR/kQCSf28eQxH35Sfx7fJv8AoAKYKHTSKBAFzHz99t+3Fagm5dz7HH9anOAEntWeqUe63WB7QEvDoEquW1gAmQcbyN8AkTYF3m6fmkkC2yZRthH94FrqA85gMP2y5t0HM46mY5mr3SeqKNhy1A9sgrhRvv8HsBkQCamdtaKhofkmw1ZwA3QKkQ3GusAqvqmjvxaY6uJNcgJk/omaCmRNZlnjTfBqHG7pBDUUuaojLrjfBjccuXYF0di19olxaSFO52MXJHu87a9uPUHml1sRq7M/Ry9M6w6/EWQ34g8UaPn8gURVEURTEu/7bsM2leSIHpAAAAAElFTkSuQmCC",
        mini = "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",
        fps = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAHM0lEQVR42u2cbYxcZRXHf+fOTu3Oy3ZnJlQD3QD6odrE1BB51UIk0RgCgbRuqVFKrC0aAhIChQQlwUSk6Ube+VChEEIJxVoMoMaYqAmaRXzBRCJRoqm8CbTdmdudly6d3Xv84CLadJ/n7syduc/cvf9kPs3J3HnO/56355zngRQpUqRIsVQhSVlIdVrX4XEJAAHPlkfk1ym9/VJ+QyeqDdXjPjtTC+gDppq6VZQHT/hlwPmuW4I3yMr3m3qGKPcZVnex62sYWAJ8X0tBwD5g+YJCymhKQA+gqhJkeBjhw4PuQgeSgFqLWxAuS0ICMXAE+HW9EOXbScngBoqAqZauCoS9QCYloP9+PyvKXuCkJNUwA0NArcWdKJ9KWhE5EARM1fVylGuSWMU7T8ChaV0twvdJKJwm4OBBLWQ8ngJGUgJiwFCO3cAai9jhlIBe+P2GXg9stIj9AOVHKQHR5/vnCOwwyQi8ou+yDdCUgAhRr+tKCfghsMyg/UagrK9UZDqNAdEWW96ssAc4xfj2K1dXivKXNAhHXWw1uV3hs0aS4N5SQR5Ls6CIUW3qxcDNFrEXynm2p2lo1G/+UT0N5VEMLVKFg+rxBRE5lhIQIQ6oLtc59gNlg1gAXFHJyRtpIRYxRps8AJyBOee8tVKQn6eVcNT5flO3KWyxiP2klDPXBCkBnfj9hq4V5R6L2KtDAVeKSJASECF8X0uqPAUMG8RmPGHDyIhMkWD0nYCwEw0qXDOalz+ScPSdAL/FN0NMNOyp5GU3SwB9JcCv64Wq3GYR+/NMnq+xRNA3AkJONPjeLOtPFmmlBETr98NMNKh4bBkdlX+whDDUl5SzxfdCTDTsKOUk2uaKsK5a1109WZRwJIpzCD0fT6/WdRPCE0YLgV+W83xOROY6+P1dCFfF+BJPlAtyk5MuaKqua/AWmN1/H28uU77YifIdwfbqtK5zjoBDh7Qown6UgkGsrQEbi0U5OOCRtONzCD2LAZlhHgI+avF/28sjMtmlL/bTLOj4oNvQ6wgx0VAqyD1dPyzgx7FrsYv/EDkBU9N6nsKEReyvc0fZGsXz5rOQibh0L8pD3WRCkWZB9bqubAsvYmqqCw0NOLtSlJcjzbbeO6aqrIgqhQU+ZlHe7/08558uMhM7Aarq+U1+ZmuqC2x2valea+hahUkgZzJ2yfDJ0rD804kYkJSJhiNHtDy/VW5S/qwo490qPzICkjLRoKreXIbHrVvlcFOpKL9yIgtK0kRDrcl3gc9bxPZWCnJXdDsaXeB11eF8k0ngE5Y35g+ivOjSHswJqvYNIuyz6OSlY3nO/ZBI0wkCag3dHaKp7uQezPFbJiL8FiialuvNcmbUu7UdEzCf9j0XcwHU9V0Q1aquYBkvAKuNTxIuKeflp+5Uwi7cwyBWf20LukKWRy3KR4TbeqH8nm1F9E3/YrgnIgT8Ft9CuNTMEk+P5viOe3tBDuzBBPBWF6nzRSH603+jzZUios4REPcezPw+TEezor6vH0HZY1l/XZX15bIc6a0XdW0P5n+tX8gKfMVgAuvKI/Kbxfzm26r5ZU2eBz5uDg+MV4qyv/dhzOXC6KiepnMcWFAgw6nlYXltUS9MQ58ANlnE7igX5JZ+rNHpIKxtxkwhoLR8cTFgqqE32JSv8ItSnlv7tUa3syCPVSZvIiLt0NZU18/YTl4Cr2YDNvWzP+16Gmoi4PXQb35Lx+aHwkwt2PeGgQ/39x1z2QUZCBAJlwEdUF3uBewXWGkJhlfHMQzstgXowjEg0HAWMNrkfoUzLUTfWyrII/F4WZdDgBhdkNUCqk39usJXLSRPxtmncN0FjRm+fMPi989BudtWFsx5jMfZp3CWAFXNYvDbpir4nYZ+cP66gw8YHtEmYPykvPwr3kTPUfgznGL8f9kTxwBVzWbhSSzXHSBcu9gqemlZQIdFWK3FncAFlp9/rJyXXS6s090Y0EERVm3ol0LcLfenpkMncFwOwosqwmoNXQvWu+WmJMP6MZGjKQERFmH9nuVZGhYQsgiLY5ZnSRAQtgiLY5ZnqbggaxFWa+plgG005aVj+WgmsXsBJxsyqpqtNZlZ8AUJ+PQcHM54/A7znaK1zBxnrVghf3eVgCEX/5StCFPBz4j1QtcA4csuK99ZF6Rto/9XEXZiudC1l7M8yY8BnrEKFuAiSwB5ZjTH7QwAXA3Cq7oIaq/QZvOg3DHkpgvqlID5C117PcuTfAtQowtaOHkK2DJoF7o6SYClCFsIOypF2ceAwVUXNLZI+b7O8iSaAFsn7ATo+yxPogmwdsL+H7HM8iTbAtrh3U9cszzJ3ooQSy/3fbn7Svl4ZnmSHYQlhAUok6UcN5IAuOeC4GSLyJuzwoak3KI+5J4BYFLsMfUYX5mTt0kI3HNBprNnwjcqOXmeFL1FtaE7qw3V4z4TSVyrs0eU/nv27D9WEfnVBClSpEiRIkXc+Deddrw6roJQiAAAAABJRU5ErkJggg==",
        glass = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAD5ElEQVR42u2dTYgbZRjHf08SIs3HLpnUZbGr9aBioZR6FFwR6Z68CCKIH+eCnvRQUKxWKvSmgvZQz/UgCD14LJZKwaui4PdlaXepKZ2YzSai7s7jIQgiO5NJJpOUzf93fWcyM8/vyfM+E97JgBBCCCGEEGLesKwfsOleOdDnROQ8UIAVd6pTOvFljMMAOOsON6cUsQ7OemT81Kxy1cx2ZiIg7PpRK/C2O08BB+Y0e38DLhYjzi0s2O2pCHD3crvP+zgngaKKCAC3gFeDmn2Sq4CtLT+4U+QSzmOK+V7Jydlm3d4aZZ/CCJl/l4I/JJuN02HX381FQLvPewp+qpryRrvnT0+0BIVdP4rxjWp+ymoBLf7kwWbTtoZtW0pladDtFIccdQtjA/g756tbwQhixn4AruWa4AUa7pwAGglZveRlXgPOZP4G3HSvlnvcims1DXYxruB8N5Cfe3atAcdiBj8O6nYy73MIQ1+kzHnghYTNNhpV7jOzKNMcUO7zZGKfPwj+t9MI/p1CEFinUeUlMz5L2OxQu8ujmSdhdx5KLDuDzJ/Djse8FPEK0EtIzuOZBRTgnoQDbM5T5v+fet1aOJcT4nN4Et+AWsLwX+p5aCVUiMWJ3QeIfJAACZAAIQESICRAAoQESICQAAkQEiABQgIkQEiABAgJkAAhARIgJGB/Usq0t7PixtpUz3iwOHdvjNWw6xemHMPV2QkYrFIOpnq5ycuJj2Ac2VclyGBZhWLsXFnOLMBTrG8U48dOk/AdX4KcdYVpzBKUInbDS9C0nkDfjyUoReyytqG5P5O1V6sJMZ2OE2LcmEFbPHYnWMp4+GvTeCbrv4RdvxDbaho3jIQHJvKZaNeytOKahPVThAQICZAAIQESICRAAoQESICQAAkQEiABQgIkQEiABAgJkAAhARIgZiLA6MQNOdytEFKODZ3RzSzAnOuxYwXWul2fZwlmCf8sHMFGZgHufB0/SG2nwHl3tzkVcNxhIcHOz5kFNOp8BWwmCHq23eNiGPriPGU+8IjDEwnb9HsVrqT5oKHc7vo7Zgx7Oc3vZlz2iHbOF78auzZ0OotzyziHMOpDtvs0qNlzExHQanmtVOEX9LhSWnbdOdas2/cTaUOXlmzbCrzMHP9V/Sg4fJgm+CPdBzQqdgnnnMI7lKtBlVO53Ig1arzpzlnFOJYvi7s8Y2apX2Q0VvsYbvvzwAfoRuxfdhw+CqqcGiX4YwsA6HQ82C3yOvDiHE/OfeDzKOLMwQX7cdx+NtuE417qbPN4BA9j3J/mtR0TasRn8jpbM7aB62782qvwxb1mf6gACCGEEEIIIUbhH0wbExwEE96XAAAAAElFTkSuQmCC",
        portal = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAADwklEQVR42u2dT4tbVRiHnzdW69xJa5KW0o24FgW7rTBgaxf+/QAulUIdRsYiVP0MCtWOShld2E9QKCOKoAidIl3p0o0iIkgpTDImN6k1mtfFBJzCTO65N5nknunvgdkkN8nl95xz7nmTc+6AEEKI+xWb9Bu22360bzwDPGlwfC8+Y6IBGF2ctfoh+y5qARs9P2n/8i7Gi8ADEbbED+pVeys6Abfc5w92WXF4teytPTMM5/S0e0JlnBd3On7soS43HF6LPfxhc3xp2h9ZWMDt217tG18DJ/bLBdGdajQCHky4tJ/CnxWFBGy0/enhmC/G5EDBqds7mWO+8Ys7N8y5W7JxfgF4PFoB7bYf/cd4YcQhdw0WawlXzMzL1uKaHV/FIhbQN07ZiNcZLNar9rkGl70bgp4Y0b1/riVcUax7eBG2Csd2n8fxfRmHnf01CxqM+JrB+UuRTrESFhIgAUICJEBIgAQICZAAIQESICRAAoQESICQAAkQ2RxQBPlotn2BCi8DMGCtcdjW1QOmFX7q71HhOnABuECF6xupX3J3k4BptPyt4O/BYLnV45OiEiQgPKndV047i0UlSMCkKChBAkIZ8MVeSJCAQBqHbd1hZdISJCCPhHnOY3wcImEz5VN3r0jABDEzrycsh0hw4+xmymqWBAmYsQRVwvey0Oz4atZBrXRYAlRIydhX5sbZVo++uy/ttHA5WgG/uj9cu8PzALU5vjSz8XfibG3cCN+84cHHLTa79IE398UQ9Id78kiXmz7gqg+42upy83f3ubCMOT6ToQuWh9V0/ALmepwBntr20In5Hs8GNUbjsTJV01EK8J07f5QbQ6IU0E34Bvhx20M//JnwbdBQ4PxWpmo6yovwo2Z33P3kZo/nAGoJXzXM/g7sPbdm1GtXjuzw20G0s6DhrOfahFP6CQj9gcWo8AohtzcwLjcSzqsOyGa9ccjOZXpyt1aPj4LCdz6rz/PGbpsXVQnn7ST/h78UFH6V181soK8iShi+BOSk2eXDoPCNy/Uq57LC1zUgT/hbVexyUPgJS6Eb1tUDxqhixw1fAiY6L84fvgSMWcWOG74E5GC4Au79nSrcouHrIpxXQtXebrZ9bfvSxCNjLk2UgGI9YX1S76chaOaTKyEBEiAkQAKEBEiAkAAJEBIgAUICJEBIgAQICZAAIQESICRAAoaYkRZ5riyU7fzz9wAfsULMA+4oMmtiP3+AVuoXm6n79r9W6hdj6fZlOv/C9zprdfwUNlwhNsN/CX6/nr8QQgghhBAiXv4DsU1xLsKFfjoAAAAASUVORK5CYII=",
        afk = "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",
        scan = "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",
        incognito = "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",
        play = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAADzUlEQVR42u2cT4gbVRyAv1+yZWGTbDqTUtQieNCDbhF6tW5BEU9bqOB17a3FUqx4sXipIlXbgy1tsdRj603FgnsSVFytZ7VaD3oQSlHUTJo/s7BtMz8Pq1CELpnd7M57b34f5JQMGd43b+Z7mSFgGIZhGIZhGIZhGIZhGIZhGEboSFFfnPR0lgp7AURZiBqyaDo2a/AHejIZqN79aqf68V+pPmAzYHOO/Hsd7V2Eo9EUF0REyyCgUsA3zq3ybhPlfGeJxb/7+qgJ2AiUrSN85smK8H0y0HdUddIEFMMW4NUk5Wqnr0+ZgOIuUo+o8Hky0IvdrsYmoLhYmB9W+aGT6j4TUBw7VPkkGein7SV90AQUx5xkXO0M9IiqVkzA+PgNWB7xs02F050lvvI5Wd0SoHxWHbJT4Ysc23idrM5N32ZTfo1rPCOwH0hCT1Ynz58iolFdLt6BGeBSyMnq9AVse13+iOvyAsJe4HrOZP2x3dfnTcAYiGuyoMvsVDgDZCNudr8IH7qerN4kXKslvVZdjmjGLPBTKMnqXUO3puXbqMYu4OgaknWx3dfHTMD6L9K347qcWEOy7hbhO5eS1etVZAjJ6rWAEJLVewG+J2swAnxN1uAE+JasQQrwKVmDFuBDsgYvwPVkLY0AV5O1VAL+n6wiPAfcyJmsY30woJQC/iOqyWVuMYNwPkeyrjwY0NfjJmAc64ZYunFNDpGxB7g2+vmM15KezpqAcYmYlitRjV0ivD5ysq7+nKsJ8IEJG4IVkp7u7qS8D4y++MpYMAHrHfhEm0zyNsrBXGcE5a14Wr42Aeugk+o+Vc6h7Mix2Q0RDkd1uWynoDXy50Dvm4CTqszn2EyBD6pDXm42JRnXvpRKgKrKzZR5hVNAnGPkf6koB6OGfGkX4TXS7erDScoFgadzbHYbeDeucUxEljdivyZKcNRv6aS8MoQ3BEb/VVO4ohkHWg25tpH7F7SAdk+f+DctZ/JMFoFjW6c4KyLZRu9jkALabZ1mkjcFDudcbC5ohUPxlFzfrH0NTkCS6hzKe0Cee7u/q/JSqyEf2Up4nWmJA2lZKgEupmVpBLialsELcD0tgxbgQ1oGKcCntAxOgG9pGYwAX9PSewG+p6XXAkJIS38FCM8Oq+zPmZbfZBkHtjXkZx+T2rUZ8FAIaVmGlbDTaRmygJUb4rXx3BB3AV8ezFLgUnXI4yENvhczwMe0DEWAt2nptgDhZuhp6fY1YPXnKbsIL0ZT7CnD4BeG/Xn33ZO9KAn29/WGYRiGYRiGYRiGYRiGYRiGYZSEfwCN5TqzVWMOKQAAAABJRU5ErkJggg==",
        skip = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAACnElEQVR42u2cUU4TURSG/9v4BA2hdT26At2FiZImjT7oIuBBrRJSXQauQNZjaaDw2OOD89BgoXc603PPwPclfSrJId83c2/b3IwEAAAAAAAAAAAAAACPnYSCdphd2Qv19FqStNT58CBdYMVL/sKOZwuzO69j7gC/K//32jeXernpTuihsCE9vdrqvYpnXVnzwq6xpsN71xHTodua92dhX80sPYZ5tf63a5uuWf//va5tuvkG2uZKlD6u2UzGl7c6bVuK9zz/FazNNc901LoU73nhA2xeE32ldDxC/QBL/XKV4j0veoDhQbowaeIlxXteJ5ag4b7eK+l7jpT5Qj/MrNFS5z0vfICUkg32NM6RYklv5gtNm0jxnteJTZgIAT4FESHAx1AiBPgeQIQAX8SIEOCbMBEC/BRBhNK/BRGhfAAiBAhAhAABiBAgABECBCBCgABECBCACAECECFAgDtSznKkzG70uUvzwgdYkTLKkZKkcXVGqDPzwgeoKyXnrGW0eeEDPHWKBzCzdHmrU5mONv5xzhmhYPNCB6gjw6RJ0xPR3vNCB6hkfMu6Ek0/h/v60KV5oQOsyBjlyBj09S6ltOzKvNABkF8wAPILBkB+wQDILxgA+QUDIL9gAOQXDID8ggGQXzAA8gsGQH7BAMgvGAD5BQMgv2AA5BcMgPzCAWY3+pIlI+ls0NfbpjK853lS+4lZ1VmZcZaMPY1SStZIvvO8+HdAzlmZNmV4z+v8b0HeMjosf7sAD52V2YUM73nRA1RnZU7+//ChyS5keM8LvwlL0rCfPs2u7Hz1MZLPd3iIyXte+AArV6abBO95Nfag+Vbv7WwTfmo8tEdlnC0lwI72KEknOWdLeXh3S/D4egAAAAAAAAAAAAAAuI+/zOoOPX+VLasAAAAASUVORK5CYII=",
        replay = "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",
        leave = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAC2klEQVR42u2dUU7bQBCG/7F4Ci5t3FNwCHqCcADeK1GUKuXFHAJe2hSEoMdIT0AO0VPUSanJC1KmD1hIrUpYIPasPf//7ES7/+fd2fV4vABFURRFURRFUd4kz/1hca07SLALxeuGW/wLS0yyLZm6BVCUegwgN277SZbKkTsA1Z1/FUXrl3jX9pGQPOMXg4haP2j7CHg6AMUbhk5LADFpie8EYBmEO7AS2ljz//2Aol5TOrYMXS8AxTR7Jfuc2b3EAAKgCIAAKAIgAIoAuA9ol+7zGQAsN3YuR0BR6nH1SD0HkCPB1c9Sv6iqEEATd/5/kkkCjGYLnDUNwd8IWJVDUBw0DYFB2BiCPwAhOYQGIbgDkG3JVIFxLBBcTkHZJg4hOA2BMC9xqaoJAaxRIqL9HkYhEFTwfl7ioi4IboNwLBBcr4JigOB+GWoNgfsAYwgEYAyBAIwhEIAxBAIwhkAAxhAIwBgCARhDiCYnbFZzFqBZeccCCUoo0scgzBa4VdWhiGgrAPxVcyYRDwcNvu6guMEtgE/RT0EP5WhbP3UBo6pvkceADtR5vaRvDMLmjKzVgTqvl/TNHED1RtpJ17xXYBzytl0Uq6AslaPiWiexLkPv42qCvceWodWV51kPh63aB1R3S5SFd6oqswW+Bpmv+NbfxMeQPQCD8NPMHwaZn+KDiCz5KKIF5hOAsfkEYGw+ARibTwDG5hOAsfkEYGw+ARib7x6AtfmuAcRgvlsAsZjvFkBxg89B5gvO+yn26zIfcFgpX+VpR0Hm9zAMfarJERDe40Es5nMZamy+TwCr8rQNm+8SwEM5aAXGTZvvMggD/+Sg70bF5K3R52rcfi8olhw0gzABEABFAARAEQABUK3fBwh2it96UWuLeYDDSm1DsN3AuM2LUjtxjlibp6A8pAaLAOptvcNzxARzhk5LADHVdHk8Ryyimq5OnCPG42wpiqIoiqIoiqIa1h8KBMYP8kvABAAAAABJRU5ErkJggg==",
        daily = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAEwklEQVR42u2cS4gcVRSGv1PdjqS7Z2LXTIagRl2oGAji1keykLhKBMGN+NiJgRECCjOg+IhGCGTwAZrFmK0KgpDFuAtCNKBLXfleGAYljqR7evohxpk6LqZVMkxXVVd1V1V3nQ9mdS9dt85/7znnnrpzwTAMw8grktSDaut6EIeHAfBYdqfkYpYMkfXxxXu5lp6utVS3/Z228SWwAroz64sdGz0OpT3T0h6fM/Q3dDgaqS0pUh7f8AVQbojUlhQpj8/BSHkBGiaACWCYACaAYQLkkdg74d9US7s6HPaU2x24WZXyti4HEfb3yLO/A9KuufQ3PqGBcskTfpguc0FENlIRoNbUA+LwqipHgF05nb2/Ax8UPE5NTcmVRARQ1Yl6h7dRjgEFcyIA/AE851bkw6EKsL6uMxsFzqE8YDbfaXJycnpSXhlKEFbV6834AbNZeLnW1DeGIkC9w1tm/FA+5cV6Wx8ZqAuqNfUAwjfm80N6C1jlL+6Ynpb1oL7FUCptZTtBxv8F+BKlNc5pqDhUVTkMVH1m9axO8DxwIrYAl1XL2uaIT5erCMerJc6KiLfD6lmCHi8IF91JOZam9aOMr1bT3UxwBnjCJx48raqv72STvmLARIcHffN84bhblqWgB40TriuNapmnRPjEp9tN9Sb3xg7Cqtzp53aqJc7mM+MRLXo8C7R9Juc9sQVw4Eaf5q/yNPO3MzkpqyjnfQS4dRAroOIT7puW87DqY5/dA9sHGMPBBDABTIBhb83XIrUlVzpIdXzDF8Dj00htSZHy+IYuQPds5eIOTYtZOIGc9viKibxkRRZq67qc1ePfaY4vsBpaa+oSwjM98twsFNPSxq+Y935QrasYU7799C5kGYOIAQJ7zUyR3cve2AJoiHqGEd12thHLvAtSLpmZIrqgELYLdkFw2UwZ0QWFsF0x5hMsDfVLQxPYiKX+TTdtAr4pp1+KMEwAE8AwAUwAwwQwAQwTwAQwTAATwPifYloP/u+OthDnJ69BaIzTnW6pCNC9j22+a9Ao63a+1tJFtyIL5oKizPx/jR+P+e5vmQB9PvFoJn/LgrBlQckwyPOWWThbOmoC+JzF7JfFcciEUsmCrjmLaWloOnQNmPcP+haETQATwMhlDIhcC4pLxoL4aNaC4q/7zNSSRrkWFJdM1JJGuxY0BmOxIJw7AbJUv8nAWEa5FhSXTNSSRq8WlLs0VGj0alLYE3MljH4tSJjq2STB9ymF+R+xlZ5tDg81m7qHnKKqBeC+3iGGX2MLoMrXvRupbDicUVXJowBrLeaAW3xWwI/BCyhYZafeZgX/u+M+4ipzriuNvMz8tRZzKrwJXNejW6ddZmafyJ+xBAC40tTXRAi6lHpNhPPqUR9r62/5/PuBfQE9P3Yr8ljsFQCwuqqVYomfsGsLwrKpyt3Tk/LtQPYBs7PSEoe5rcTHCHRR8G4Y4/e1EauW5BzKKTNvIBfcMqGrrH3thKsVXlLlpNm4J58XNnlURP4OH1IiUGvp48A7xNiIjRkbCu+5ZRb6MX5kAQAaDXU3C7wAPJnj4NwBlj2PEzNT8n20pCp+TlxstDjkwV0ItyVe20k6CxVawIoKP7dLfBaU5xuGYRiGYRiGYWznH6Ds0wwoo2OnAAAAAElFTkSuQmCC",
        card = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAEG0lEQVR42u2dTWgcZRjHf89sWOnuJtvd1SBqqweVHip6Ez/qQdqLHyBILxavChULLaQH8QsrFIxfID1IPVZBEHqIt6JUAvWoXhTFg1Jaakpnm/0qajKPh4RaojtJut2Z2dn/7/pONrPP75nnfSZv3hkQQgghhBBCCCGEEOOCDfsXnHcvbemxO3LuDuAOd8ojFqFFnN8j4+dGmdNmtjQSAsK277SAN9x5EtiSk2z9AzhRiDg6NWWXMinA3YvNHh/gvAgUclo5LgIH6xX7NFMCWi2/eanASZxHx6F+u3OkMWmvD/IZwQ3M/JvGKfgAZrwWtv3tTAho9nh/nIJ/TQ15pdn1Z1ItQWHbd2J8n+OaH3/1wwJ/ck+jYa3N/uzEDUmClW5nveD/BpzB6YxUggfU3NkN1GKyeNqLHALeTPwKuOBeLna5GNNq/oVxoFbiuJlFo5jhYehVihwD9sUcdq5WZvtmv+PAc0Cxx+Oxfb5xoF62j0c1+AD1ui3Wyjxvxhcxh93ebPNQ4pOwO/fGlZ1aieP56HjMJyJeAroxyfZA4gICuC1m+NtRzvy1TE7aAs6pGAF3Dm0SDlu+i4Cncaprhh6MaQ/aOWx6FmK+b3UoAsKOvwPM/N+07Yih3oiFLd91NfgieQEEPKUwDY/1S5CzdfirBrFzzLD/lLBIxFx9yuazKSCJG52YOSahOjATdny2XrHD2StBSWR+NuaYmdVzGSkBPxn8MOAZZGeOSeFcBitBzryvlI37NZ2OaAki4svMRCOFc0ldwGr3MZuB8M+m0QlloguqV+xw2PI5taHpXwnzjBkBQgIkQEiABAgJkAAxvvcBWg9IM/haD0g587UekOosNNbrAZqEx74L0npAumg9IANoPSALErQeICRAAoQESICQAAkQEiABQgIkQEiABAgJkAAhARIgJEAChARIgJAACRDZEWAs9htyuCV3ETOm+g7Z5p+RN7AAc872HQvY0257biS4ewF4uN94BOcSF+DOd/0HqSwFHHN3y4OAyx32A9tjroBfEhdQm+QMcD5G0N5mlxNh6NVRzvxm2192472Yw3rdEl9v9rMH/t9QM4sutf0TM+JeZPAcRZ5odv2URzRHreY3uzyCsW2dI+e2mV1JXADA8hVmJ0q8ANwac9hWd/aSi2L03xC481Zqbej0tHUsYD9j+hxXh48ak/ZjqvcBtZKdxDk6hvE/XS9z3bsr1xdgXN7oWK3Cq+4cGaPgf1NY5lkz+3t4AuL2Ta0ZMzNffavQPlZe9ZRXlhw+rJXZU61aONQ74Zg9XH33VNUr9llhmR3Au8CFHAW+B3weRdzXqNjBQTL/3yKyQa4+SmAl8ze8p8rdJxY7PBbBDoy7Et8DNnCbTQc468av3RJfXU+rKYQQQgghhBDX8g8qZVtzvpc4ogAAAABJRU5ErkJggg==",
        random = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAE+ElEQVR42u2cTW9UZRSAn3OnBNL5aIcyVVOVqCEBKkiIkqAxIdGoGykKLIhijKJ/QYIJkUQ3/gRlIxDjF1iNK6JuxMQoJAIBgeACawTazkyHmdtimLnHDSQI7dvpzIU7vfc82/N23uQ87+fpvAOGYRiGYRiGYSQNCfsDSzVdBTymcI8HA6qk53mGKigX8LigwvG+bhnpOAHFqq70hB2qDCE8HOMBq8BPKuwLJvmiUJBqpALGJ3XAa7Ab4Q2gK2GrxyWBd/IZ2ReJgLKvmxT2o2QSvowfXqC8ms3KWCt/7M15DqpKydddqhy05APwXF04MjGlD92VGVDydRfKB5b327jYCNhQyMm5Oyag7OsmVQ62MnMSwln9l3V9fXIldAHjkzrgKWeaXHauAr8Bf6H48/wY2gssA9Y0ky8RvsqnZWvoAspV/ViFHbM0G1Fhz7VuPrtXxI/T0J6Y0Ec0xU4V3pwtbyIM5dPybWgCilVdKcIJIOU4IQ/Xp9je3y+1OK8xEzV9JoCDQI+j2R/5NKtFpB7OKUh4a7bk5zNsjnvyAXoz8oPABsC1zq+Y8NkW2jFUlI2uZac+xXYRCZKy0+Yz8rt4vD7LlTkcAaWarnKVF1TYk4SRf5uEbvkaZdjR5NlKRReHMQNWuU47DZ/Pk3rmFOE9R3hBo4un2hagcJ8j/GsSR/9NS9Fx4MyMDQKWti3AgwFH+G+7e3HCcXh5sP0Z4KrnK7XEp1+ZcMR6wjmGGncME2ACTMBdp1jVwVJVh0s1HS3VdLRU1eFiVQeT0n+kAsYndZ0IRxGGgAJQQBgS4ej4pK6Le/+RC0gFvA8smia06Hos1v1HLkCF9a3E4tK/bcKJ34SVn1uKxaX/qAV4wrvA1DShqeuxWPcfuYDetBwLAtaqcEjgssBlFQ4FAWt703Is7v3fSiTfZluSkzPA5qjW3aj7t03YShGGCTABhgkwAYYJMAFzp5Pq+YkT0Gn1/MQJ6LR6fuIEdFo93zZh24Tv9hTorHp+4gR0Wj0/cQI6rZ7fLvPydXsn1fNtEzYBhgkwAYYJMAGGCTABzWHvAyIUYO8DIhZg7wMiFmDvA2wTTvgmbO8DohVg7wMiFmDvA/6PvQ+wm7BtwoYJMAEzI1QcsZ7EZ1DIOWJX2hYg6vxVrNUmgPtnvlZwsf0Z4HHBEV1RqmliJYyNaRblCcfg/adtAakGR4BrM1pW5y8HxppUN9uAhY4ZcLJtAbmcFIEfZ7QsvFT2dVNCR/9ux9J0vi8rp0I5BQl86oqr8km5pmuSknxV9VKLOIDjFyVF+abJ3DbVYVfZ5ySw3NGsEsCWJRn5Ps7JLxY1Jws5ALzoaFZvBDxayMnZcGaASF2EnbM06/HgcLmmeysVXRbHJafk69uykNOzJB+Uvc0kv+kZcIOyr1+qsqXJ5seAUyhX5/kxM4OwFOVx14Z780pQh+X9GbkUuoDRUc10dfMLMIgxHQHC0OK0fHdHShH9/VJrBLxMExeMhLJrLsmfswCAQk7OSYongbOW75vPKezJp/lw7itci1SrWrgm7AeeT3jyryC8MteR3/IMuEE2K2OLM/ICwkZgJIGJr6N81BCWt5r8tmbArUc0r5utorwGPE2cy9zCn6IMNwL2Xv/PWpsfF/ZFZVIfoMF6YBChV3TaL0HNn3wLfgAjApdUOd6XldO25RmGYRiGYRiG0Q7/AbixUNbXiBiJAAAAAElFTkSuQmCC",
        place = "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",
        upgrade = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAACp0lEQVR42u2dTW7TUBRGv/vUURUBCatgEWEFZReVIIpUwYAuggqphaYVlDmMmLQrgEWwijpt5HSYyySqQmmKE+r0XeccySP/yO87z9eW9fwsAQAAAAAAAADAumBRT7wYeVdJLyRJE512HtlPdK4Ad7fz0g+K0n12OS/9wN2NhGoOvxj70c3wr5exH0WTkCKFP7zSQK7e/I3UG15pEEmCBQr/o1z9So1yfXnS0kszm3AFrDh8SXLT9kWpT+6eEHA/Zae/8L6m7eGVDnMvR9aknh+xHKUmhx+hHKVMwx/cR/gRypE1tedHKUdpXcLPtRyljMKvVnZM5VLrMi1HKaOe3/v3xjqxib7NXT/RV5kOKxynd1Hqcw5XQgpTdlwn7ZZeuXRX/fb2pnaqSMilHKVI4Ve5eZpZKAmpSeFHlJCaFn40CamJ4UeSkJoafhQJqcnhR5CQmh5+7hLSOoSfs4S0LuHnKiGtU/g5SqjloMVY+xVfrB23H+j18IyE4yoSirHehxBQjLxr0k6l8DfVNzN/qNcAUwn9KhJMel2MvJv/FZC0FSH8ZSRUalv274IyCn8pCdkLmOgsUvgLSbirbbkImI5S3vv7YUcfcg3/pgSX9m9ZvVfHCOyNOhrSadluMfLT2eHjT4MMH592kDfFyL+vYvj7Rl0NmZ5w2DH7qzr/JHhQEIAABAACEAAIQAAgAAGAAAQAAhAACEAAIAABgAAEAAIQAAhAACAAAYAABAACEAAIQAAgAAGAgNgsPXfm9T9cXI9XfMZdSc/mrP0lX/F3aabL//mIbykBRenvJL2l//7BXqdlu7ULmPb8H+R9CxM9X/RKWPweUMN8CQ26o24tvgsEewqqYb6EBpWgs9oFzJsLApabSyLeY2h+D/KX/EoRAAAAAAAW4TeEoRTEC08hIgAAAABJRU5ErkJggg==",
        esp = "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",
        noclip = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAC8UlEQVR42u2dTVITQRiG32+KFUSUeAoOgSeIB3BvFVJYkQ0cAjaKWlT0GHACcghPYYIwsKEqnwum/AkzoRM688fzLBMS6PeZ7vmme5qRAAAAAAAAAADgqWCLfnB06VtK9Fqu5w1P4JcmOu2u27AxAkapH0rab9nBeNTt2EHtBWRH/nkrx4OJXpXdE5IFPtFr7YBcQdvmF+B60VoBFbQtEVTc6aBSViJ/3w+5hrVusWlL0mY7BbiG3We2Xef8R1c+kNVHAEMQAhAACEAAIAABgAAEAAIQACWyQgT5/FnzlrTMNWN6QF74qR9my677kvaV6Pxn6p/c3RBQxpGfc8OBSf3xjb7GloCA+4kUrwu7dmJLQMC8RJaAgGkmOitTAgKm6K7b0KXjsiQgIE/CmvZk+hIi4SLVN3dPEBARM/ONVfVDJLjp7UWqwaISEFCxBARULAEBFUuo7VzQ0vYf3N2YVfje6MoH0y+P0+zdRKlcnYckjG906+67ZuaNFPDf/gMr9VdvzrxpywO/xbUzutatpA+NG4KK5mIaN3RJ/awtDTsHtGn/QUBbOAlX7qhuhMzFNIWAttROQLbydNT07F06DllFq2UV1O3YwejST5dYhhZVOrP2N5gSvXmoDM1+8qS7qr1GXwdkR0/0ddiZ+wMK9je4u41v9DkofNf3jTW9D7kG4CQcMpT8DX83KPyO3pnZhKmIBoSPgIrDR0DF4SOg6ER9rY9B4ZtONjraXjT8WldBlYV/N3/TDwp/Vbuh1Q49IDyRXlnhI2CxC7lo4SMgj1nzN5HDR0DxFfjR/WJHx7HD5yRcJOHfuai7XnH6ckm3pyNgdk9Y+j8eYQiqvOgCBCAAEIAAQAACAAEIAAQgABCAAEDAU6BwA1DhHq3Fb26tS4sf9/dHfuZMroCWPiMmNlGeOWMFR/45+QYQ4ZkzSc4rPZINTq/3+K+AmlVBbdqjtfwh6Cy6gLbs0SrlJByhEpq/DKVwr/TRhwAAAAAA0Hx+A/BkQmihniPlAAAAAElFTkSuQmCC",
        spin = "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",
        gift = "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",
        code = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAE60lEQVR42u2cUW8UVRTHf2dswXR2YbtUYngx9o0YExPURqGQ+qZQCNFPgCjB8FJijfEjQALGYIgQhC+goDURX6xSsUGCL5rwohBfCAKdpZ3tihTn+NA1IWZ3dmZ2Z7Y7nN/rnd298/+fe8+5M/cuGIZhGIZhGIZhGIZhGIZhGIZhGIZhGHlFol5Y8XUMYVwVd4V0/EmEpwBQ/lC4uSL6JSyiTA0WZbpjBlSqekRhwuI1VoAcHSzIwbYNqPg6psK3JmkCE5RXWo0EJ4KVO0zKxMOgpXYtDVClYEomI4p2jsnUXcyALtPX5uevosxk3OdRhI2NxzxXIeP+CKPQpD+pG6DMlIuyL8v79Xz9JOSGu9MfSW5Az01BKvyVpM1yQMccCJlisp8OHz0DygXOolxrIP61coGzZkDKVHw2Iww3SIbDFZ/NZkD6Pd6RqM0M6FgOKCVqMwOMfBgg3E3UZgZ0iICvErWZAR0qQ9fIDHC4QdPheltP0UcPUi7Ie96CTuEwXo/8qV4Uv2cNeGgkzNDjtDcFCXs8X8/dqenIo1a9zC3oy56vXyC82c0c0IewywmY9Xw9cUN1IO/C37qlhUpVT4nDDwg7gcdWQhIWhLdWL/K97+sTeRXf93V93wAzCnuIsaWnrRwgQlUju8DzS8LXN1S3bhCppSmGt6CjWSbhm6ru0iLfAM9Fjkqh2v4I0Ni19abHqxxJVfyqHsLhAjAJTOJwwavqoTR/c/UiH8URP6p2aW3M0kAYGXLlckqRf6HJQmxrGiNhrqYvScDFONNO1I1ZkcrQwYIcrPg6hTCuMIQ2eST80O87AR8Au1Oo21o9De24AfIP7yMtxBd+R7koMBdna2LkdUD9C6cBVFW8GntFOQasatKh7fPzWl67VryOqqGUmkqRwtPQhQUdeiC8FnLJ3wL7SwOcERGNH09JIkJE17lyUoUDIZf1B/1s6/XKZ0kYCwtUgf2DBTmdRPy2y9DyAKeA6yHR+mwOqs9nQqad30ouZ7q2DhCRAPixuf6s73X1xQm5B2U2aeR3eiFmdMMAVXWALSHz45+d7nDW+4I04FbICNisqtI1AypV9kH9lEpjful4yGS/L+jXkBww7NXYm7kBqup4vr6D8GFYAcF9vuu0GvW9P+cbNJ1PY19QvzINPGjqgXLMW9S367NB/BwTOdr/OyO2nFi3tIh8RPhs0JU30pg3VXXV3UX2B7CzHkVfllyOi8j9VB59+HoOYVeLy64DFwVur4QzYoEjvFBy5ec8JMo7NR1xAmbTeBThRIn82Af0hON5ER9gaEAuoZyMl6qYqPg61n4OiH9G7NL8AO/mrVy8V2ACuBIzELM9IybwU1/A9qdF7uXNgA0itX7l1TgmZHlGLED4+K7LtjVrZC6vi6ZiUW7fc9mKcmJ5lunyQgxYUuFzR3ix7MqBPEZ+o5FQLsq+QBhBORdWoqZvgHJ6nSuvl1y5wiPGkCuXy0XZjfJpO9/Ts/uCsn4nnBY9+TCuG++EzYCHI39Z+P8zWW8zA1Luca5OyLSXA4TR+rnd7FBGQ94Jj3u+ljLtz/JB7a4l4Y3tHFJOQYyNsIL6k9cknCfMgJVuQJT9jUZy7dLYG2rE0K6lAYNFmRY4amrGrQc4GuWtmP1tZeennVh/W2kYhmEYhmEYhmEYhmEYhmEYhmEYhmHkl38BSXGxTfAfjHQAAAAASUVORK5CYII=",
        climb = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAACLElEQVR42u2dvVHDQBBGv/MQGvA4IiOmCFGBqYMKcA+gCqjDVICLICYj8oAh9hFA4B+d7LOl1ZzuvdQzkueetLfaTwYJAAAAAAByw7EE1SyWvtBAd/K6PHGFv7TSbHzh5gg4dPF//JOkh4YPW46HboqAw67811YOvtLt9p0wYMm3GGhieWwEWOI1QsD+MvFie8PBBv81urQ63xlLXiFh6KaLpZ8d1YY6FZJuENDMnTCP7qK+/bPc4QIoQZ03XYCAnGEP2HwCPn32IxUIiF389dmP8XBmwJXvCzU/eAt0qLpCwO4KTKxO5aVrBOyuyoguKBOc9I6ATm82fdAFxfEmHz2OKGJGEQiov2Tn43N3H9nSPio0jHP6pAS1TV2eUPEZAhqmJk8oq96MoAS1IWE9T/i78oOvpSCg3Tth7wZOCer8QRwQgABAAAIAATmS7HNAg+/vFwiIXfwOM9zsS5BlhouA6m88UY9IT4Blhlsxv0eAJQa/FUBAmDI0QqYNDXNMhrtddmp/VoqA+v0hOsNlE84cBCAAAYAABAACEAAIQAAgIC/MZkF9yXCTFNCnDDe5EtS3DDe9PaBnGW56AnqW4dIF1WH8994QsElpFSMm2YYGSC7D7ZeABDNcShACAAEIAAQgABCAAEAAAgABCROcBZHhdiiADLfDEkSG2/UeQIab0SacYIbbvgDLXDXBDLd1AYb/R6tMNUZstgi03YbunjHpDBcAAAAAAOBUfgFP2J208s5CbgAAAABJRU5ErkJggg==",
        night = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAKO0lEQVR42u2de5BbdRXHP+dmH90ku5tk2cqAhUKhw7MgWFAeIo8B6+AoVKg8dIQ/eOugIoJsodOHDujogFocZwpWhEotUkWgMNKqPJQ3QstoEVYow6NtbrKb3OzSJPf4R0JpO83vJpvHbrL3+1dmf797c3K+v3N+55zfY8GHDx8+fPjw4cOHDx8+fPiYTJCJJIxta6+2c5olHA+A8kC0W9b5BNQR76gGuxzmKpwHnAp07CLgT6Nh+bZPQI2RHNH98nm+KXAR0GsUUjmlVS3BarjikzrDTutyN89Ggau9lF8cJme2qgW0NeqLEgmN0M6NLlwFtPvTbwMJiKf0HBVuA/Yco6P8m0/A2NxN1G1jKfCVKl6TzTqs9QmoVPmOHu0qq4DpVUYJL02dKulWJaAuk7Cd1vNd5fFqlQ+gwrOtPAdYdVD+tcBvga4yH9kEZEq2uqz3CSh/sl0E3FxmfpFUuGYoxEwgYLCA1/0oqDzlLxBhoMzuK9qVq7u7ZbNtay8ddJb2QbztE+DldlJ6BcJN5aQDqlza1y2/3z7JdhHRfOkHckLcJ8CkfEfnoNxWRtd/WQHOinTJ4E4KzjIlYHCE1ohhfpjsc0AyqTNQ7jH58CIe3Bbi+F2VD2CJ+dnRPcj5BOzONat2uG3cC0Q8uv4uGuJLe4o4uw1y1KzgUGLn6qhPwIfO3GEhcLQxiRJWRUNcKCKllRzAmGTpFLp9AnbBVkdnA9d4dPtrJMiFIpI3upggCaOASr9PwM6uJ2ApvzT6feWNQJ65IvKB1/umiYwAQ4Yu+/gE7Bj1ZLgYOMrQ5QPL4pzeXrEreO2bpQlnpk/AhzUD1S5RFhgtBAYiIXmhkveKsNHQPMsnoIiwwyXAXgbt/zMW4ieVCuG6bDAQeqxPQMH3tyt8x9AlLxZXiIhbqRBi8XzJNjhwa0b3nvQEJNLMBaYZRupd0ZC8OKZ0PM9TQEniRPmc74KESwytuUCAhWMVoqdH4sArBgLmTmoCEiO6L/BZQ5d7d1dmqBBrDG2npVI6ddISoHnOxVDjd4VbqxXEtfiDobk9K1w0eV2Q8EVD68t7hKTqZcO+Lp7FvPhypaq2TzoCbFt7UWMoeHctBBERFVhuSpqTDhdOOgKkk5MwrBvkXVbXSpgcLAOyhkjrRlXtnFQEqHKCoXmwv0c21kqY/pC8A9xr6DI94fCtyWUB8AlDWz02zN5SGOwlMT85qvtPpkn48JLWITxda4FiYXkFWGnoEnRz3KmqgZYnwLa1V+FjBgJerotQOW4ATKXsz9hp5re+BXSwr7GEkGVjPYSKROR1MBf1RJhvO/qFliZAzbuZnQpr/hXBCbEI4b8est+TdPSTLUuAQJ+heXM9BZsmMkKerwN5wwgJu8rDdloPb00LEEKG5qF6CxfrkSdVWezRbQ9gbbNagtkC3NInWQS2NULAWJiFwCNeJLiwrhnnBMujtWSN3m3Q+TIRca0c5wH/MWeMhFFWJxy9qZlCVLMFKKMGCwg2SshIRBJWgDnAO16/R5UFCYd1yaTOaH4LEKOfjzVS0EiXDKpyOrCljO4num28bDv6/UHVKc07CeeNP7ZfVdsaKWxft2xQ5WTg3TK6B1GW9Dr8O+7oxRO1lG08SJEc0f3cPG+UZC/A/jVYCasYRbkeAg6q4LFNwO05uHNqWN5rCgJUtS3hkKHUuV7hzFhIHhwPwYsnMFcAZ1T4aA54DOF+FR7qC8qmscoQj2uP1cWpuJxYDAQqvtvC8yiRndYNwCElygE3RkOyaLxGj6oGkhkGVJmP9xb5UhgEngZeEuW1vMUmEd4LbPto03C+g5C4RBGmicsMhcMQZlPYNBbYRaEV3W1RDgErKH3Od00sLHPG24zjw3ocFr8WOHBCuJUK7rbwXpCBZwz0naCq475/v69HnsqEOAJlCeYqaqMce9l3W3gSEBAeNyU/tmPcrtIwTBMZiXXLgNXGIcAKDBu9micPAHqDvAjYBnP78kT6QZEp8kYsLOejHAHcRYNKJrto9YmaEVA8YLHGYG7nbFLtmmgjK9Yt62Nh+VpemI4woPBag756NOfwl5oRUIg2jJumImGnqss46or+kLwbC8mSvrDMtITZxXni+bq5KOXR/n5J1SwKAhhUndLr8C6lD+Stj4aYJSJKkyCZ1KjbzqeAo1BmUYig9sG8BpIpxCWly/SqzOvrlpU1JQDAdvQXKFeUfJHF2dGg3E+TQ1U7NztEOts+UnI2z2g2SBJgisPrlF4pjEdD7F3O0awPUXYtR12WinB5KdLUZZGqPmA8EdkEKCrv/RI50fWYl2mXVaL8sucAKBTCMO9gPjSR5jJaFMVDItcbumxTi5/XPAzdCS4/8HBoi+MZ/XgrEiB5fgaGM8vK8rHUlSoiINYjT3hYQa+4LFNVaSXl22m9QISzTKEnbZ5r1zWwgAKuBeP1AqcnHL7XKsrfMqwzgds9ut0a65K3GkJALCyvKCz16LY4ntYzmn7k29obsFhtdD3wdi4zttE/VgvAHWEAMDEeEFiZSOuRTRyOdmgH9wEHm6MmrqzmUsExEdDfLykLLvbIJntceCSe0kOaUPntdoYVUrjL2oTfREPyp+rKRmNEJCyPAT/2yPKmIqxrJkvYpNqVcLhPlLPNFQdey49wVdXRVZUjpS3h8ChwskfXYYV5fWFZM5GVn0ppfxZWIxzn0dUBPl3cSs+4WEAxa8y1uZzrsYkWoEfgz3Zar5uoIerWjB6bFZ4rQ/muWHy1FsqvmgCAnh7ZGsgxR0qk7ztOzMAPEw5rJlKypqptdlqvs1z+ThlX44hydS1rXjUbjXZaZwFrMVcTt7skUeZHwiwdz9rR1oweY7ksxePmrx20NRALyZKaZtg1zhhnCTxqOlWzC14tEnF/I0vZW4Z1ZsBiAYXNBuXoQIHrY2G5ueYljlq/cGhID8i38TDKARU8tl6FWz8Ics9eInW7ptIe1hOw+AYwl/K3seRUuLQvJHfUQ6a6TIjDw9qXtVgpcEqljyrcJ8KqoSBr9xMZrVaWeEoPtSzmqnIele2kA4hbMK8YctM0BOwQoi4GvjvGyT4j8KSrPGVZvGDleLWnhzdFpORB7s1p3bNdOQg4XIVjgJMwXLHjoZhnCDAv2iX/q6c7rHtImEzrqW7hBPy+NXidC2xWSAkMF//WSWGptL/4uVrkUG6OhlkoInXfUdGQmHzLFu22ulgohf8f09Ad1RXiaYHLomF5qVFf2NCkyE7pYQi3AHMmmOLfEhiIhLh7LFeuNQ0B22e2YT1OLG4oEjGemfEgyo+iYe6odC23qQnYngil9GDL4nKUC2jciRsXeESEX0WCPOB1s29LE7BDxNSZzHCGFu6G+zyFo6e1RFbhcUv5Y85iVfFWlgmBCVcYU1VrKMORqpyoMBs4ApgJFd2i/hawQZXnxOIf+QxPVLJbbVITUIKUQGKUvckyTQL0qdJN8RC5KFlXSVkQd+H9TJjB4n3UPnz48OHDhw8fPnz42D3+D92KlwTcpZqVAAAAAElFTkSuQmCC",
        enter = "iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYAAADimHc4AAAC10lEQVR42u2dUVLTQByHf/8MT1BR6ik4BJ4AD+C7M8jgVF7gEPRFqw6DHqOegB7CU9giBF6Y6d+HZhShCduaJtn4fY8NbbO/b3ez2exSCQAAAAAA/jds2TeOL31HiV7K9TTyBH5qqmF300bRCBinfiLpqGWVsd/t2HHjBWQ1/7yV/cFUL6puCckS79htbYdcQ9kWF+B61loBNZQtEdTc6KBW1kr+vO9yjRpdYtOOpO12CnCNuk9sr8n5j6/8TNYcAXRBCEAAIAABgAAEAAIQAAhAACAAAYAABEAFrBHBfH6ve5K0ynVDtIB54ad+ki29OZJ0pETnP1L/4O6GgCpq/pxFZyb1Jjf6XLYEBDxMJH9tkGu/bAkIWJSSJSDgPlN9q1ICAu7R3bSRS4OqJCBgnoQNHcr0KUTCRaov7p4goETMzLfW1QuR4KbXF6nOlpWAgJolIKBmCQioWUJj54JWtgdttjg399j4ys/uvzxJs6OJUrk6j0mY3OjW3Q/MzKMU8NceNKv0q7cLF+564Ke49sfXupX0LrouKG8uJrquS+plZYnsGtCmPWgBZeEiXLujphEyFxMLAWVpnIDsyVM/9uxdGoQ8RWvkKKjbsePxpQ9XOAzNG+kU7XEzJXr12DA0+8vT7roOo74PyGpP6c9hC/eI5exxc3eb3OhjUPiur1sbehtyD8BFOKQr+RP+QVD4Hb0xsylTERGEj4Caw0dAzeEjIO9Cfa33QeGbTrc62ls2/EaPgmoLfzZ/0wsKf10HoaMdWkB4IrtVhY+A5W7kSgsfAfMomr8pOXwE5N+B9x8OdjQoO3wuwnkS7s5FzVrF8PmKlqcjoLglrPyfT9EF1T7oAgQgABCAAEAAAgABCAAEIAAQgABAAAIAAQgABCDgLqaLpY41hYad/+ICitbNxLC/q2Hnv7CAgj1c/bp+kTTm8//3n7Od1ZxhDOG36fwBAAAAACBefgEeezbd/sxcugAAAABJRU5ErkJggg==",
    }
    local assets = {}
    local function getImageAsset(kind)
        if assets[kind] ~= nil then return assets[kind] or nil end
        assets[kind] = false
        local ok, result = pcall(function()
            local assetFn = getcustomasset or getsynasset
            if type(writefile) ~= "function" or type(assetFn) ~= "function" then return nil end
            local name = "satishub_v322_" .. kind .. (".png")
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

-- ===== What's New: seasonal first-launch card (static decorations, no extra render loop) =====
-- This welcome panel deliberately uses a Christmas palette independent of the
-- user's selected main theme. Only drawn once per installation of this update.
env.SatisHubStartupFinished = false
env.SatisHubWhatsNewOpen = false
function env.SatisHubShowWhatsNewOnce()
    if state.welcomeChristmasShown or env.SatisHubWhatsNewOpen or not alive() then return end
    env.SatisHubWhatsNewOpen = true

    local EVERGREEN = Color3.fromRGB(14, 56, 42)
    local DEEP_GREEN = Color3.fromRGB(13, 30, 27)
    local MISTLETOE = Color3.fromRGB(40, 105, 76)
    local HOLIDAY_RED = Color3.fromRGB(194, 54, 68)
    local GOLD = Color3.fromRGB(238, 204, 139)
    local SNOW = Color3.fromRGB(250, 252, 248)
    local SOFT_WHITE = Color3.fromRGB(215, 231, 220)

    local overlay = Instance.new("Frame")
    overlay.Name = "SatisHubWhatsNew"
    overlay.Size = UDim2.fromScale(1, 1)
    overlay.BackgroundColor3 = Color3.fromRGB(2, 10, 9)
    overlay.BackgroundTransparency = 0.25
    overlay.BorderSizePixel = 0
    overlay.Active = true
    overlay.ZIndex = 100
    overlay.Parent = gui

    local card = Instance.new("Frame")
    card.Name = "WhatsNewCard"
    card.AnchorPoint = Vector2.new(0.5, 0.5)
    card.Position = UDim2.fromScale(0.5, 0.5)
    card.Size = UDim2.new(0.92, 0, 0.84, 0)
    card.BackgroundColor3 = DEEP_GREEN
    card.BorderSizePixel = 0
    card.ClipsDescendants = true
    card.ZIndex = 101
    card.Parent = overlay
    corner(card, 14)

    local constraint = Instance.new("UISizeConstraint")
    constraint.MaxSize = Vector2.new(560, 500)
    constraint.Parent = card

    local cardGradient = Instance.new("UIGradient")
    cardGradient.Rotation = 90
    cardGradient.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(18, 46, 38)),
        ColorSequenceKeypoint.new(0.55, Color3.fromRGB(16, 29, 29)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(25, 30, 29))
    })
    cardGradient.Parent = card

    local outline = Instance.new("UIStroke")
    outline.Color = GOLD
    outline.Thickness = 1.4
    outline.Transparency = 0.24
    outline.Parent = card

    local header = Instance.new("Frame")
    header.Name = "ChristmasHeader"
    header.Size = UDim2.new(1, 0, 0, 93)
    header.BackgroundColor3 = EVERGREEN
    header.BorderSizePixel = 0
    header.ZIndex = 102
    header.Parent = card

    local headerGradient = Instance.new("UIGradient")
    headerGradient.Rotation = 0
    headerGradient.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(17, 93, 62)),
        ColorSequenceKeypoint.new(0.73, Color3.fromRGB(20, 72, 53)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(100, 34, 45))
    })
    headerGradient.Parent = header

    local function textLabel(parentObj, name, text, pos, size, font, fontSize, color, z)
        local label = Instance.new("TextLabel")
        label.Name = name
        label.Position = pos
        label.Size = size
        label.BackgroundTransparency = 1
        label.Text = text
        label.TextColor3 = color
        label.Font = font
        label.TextSize = fontSize
        label.TextXAlignment = Enum.TextXAlignment.Left
        label.TextYAlignment = Enum.TextYAlignment.Center
        label.TextTruncate = Enum.TextTruncate.AtEnd
        label.ZIndex = z
        label.Parent = parentObj
        return label
    end

    local eyebrow = textLabel(header, "HolidayEyebrow", "CHRISTMAS UPDATE  /  2026",
        UDim2.fromOffset(22, 11), UDim2.new(1, -104, 0, 17),
        Enum.Font.GothamBold, 10, GOLD, 103)
    eyebrow.TextTransparency = 0.03

    textLabel(header, "WhatsNewTitle", "WHAT'S NEW",
        UDim2.fromOffset(22, 29), UDim2.new(1, -100, 0, 34),
        Enum.Font.GothamBold, 23, SNOW, 103)

    textLabel(header, "HolidaySubtitle", "A festive look. The same tools, refined.",
        UDim2.fromOffset(22, 63), UDim2.new(1, -70, 0, 17),
        Enum.Font.Gotham, 11, SOFT_WHITE, 103)

    -- Lightweight drawn snowflakes: decorative Frames, not emojis or animated loops.
    local function snowflake(x, y, d, alpha)
        local holder = Instance.new("Frame")
        holder.Name = "ChristmasSnowflake"
        holder.AnchorPoint = Vector2.new(0.5, 0.5)
        holder.Position = UDim2.new(x, 0, 0, y)
        holder.Size = UDim2.fromOffset(d, d)
        holder.BackgroundTransparency = 1
        holder.ZIndex = 104
        holder.Parent = header
        for _, angle in ipairs({0, 60, 120}) do
            local arm = Instance.new("Frame")
            arm.AnchorPoint = Vector2.new(0.5, 0.5)
            arm.Position = UDim2.fromScale(0.5, 0.5)
            arm.Size = UDim2.new(0, 1.5, 0.82, 0)
            arm.Rotation = angle
            arm.BackgroundColor3 = SNOW
            arm.BackgroundTransparency = alpha
            arm.BorderSizePixel = 0
            arm.ZIndex = 104
            arm.Parent = holder
        end
    end
    snowflake(0.91, 29, 25, 0.04)
    snowflake(0.83, 69, 13, 0.48)
    snowflake(0.975, 77, 9, 0.55)

    -- A small drift of snow along the bottom of the holiday header.
    for i, spec in ipairs({
        {0.01, 15, 5}, {0.075, 24, 8}, {0.22, 18, 6},
        {0.48, 36, 7}, {0.74, 25, 6}, {0.89, 39, 8}
    }) do
        local drift = Instance.new("Frame")
        drift.Name = "SnowDrift" .. i
        drift.Position = UDim2.new(spec[1], 0, 1, -spec[3])
        drift.Size = UDim2.fromOffset(spec[2], spec[3] + 4)
        drift.BackgroundColor3 = SNOW
        drift.BackgroundTransparency = 0.20
        drift.BorderSizePixel = 0
        drift.ZIndex = 103
        drift.Parent = header
        corner(drift, 9)
    end

    textLabel(card, "SectionTitle", "THE HIGHLIGHTS",
        UDim2.fromOffset(20, 99), UDim2.new(0.65, 0, 0, 19),
        Enum.Font.GothamBold, 11, GOLD, 103)
    local count = textLabel(card, "HighlightsCount", "10 UPDATES",
        UDim2.new(0.69, 0, 0, 99), UDim2.new(0.31, -22, 0, 19),
        Enum.Font.Gotham, 10, SOFT_WHITE, 103)
    count.TextXAlignment = Enum.TextXAlignment.Right

    local tableHead = Instance.new("Frame")
    tableHead.Name = "HighlightsHeader"
    tableHead.Position = UDim2.fromOffset(18, 124)
    tableHead.Size = UDim2.new(1, -36, 0, 28)
    tableHead.BackgroundColor3 = Color3.fromRGB(39, 70, 55)
    tableHead.BorderSizePixel = 0
    tableHead.ZIndex = 103
    tableHead.Parent = card
    corner(tableHead, 6)

    local function cell(parentObj, content, xScale, widthScale, font, color, size, z)
        local label = Instance.new("TextLabel")
        label.BackgroundTransparency = 1
        label.Position = UDim2.new(xScale, 10, 0, 0)
        label.Size = UDim2.new(widthScale, -16, 1, 0)
        label.Font = font
        label.Text = content
        label.TextColor3 = color
        label.TextSize = size
        label.TextXAlignment = Enum.TextXAlignment.Left
        label.TextYAlignment = Enum.TextYAlignment.Center
        label.TextWrapped = true
        label.ZIndex = z
        label.Parent = parentObj
        return label
    end
    cell(tableHead, "MENU", 0, 0.27, Enum.Font.GothamBold, GOLD, 10, 104)
    cell(tableHead, "WHAT CHANGED", 0.27, 0.73, Enum.Font.GothamBold, SOFT_WHITE, 10, 104)

    local scroller = Instance.new("ScrollingFrame")
    scroller.Name = "WhatsNewTable"
    scroller.Position = UDim2.fromOffset(18, 160)
    scroller.Size = UDim2.new(1, -36, 1, -228)
    scroller.BackgroundTransparency = 1
    scroller.BorderSizePixel = 0
    scroller.ScrollBarThickness = 3
    scroller.ScrollBarImageColor3 = MISTLETOE
    scroller.ScrollingDirection = Enum.ScrollingDirection.Y
    scroller.AutomaticCanvasSize = Enum.AutomaticSize.Y
    scroller.CanvasSize = UDim2.fromOffset(0, 0)
    scroller.ZIndex = 103
    scroller.Parent = card

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 5)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = scroller

    -- Intentionally short: changes introduced over the life of SatisHub.
    local highlights = {
        {"Design", "Compact interface, clean line icons, S logo"},
        {"Themes", "Ten styles, including Christmas with snowfall"},
        {"Main", "Daily Challenge, Auto Leave, unit tools"},
        {"Summer", "Dedicated Summer Event controls"},
        {"Demon", "Automatic Day and Night stages"},
        {"Halloween", "Tower entry, floor climb and next-floor flow"},
        {"Units", "Random placement, scans and upgrades"},
        {"Misc", "Two x10 banners, Battle Pass, redeem codes"},
        {"Settings", "Anti-AFK, auto-scan and teleport reload"},
        {"Performance", "Reduced lobby scanning and farming stats"},
    }
    for i, item in ipairs(highlights) do
        local row = Instance.new("Frame")
        row.Name = "UpdateRow" .. i
        row.Size = UDim2.new(1, -5, 0, 42)
        row.BackgroundColor3 = i % 2 == 0 and Color3.fromRGB(30, 42, 38) or Color3.fromRGB(23, 45, 37)
        row.BorderSizePixel = 0
        row.LayoutOrder = i
        row.ZIndex = 104
        row.Parent = scroller
        corner(row, 7)

        local stripe = Instance.new("Frame")
        stripe.Name = "SeasonStripe"
        stripe.Size = UDim2.new(0, 3, 1, -10)
        stripe.Position = UDim2.fromOffset(0, 5)
        stripe.BackgroundColor3 = i % 2 == 0 and HOLIDAY_RED or MISTLETOE
        stripe.BorderSizePixel = 0
        stripe.ZIndex = 105
        stripe.Parent = row
        corner(stripe, 3)

        cell(row, item[1], 0, 0.27, Enum.Font.GothamBold, GOLD, 11, 105)
        cell(row, item[2], 0.27, 0.73, Enum.Font.Gotham, SOFT_WHITE, 11, 105)
    end

    local footer = Instance.new("Frame")
    footer.Name = "HolidayFooter"
    footer.Position = UDim2.new(0, 0, 1, -59)
    footer.Size = UDim2.new(1, 0, 0, 59)
    footer.BackgroundColor3 = Color3.fromRGB(12, 39, 33)
    footer.BorderSizePixel = 0
    footer.ZIndex = 102
    footer.Parent = card
    local footerLine = Instance.new("Frame")
    footerLine.Size = UDim2.new(1, 0, 0, 1)
    footerLine.BackgroundColor3 = GOLD
    footerLine.BackgroundTransparency = 0.62
    footerLine.BorderSizePixel = 0
    footerLine.ZIndex = 103
    footerLine.Parent = footer

    local dot = Instance.new("Frame")
    dot.Name = "HolidayStatusDot"
    dot.Position = UDim2.fromOffset(20, 24)
    dot.Size = UDim2.fromOffset(7, 7)
    dot.BackgroundColor3 = Color3.fromRGB(79, 205, 132)
    dot.BorderSizePixel = 0
    dot.ZIndex = 104
    dot.Parent = footer
    corner(dot, 5)

    textLabel(footer, "OneTimeNotice", "HOLIDAY EDITION  •  SHOWN ONCE",
        UDim2.fromOffset(34, 18), UDim2.new(0.53, -32, 0, 20),
        Enum.Font.Gotham, 10, SOFT_WHITE, 104)

    local continue = Instance.new("TextButton")
    continue.Name = "WhatsNewContinue"
    continue.AnchorPoint = Vector2.new(1, 0)
    continue.Position = UDim2.new(1, -18, 0, 11)
    continue.Size = UDim2.new(0.37, 0, 0, 37)
    continue.BackgroundColor3 = HOLIDAY_RED
    continue.TextColor3 = SNOW
    continue.Text = "Continue"
    continue.TextSize = 13
    continue.Font = Enum.Font.GothamBold
    continue.AutoButtonColor = true
    continue.BorderSizePixel = 0
    continue.ZIndex = 105
    continue.Parent = footer
    corner(continue, 8)
    local continueStroke = Instance.new("UIStroke")
    continueStroke.Color = GOLD
    continueStroke.Thickness = 1
    continueStroke.Transparency = 0.65
    continueStroke.Parent = continue

    continue.MouseButton1Click:Connect(function()
        if not alive() then return end
        state.welcomeChangelogSeen = true
        state.welcomeChristmasShown = true
        saveSettings()
        env.SatisHubWhatsNewOpen = false
        overlay:Destroy()
    end)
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
-- One shared icon map for all toggle rows: no extra tables per option.
local optionIconKinds = {
    ["FPS BOOST"] = "fps",
    ["Transparent Background"] = "glass",
    ["Auto Execute On Teleport"] = "portal",
    ["Anti-AFK"] = "afk",
    ["Auto Scan Units (20s)"] = "scan",
    ["Incognito Mode"] = "incognito",
    ["Auto Start"] = "play",
    ["Auto Skip Wave"] = "skip",
    ["Auto Replay"] = "replay",
    ["Auto Leave (Lobby)"] = "leave",
    ["Auto Join Daily Challenge"] = "daily",
    ["Auto Select Card"] = "card",
    ["Random Card (1-3)"] = "random",
    ["Auto Join Event"] = "event",
    ["Auto Day Stage"] = "event",
    ["Auto Night Stage"] = "night",
    ["Random Place Units"] = "place",
    ["Auto Upgrade Units"] = "upgrade",
    ["ESP"] = "esp",
    ["Noclip"] = "noclip",
    ["Auto Enter Tower"] = "enter",
    ["Auto Climb Floor"] = "climb",
    ["Auto Place Near Star"] = "place",
    ["Auto Spin Special Banner x10 (gems)"] = "spin",
    ["Auto Spin Halloween Banner x10 (gems)"] = "halloween",
    ["Auto Collect Battle Pass Rewards"] = "gift",
    ["Auto Redeem All Codes"] = "code",
}

local function makeToggle(parentObj, name, order, onChange, initial)
    local on = false
    local b, stroke, grad = makeButton(parentObj, "", order, true)
    b.Text = ""
    b.Size = UDim2.new(1, -22, 0, 40)
    b.BackgroundColor3 = Color3.fromRGB(32, 35, 44)
    stroke.Color = OFF_STROKE
    stroke.Thickness = 1.1
    grad.Enabled = false

    -- V3.9.22: each action has its own meaningful white line icon.
    -- All icons are pre-rasterized PNG; no emojis, runtime SVG or particles.

    local optionKind = optionIconKinds[name] or "misc"
    local rowSymbol = makeEventThumbnail(b, optionKind, UDim2.fromOffset(14, 10), 20)

    local nameLabel = Instance.new("TextLabel")
    nameLabel.Name = "OptionName"
    nameLabel.BackgroundTransparency = 1
    nameLabel.Position = UDim2.new(0, 44, 0, 0)
    nameLabel.Size = UDim2.new(1, -118, 1, 0)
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
    sub.Name = "SatisSubtitle"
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
miniIcon.ScaleType = Enum.ScaleType.Fit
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
    version.Text = "v3.9.35"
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
-- Halloween climb uses the provided open_arena_portal remote and a chosen floor.
-- Enable this while in the lobby; a finished climb advances to the next floor
-- only after the actual return-to-lobby server transition.
(function()
-- Standalone entry button; Auto Climb also enters the tower automatically,
-- regardless of whether this separate toggle is enabled.
makeToggle(halloweenPage, "Auto Enter Tower", 1, function(v)
    state.autoEnterTower = v
end, state.autoEnterTower)

local climbButton, setClimbEnabled = makeToggle(halloweenPage, "Auto Climb Floor", 2, function(v)
    state.autoClimbFloor = v
    if not v then
        state.climbPhase = "idle"
        state.climbEntryStartedAt = 0
        state.climbHomePlaceId = 0
        state.climbCompletedPlaceId = 0
        state.climbCompletedJobId = ""
        state.climbLobbyPlaceId = 0
        state.climbLobbyJobId = ""
    end
end, state.autoClimbFloor)

local climbFloorRow = Instance.new("Frame")
climbFloorRow.Size = UDim2.new(1, -24, 0, 40)
climbFloorRow.BackgroundTransparency = 1
climbFloorRow.LayoutOrder = 3
climbFloorRow.Parent = halloweenPage

local climbFloorLabel = makeLabel(climbFloorRow, "Starting / next floor", 1)
climbFloorLabel.Size = UDim2.new(1, -112, 1, 0)
climbFloorLabel.TextYAlignment = Enum.TextYAlignment.Center

local climbFloorBox = makeTextBox(climbFloorRow, "Floor", tostring(state.climbFloor or 2))
climbFloorBox.Size = UDim2.fromOffset(82, 32)
climbFloorBox.Position = UDim2.new(1, -88, 0, 4)
climbFloorBox.TextXAlignment = Enum.TextXAlignment.Center
climbFloorBox.LayoutOrder = 2
climbFloorBox.FocusLost:Connect(function()
    local n = tonumber(climbFloorBox.Text)
    if not n or n < 1 then n = tonumber(state.climbFloor) or 2 end
    n = math.max(1, math.floor(n))
    if n ~= state.climbFloor then
        -- A manual change is explicit: restart the climb sequence at this floor.
        state.climbFloor = n
        state.climbPhase = "idle"
        state.climbEntryStartedAt = 0
        state.climbHomePlaceId = 0
        state.climbCompletedPlaceId = 0
        state.climbCompletedJobId = ""
        state.climbLobbyPlaceId = 0
        state.climbLobbyJobId = ""
        saveSettings()
    end
    climbFloorBox.Text = tostring(state.climbFloor)
end)
-- Keep only a reference on the current execution's env; never serialize UI instances.
env.SatisHubClimbUI = { floorBox = climbFloorBox }
end)()

-- Standalone tower placement: map marker detection; no dependence on Random Place Units.
env.SatisHubSetStarPlace = select(2, makeToggle(halloweenPage, "Auto Place Near Star", 4, function(v)
    state.autoPlaceNearStar = v
    if v and state.randomPlace and type(env.SatisHubSetRandomPlace) == "function" then
        env.SatisHubSetRandomPlace(false)
    end
end, state.autoPlaceNearStar))
env.SatisHubStarPlaceStatus = makeLabel(halloweenPage, "Near Star: detecting pre-wave path", 5)
env.SatisHubStarPlaceStatus.TextColor3 = currentPalette.muted
env.SatisHubStarPlaceStatus.TextSize = 11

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

env.SatisHubSetRandomPlace = select(2, makeToggle(mainPage, "Random Place Units", 9, function(v)
    state.randomPlace = v
    if v and state.autoPlaceNearStar and type(env.SatisHubSetStarPlace) == "function" then
        env.SatisHubSetStarPlace(false)
    end
end, state.randomPlace))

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
makeToggle(miscPage, "Auto Spin Halloween Banner x10 (gems)", 2, function(v)
    state.autoSpinHalloweenBanner10 = v
end, state.autoSpinHalloweenBanner10)
makeToggle(miscPage, "Auto Collect Battle Pass Rewards", 3, function(v)
    state.autoCollectBattlePass = v
end, state.autoCollectBattlePass)
makeToggle(miscPage, "Auto Redeem All Codes", 4, function(v)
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

makeText(aboutPage, "SatisHub V3.9.35", 1, 16, WHITE, true)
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
local refreshChristmasDecor -- assigned after the main shell is built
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
    if refreshChristmasDecor then refreshChristmasDecor() end
end

-- Christmas decorations: geometric flakes drawn from UI Frames, not Unicode.
-- This avoids the missing-glyph squares some executor fonts rendered as snow.
-- Frame tweening stays asynchronous and pauses when the menu is hidden.
do
    local snowLayer = Instance.new("Frame")
    snowLayer.Name = "ChristmasSnowfall"
    snowLayer.Position = UDim2.fromScale(0, 0)
    snowLayer.Size = UDim2.fromScale(1, 1)
    snowLayer.BackgroundTransparency = 1
    snowLayer.BorderSizePixel = 0
    snowLayer.Active = false
    snowLayer.ClipsDescendants = true
    snowLayer.ZIndex = 35
    snowLayer.Visible = state.themePreset == "Christmas"
    -- The body shell has no UIListLayout, so it can safely host the overlay.
    -- (The outer frame DOES have UIListLayout and must not host overlays.)
    snowLayer.Parent = animeUI.shell

    -- Separate static header/footer layers provide snow on the whole menu border
    -- without altering layout order or intercepting button input.
    local function edgeLayer(parent, name)
        local layer = Instance.new("Frame")
        layer.Name = name
        layer.Size = UDim2.fromScale(1, 1)
        layer.BackgroundTransparency = 1
        layer.BorderSizePixel = 0
        layer.ClipsDescendants = true
        layer.Active = false
        layer.Visible = state.themePreset == "Christmas"
        layer.ZIndex = 35
        layer.Parent = parent
        return layer
    end
    local headerSnowLayer = edgeLayer(header, "ChristmasHeaderSnow")
    local footerSnowLayer = edgeLayer(userBar, "ChristmasFooterSnow")

    local SNOW_WHITE = Color3.fromRGB(247, 252, 255)
    local decorations = {}
    local function snowCap(parentLayer, name, xs, ys, width, height, transparency)
        local cap = Instance.new("Frame")
        cap.Name = name
        cap.Position = UDim2.new(xs, 0, ys, 0)
        cap.Size = UDim2.fromOffset(width, height)
        cap.BackgroundColor3 = SNOW_WHITE
        cap.BackgroundTransparency = transparency or 0.12
        cap.BorderSizePixel = 0
        cap.Active = false
        cap.ZIndex = 36
        cap.Parent = parentLayer
        corner(cap, math.min(8, height))
        decorations[#decorations + 1] = cap
    end

    -- Small uneven snow banks frame the edges instead of forming a row
    -- of disconnected white rectangles across the title.
    for i, x in ipairs({0.00, 0.075, 0.19, 0.34, 0.49, 0.635, 0.79, 0.925}) do
        snowCap(snowLayer, "TopSnow" .. i, x, 0, 34 + (i % 3) * 11, 5 + (i % 2) * 2, 0.12)
    end
    -- The horizontal seam between the header and menu has a subtle snow line.
    for i, x in ipairs({0.02, 0.245, 0.49, 0.745, 0.92}) do
        snowCap(snowLayer, "HeaderSnow" .. i, x, 0.141, 27 + (i % 2) * 15, 3, 0.36)
    end
    -- Snow collects against both vertical borders, without hiding labels.
    for i, y in ipairs({0.19, 0.335, 0.49, 0.66, 0.80}) do
        snowCap(snowLayer, "LeftSnow" .. i, 0, y, 4 + (i % 2) * 2, 22 + (i % 3) * 7, 0.27)
        snowCap(snowLayer, "RightSnow" .. i, 0.992, y + 0.055, 4 + (i % 2) * 2, 19 + (i % 3) * 7, 0.27)
    end
    for i, x in ipairs({0.00, 0.15, 0.33, 0.52, 0.72, 0.9}) do
        snowCap(snowLayer, "BottomSnow" .. i, x, 0.991, 28 + (i % 3) * 12, 4, 0.31)
    end

    -- Header/footer now receive the same restrained accumulated-snow detail.
    for i, x in ipairs({0.0, 0.125, 0.29, 0.46, 0.63, 0.79}) do
        snowCap(headerSnowLayer, "HeaderTop" .. i, x, 0, 34 + (i % 3) * 12, 4 + (i % 2) * 2, 0.24)
    end
    for i, x in ipairs({0.0, 0.22, 0.44, 0.67, 0.87}) do
        snowCap(headerSnowLayer, "HeaderBottom" .. i, x, 0.965, 30 + (i % 3) * 10, 3, 0.3)
        snowCap(footerSnowLayer, "FooterBottom" .. i, x, 0.955, 33 + (i % 3) * 9, 3, 0.35)
    end

    local function createSnowflake(i)
        local size = 21 + (i % 3) * 3
        local flake = Instance.new("Frame")
        flake.Name = "Snowflake" .. tostring(i)
        flake.Size = UDim2.fromOffset(size, size)
        flake.AnchorPoint = Vector2.new(0.5, 0.5)
        flake.BackgroundTransparency = 1
        flake.BorderSizePixel = 0
        flake.Active = false
        flake.ZIndex = 37
        flake.Visible = false
        flake.Parent = snowLayer
        for _, rotation in ipairs({0, 60, 120}) do
            local branch = Instance.new("Frame")
            branch.Size = UDim2.fromOffset(2, math.floor(size * 0.86))
            branch.AnchorPoint = Vector2.new(0.5, 0.5)
            branch.Position = UDim2.fromScale(0.5, 0.5)
            branch.Rotation = rotation
            branch.BackgroundColor3 = SNOW_WHITE
            branch.BackgroundTransparency = 0.16 + (i % 3) * 0.09
            branch.BorderSizePixel = 0
            branch.ZIndex = 38
            branch.Parent = flake
            corner(branch, 2)
        end
        local center = Instance.new("Frame")
        center.Name = "SnowCenter"
        center.Size = UDim2.fromOffset(4, 4)
        center.AnchorPoint = Vector2.new(0.5, 0.5)
        center.Position = UDim2.fromScale(0.5, 0.5)
        center.BackgroundColor3 = SNOW_WHITE
        center.BackgroundTransparency = 0.1
        center.BorderSizePixel = 0
        center.ZIndex = 39
        center.Parent = flake
        corner(center, 4)
        return flake, size
    end

    -- 12 lightweight tweened flakes; no RenderStepped/Heartbeat listeners.
    for i = 1, 12 do
        local flake, size = createSnowflake(i)
        task.spawn(function()
            task.wait((i - 1) * 0.52)
            while alive() and snowLayer.Parent and flake.Parent do
                if not snowLayer.Visible or not frame.Visible or state.fpsBoost then
                    flake.Visible = false
                    task.wait(0.95)
                else
                    -- Mostly along the edges; occasional flakes in the middle.
                    local x
                    if i % 4 == 0 then
                        x = math.random(26, 74) / 100
                    elseif i % 2 == 0 then
                        x = math.random(80, 97) / 100
                    else
                        x = math.random(3, 20) / 100
                    end
                    local drift = math.random(-8, 8) / 100
                    local duration = math.random(70, 105) / 10
                    flake.Position = UDim2.new(x, 0, 0, -size)
                    flake.Visible = true
                    local tween = TweenService:Create(flake,
                        TweenInfo.new(duration, Enum.EasingStyle.Linear),
                        {Position = UDim2.new(math.clamp(x + drift, 0.02, 0.98), 0, 1, size)})
                    tween:Play()
                    tween.Completed:Wait()
                    flake.Visible = false
                end
            end
        end)
    end

    refreshChristmasDecor = function()
        local winter = state.themePreset == "Christmas"
        snowLayer.Visible = winter
        headerSnowLayer.Visible = winter
        footerSnowLayer.Visible = winter
        for _, piece in ipairs(decorations) do piece.Visible = winter end
        local subtitle = header:FindFirstChild("SatisSubtitle")
        if subtitle then
            subtitle.Text = winter and "CHRISTMAS EDITION" or "Dashboard"
            subtitle.TextColor3 = winter and Color3.fromRGB(194, 225, 203) or currentPalette.muted
        end
        if winter then
            topAccentLine.BackgroundColor3 = Color3.fromRGB(203, 54, 60)
        end
    end
    refreshChristmasDecor()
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
            halloween = {"Halloween Event", "Tower entry and floor progression"},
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
    -- Let the loading splash finish, then show the table on the very first
    -- authenticated manual launch. Teleport auto-execution remains unobstructed.
    if not fromQueue and not state.welcomeChristmasShown then
        task.spawn(function()
            while alive() and gui.Parent and not env.SatisHubStartupFinished do
                task.wait(0.1)
            end
            if alive() and gui.Parent and env.SatisHubStartupFinished then
                task.wait(0.15)
                env.SatisHubShowWhatsNewOnce()
            end
        end)
    end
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
            -- The one-time What's New table appears after loading and unlock.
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
            if not (alive() and (state.randomPlace or state.autoPlaceNearStar)) then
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

-- ===== Halloween: cached placement near the pre-wave red path =====
-- In this arena the glowing paths are temporary: the pre-wave decals/parts
-- disappear when the fight begins. Capture WORLD POSITIONS before that happens.
-- Each new Roblox server/floor must capture its own geometry. No permanent map
-- coordinates, loops over hidden UI, or random fallback across the map.
do
    local snapshot, firstAnchor, scanAt, retryAt, unitScanAt = nil, nil, -100, 0, -100
    local placed, candidateIndex, lastLog = 0, 0, -100
    local wasOn = false
    local sessionKey
    local function status(message)
        local label = env.SatisHubStarPlaceStatus
        if label and label.Parent then label.Text = "Near Star: " .. message end
    end
    local function note(message)
        status(message)
        if os.clock() - lastLog > 10 then
            print("[SatisHub Near Star] " .. message)
            lastLog = os.clock()
        end
    end
    local function redColor(c)
        return c.R >= 0.62 and c.R > c.G * 1.28 and c.R > c.B * 1.15
    end
    local function namedPath(n)
        return n:find("path", 1, true) or n:find("lane", 1, true)
            or n:find("route", 1, true) or n:find("track", 1, true)
            or n:find("strip", 1, true) or n:find("line", 1, true)
    end
    local function addLane(lanes, pos, direction, red, source, anchor)
        if flatDist(pos, anchor) < 6 or flatDist(pos, anchor) > 125 then return end
        local tangent = Vector3.new(direction.X, 0, direction.Z)
        if tangent.Magnitude < 0.05 then tangent = Vector3.new(1, 0, 0) end
        for _, lane in ipairs(lanes) do
            if flatDist(lane.pos, pos) < 2.5 then return end
        end
        if #lanes < 230 then
            lanes[#lanes + 1] = {
                pos = pos, tangent = tangent.Unit, red = red,
                source = source,
            }
        end
    end

    local function findEarlySnapshot(anchor)
        -- No _UNITS dependency here: the _UNITS folder may appear only after
        -- the red lane has already been hidden by the game.
        local lanes, stars = {}, {}
        local excluded = {}
        local units = getUnitsFolder()
        if units then excluded[units] = true end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then excluded[plr.Character] = true end
        end
        local queue, index, seen = {workspace}, 1, 0
        while index <= #queue and seen < 10000 and alive() and state.autoPlaceNearStar do
            local obj = queue[index]
            index = index + 1
            seen = seen + 1
            if obj:IsA("BasePart") then
                local n, color = obj.Name:lower(), obj.Color
                local red = redColor(color)
                local path = namedPath(n)
                local visible = obj.Transparency < 0.85
                local gold = color.R > .70 and color.G > .53 and color.B < .46
                if visible and (gold or n:find("star", 1, true) or n:find("goal", 1, true))
                    and flatDist(obj.Position, anchor) < 80 and #stars < 50 then
                    stars[#stars + 1] = obj.Position
                end
                if obj.Size.Magnitude > 2 and
                    ((red and (visible or path) and (obj.Material == Enum.Material.Neon or path))
                    or (path and (visible or obj.Transparency < 1))) then
                    local tangent = (obj.Size.X >= obj.Size.Z) and obj.CFrame.RightVector
                        or obj.CFrame.LookVector
                    addLane(lanes, obj.Position, tangent, red, obj, anchor)
                end
            elseif obj:IsA("Beam") and obj.Enabled then
                -- In some floors the glowing route is rendered as Beams,
                -- not as neon BaseParts. Cache attachment world positions.
                local a, b = obj.Attachment0, obj.Attachment1
                if a and b and a.Parent and b.Parent then
                    local p0, p1 = a.WorldPosition, b.WorldPosition
                    local cp = obj.Color.Keypoints
                    local isRed = #cp > 0 and redColor(cp[1].Value)
                    if isRed or namedPath(obj.Name:lower()) then
                        addLane(lanes, (p0 + p1) * .5, p1 - p0, isRed, obj, anchor)
                    end
                end
            end
            if not excluded[obj] and obj ~= workspace.CurrentCamera and
                not obj:IsA("Terrain") then
                for _, child in ipairs(obj:GetChildren()) do
                    if not excluded[child] then queue[#queue + 1] = child end
                end
            end
            if seen % 250 == 0 then task.wait() end
        end
        if not alive() or not state.autoPlaceNearStar then return nil end
        -- Yellow spawn-star is often UI/particles, not a 3D BasePart.
        -- Use the saved player spawn position as the anchor if so.
        local starPos = anchor
        for _, pos in ipairs(stars) do
            if flatDist(pos, anchor) < 17 then starPos = pos; break end
        end
        table.sort(lanes, function(a, b)
            local as = (a.red and 18 or 0) - math.abs(flatDist(a.pos, starPos) - 30) * .28
            local bs = (b.red and 18 or 0) - math.abs(flatDist(b.pos, starPos) - 30) * .28
            return as > bs
        end)
        if #lanes == 0 then return nil end
        -- Cache GROUND POSITIONS, not Part references: the colored line may
        -- be destroyed, faded out, or moved when the wave starts.
        local ignores = {}
        if units then ignores[#ignores + 1] = units end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then ignores[#ignores + 1] = plr.Character end
        end
        for _, lane in ipairs(lanes) do
            if lane.source and lane.source:IsA("BasePart") then
                ignores[#ignores + 1] = lane.source
            end
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignores
        local positions = {}
        for i = 1, math.min(35, #lanes) do
            local lane = lanes[i]
            local normal = Vector3.new(-lane.tangent.Z, 0, lane.tangent.X)
            for _, forward in ipairs({-4, 0, 4}) do
                for _, side in ipairs({-12, -9, -6, 6, 9, 12}) do
                    local probe = lane.pos + lane.tangent * forward + normal * side
                    if flatDist(probe, starPos) >= 8 and flatDist(probe, starPos) <= 68 then
                        -- Cast near lane height; raycasts from +100 hit roofs,
                        -- rocks and elevated decor rather than buildable floor.
                        local hit = workspace:Raycast(probe + Vector3.new(0, 14, 0),
                            Vector3.new(0, -34, 0), params)
                        if hit and hit.Normal.Y >= .90 and hit.Instance and
                            (hit.Instance:IsA("Terrain") or hit.Instance.CanCollide) and
                            math.abs(hit.Position.Y - lane.pos.Y) < 6 and
                            farFrom(positions, hit.Position, MIN_SPACING + 1) then
                            positions[#positions + 1] = hit.Position
                        end
                    end
                end
            end
            if i % 8 == 0 then task.wait() end
            if #positions >= 75 then break end
        end
        if #positions == 0 then return nil end
        return {
            places = positions,
            anchor = starPos,
            placeId = game.PlaceId,
            jobId = tostring(game.JobId or ""),
        }
    end

    local function chooseCachedPlace()
        if not snapshot or #snapshot.places == 0 then return nil end
        local occupied = {}
        local folder = getUnitsFolder()
        if folder then
            for _, unit in ipairs(folder:GetChildren()) do
                local pos = unitGroundPosition(unit)
                if pos then occupied[#occupied + 1] = pos end
            end
        end
        local ignores = {}
        if folder then ignores[#ignores + 1] = folder end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr.Character then ignores[#ignores + 1] = plr.Character end
        end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = ignores
        for _ = 1, #snapshot.places do
            candidateIndex = (candidateIndex % #snapshot.places) + 1
            local pos = snapshot.places[candidateIndex]
            if farFrom(occupied, pos, MIN_SPACING + 0.5) and not isBad(pos) then
                local hit = workspace:Raycast(pos + Vector3.new(0, 6, 0),
                    Vector3.new(0, -12, 0), params)
                if hit and hit.Normal.Y >= .90 and
                    math.abs(hit.Position.Y - pos.Y) <= 3 and
                    (hit.Instance:IsA("Terrain") or hit.Instance.CanCollide) then
                    return hit.Position
                end
            end
        end
        return nil
    end

    task.spawn(function()
        while alive() do
            local origin = tonumber(state.climbLobbyPlaceId) or 0
            local inLobby = origin > 0 and tonumber(game.PlaceId) == origin and
                tostring(game.JobId or "") == tostring(state.climbLobbyJobId or "")
            local key = tostring(game.PlaceId) .. ":" .. tostring(game.JobId) .. ":" .. tostring(state.climbFloor or 0)
            if not state.autoPlaceNearStar then
                if wasOn then snapshot, firstAnchor, placed = nil, nil, 0 end
                wasOn = false
                status("OFF")
                task.wait(2)
            elseif inLobby then
                -- Never cache red decorations from the tower lobby itself.
                status("waiting for next floor")
                snapshot, firstAnchor, placed = nil, nil, 0
                wasOn = true
                sessionKey = key
                task.wait(2)
            else
                if not wasOn or sessionKey ~= key then
                    snapshot, firstAnchor, placed, candidateIndex = nil, nil, 0, 0
                    scanAt, retryAt, unitScanAt = -100, 0, -100
                    sessionKey = key
                end
                wasOn = true
                local char = Players.LocalPlayer.Character
                local root = char and char:FindFirstChild("HumanoidRootPart")
                if not firstAnchor and root then firstAnchor = root.Position end

                -- IMPORTANT: scan *before* _UNITS exists or before Wave 1 starts.
                if not snapshot and firstAnchor and os.clock() >= scanAt then
                    scanAt = os.clock() + 16
                    status("saving pre-wave path...")
                    snapshot = findEarlySnapshot(firstAnchor)
                    if snapshot then
                        print("[SatisHub Near Star] Cached " .. #snapshot.places ..
                            " ground spots before the red line disappears")
                    else
                        note("red path not located yet; next scan in 16s")
                    end
                end
                if not snapshot then
                    task.wait(2)
                elseif placed >= 6 then
                    status("6 units placed on this floor")
                    task.wait(4)
                elseif not getUnitsFolder() then
                    status("path saved; waiting for unit folder")
                    task.wait(1.5)
                elseif matchEnding then
                    status("match ending")
                    task.wait(2)
                elseif os.clock() < retryAt then
                    task.wait(.8)
                else
                    local ids = collectUnitIds()
                    if #ids == 0 and os.clock() >= unitScanAt then
                        unitScanAt = os.clock() + 25
                        scanUnitIds(false)
                        ids = collectUnitIds()
                    end
                    if #ids == 0 then
                        note("no unit IDs found; use Scan Units / set IDs in Main")
                        retryAt = os.clock() + 8
                    else
                        local pos = chooseCachedPlace()
                        local id = pos and pickId(ids)
                        if not pos then
                            note("no valid ground left near saved red path")
                            retryAt = os.clock() + 10
                        elseif not id then
                            note("unit IDs on cooldown or at limit")
                            retryAt = os.clock() + 5
                        else
                            local ok, reason = tryPlace(id, pos)
                            if ok then
                                placed = placed + 1
                                goodSpots[#goodSpots+1] = pos
                                if #goodSpots > 30 then table.remove(goodSpots, 1) end
                                status(("placed %d/6 by cached red path"):format(placed))
                                retryAt = os.clock() + 2.5
                            else
                                note("placement failed: " .. tostring(reason))
                                -- Failed placement does not prove that the
                                -- location is invalid: money or unit cap may
                                -- be the reason. Cool down requests, rotate IDs.
                                idRetryAfter[id] = os.clock() + 10
                                retryAt = os.clock() + 7
                            end
                        end
                    end
                    task.wait(.5)
                end
            end
        end
    end)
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
        local enabled = state.autoJoinEvent and not state.autoClimbFloor and
            not state.autoDayStage and not state.autoNightStage and not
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
        if not state.autoClimbFloor and not (state.autoJoinDailyChallenge and dailyChallenge.canJoin()) then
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

-- Halloween tower / Auto Climb Floor.
-- Order when Auto Climb is ON:
--   arena_lobby_enter(nil, false) -> wait for tower entry + settling
--   -> open_arena_portal({Hard, climb, floor}) -> wait for portal settling
--   -> request_start_game("_lobbytemplateportal2")
-- Only request_start_game repeats while waiting. The entry and open-portal
-- steps run ONCE per selected floor; failures require a manual re-arm.
-- Never interpret a successful request as a completed floor: game_finished
-- followed by a return to the original lobby is still required to advance.
-- InvokeServer(nil, false) must be called directly: the generic invokeRet
-- wraps varargs in an array, which cannot reliably preserve a leading nil.
local function enterHalloweenTower()
    local remote = c2s and c2s:FindFirstChild("arena_lobby_enter")
    if not remote or not remote:IsA("RemoteFunction") then
        return false, "arena_lobby_enter RemoteFunction unavailable"
    end
    return pcall(function()
        return remote:InvokeServer(nil, false)
    end)
end

task.spawn(function()
    local busy = false
    local retryAt = 0
    local lastFloor = nil
    local standaloneBusy = false
    local standaloneEnteredThisServer = false
    local standaloneRetryAt = 0
    local standaloneWasEnabled = false
    local portalTeleporting = false
    local portalTeleportSince = 0
    local climbSequenceId = 0

    -- Track the actual teleport state, not just the remote's response.
    -- An unsuccessful teleport must re-arm Start retries in the same lobby.
    pcall(function()
        Players.LocalPlayer.OnTeleport:Connect(function(teleportState)
            if teleportState == Enum.TeleportState.Started or
                teleportState == Enum.TeleportState.InProgress then
                portalTeleporting = true
                portalTeleportSince = os.clock()
            elseif teleportState == Enum.TeleportState.Failed then
                portalTeleporting = false
                portalTeleportSince = 0
                if alive() and state.autoClimbFloor and state.climbPhase == "requested" then
                    print("[SatisHub] Tower teleport failed; retrying portal Start")
                end
            end
        end)
    end)

    -- Directly invoke exactly the request_start_game remote shown by Cobalt.
    -- This is distinct from vote_start or any other Start event.
    local function invokeExactPortalStart()
        local ep = ReplicatedStorage:FindFirstChild("endpoints")
        local remotes = ep and ep:FindFirstChild("client_to_server")
        local event = remotes and remotes:FindFirstChild("request_start_game")
        if not event or not event:IsA("RemoteFunction") then
            return false, "request_start_game RemoteFunction unavailable"
        end
        return pcall(function()
            return event:InvokeServer("_lobbytemplateportal2")
        end)
    end

    -- Only request_start_game is retried here. Entry and open_arena_portal
    -- still run exactly once per floor. If InvokeServer hangs, cancel its
    -- client-side wait before scheduling the next attempt; do not spawn an
    -- unlimited number of concurrent requests. The server may rate-limit.
    local function retryPortalStart(floor, sourcePlace, sourceJob, sequenceId)
        local attempts = 0
        local function shouldTry()
            return alive() and state.autoClimbFloor and not portalTeleporting and
                state.climbPhase == "requested" and sequenceId == climbSequenceId and
                tonumber(game.PlaceId) == sourcePlace and
                tostring(game.JobId or "") == sourceJob and
                math.max(1, math.floor(tonumber(state.climbFloor) or 2)) == floor
        end

        while shouldTry() do
            attempts = attempts + 1
            local startedAt = os.clock()
            local finished, okStart, response = false, false, nil
            print("[SatisHub] Requesting portal Start #" .. attempts ..
                " (request_start_game / _lobbytemplateportal2)")

            -- RemoteFunction:InvokeServer can yield indefinitely if its server
            -- callback never responds. A yield here previously stopped *all*
            -- subsequent retries without any visible error.
            local callThread = task.spawn(function()
                okStart, response = invokeExactPortalStart()
                finished = true
            end)
            while shouldTry() and not finished and os.clock() - startedAt < 8 do
                task.wait(0.1)
            end

            if not finished then
                if type(task.cancel) == "function" then
                    pcall(task.cancel, callThread)
                end
                if shouldTry() then
                    warn("[SatisHub] Tower Start #" .. attempts ..
                         " timed out waiting for the server; retrying after cooldown")
                    task.wait(10)
                end
            else
                local delaySeconds = 2
                if not okStart or response == false then
                    delaySeconds = 10
                    warn("[SatisHub] Tower Start #" .. attempts ..
                         " rejected/failed: " .. tostring(response) .. "; cooldown 10s")
                else
                    -- A successful pcall only means InvokeServer returned;
                    -- teleport confirmation must come from OnTeleport.
                    print("[SatisHub] Tower Start #" .. attempts ..
                          " returned; waiting for confirmed teleport")
                end
                -- 2 seconds after each completed successful request, longer on
                -- failures to avoid the game's 'requests too quickly' warning.
                local nextAt = os.clock() + delaySeconds
                while shouldTry() and os.clock() < nextAt do
                    task.wait(0.15)
                end
            end
        end
        if alive() and state.autoClimbFloor and not portalTeleporting and
           state.climbPhase == "requested" and sequenceId == climbSequenceId then
            warn("[SatisHub] Tower portal retry loop stopped: lobby/floor changed; " ..
                 "will resume when in the matching lobby")
        end
        busy = false
    end

    task.spawn(function()
        local eps = ReplicatedStorage:WaitForChild("endpoints", 25)
        local s2cFolder = eps and eps:WaitForChild("server_to_client", 25)
        local finished = s2cFolder and s2cFolder:WaitForChild("game_finished", 25)
        if finished and finished:IsA("RemoteEvent") then
            finished.OnClientEvent:Connect(function()
                if not alive() or not state.autoClimbFloor then return end
                local inArena = state.climbPhase == "in_run" or
                    (state.climbPhase == "requested" and
                     (tonumber(game.PlaceId) ~= tonumber(state.climbLobbyPlaceId) or
                      tostring(game.JobId) ~= tostring(state.climbLobbyJobId)))
                if inArena then
                    state.climbPhase = "completed"
                    state.climbCompletedPlaceId = tonumber(game.PlaceId) or 0
                    state.climbCompletedJobId = tostring(game.JobId or "")
                    saveSettings()
                    print("[SatisHub] Halloween climb: floor completed; awaiting return to lobby")
                end
            end)
        else
            warn("[SatisHub] Halloween climb: game_finished signal missing; floor will not auto-increment")
        end
    end)

    while alive() do
        -- Some executors/games never send TeleportState.Failed after a stalled
        -- attempt. If still in the exact source lobby after 30s, allow another
        -- Start attempt. This does not re-enter or reopen the tower.
        if portalTeleporting and portalTeleportSince > 0 and
            os.clock() - portalTeleportSince >= 30 and
            tonumber(game.PlaceId) == tonumber(state.climbLobbyPlaceId) and
            tostring(game.JobId or "") == tostring(state.climbLobbyJobId or "") then
            portalTeleporting = false
            portalTeleportSince = 0
            warn("[SatisHub] Portal teleport not completed after 30s; resuming Start retries")
        end

        -- Auto Enter Tower works on its own. If Auto Climb Floor is enabled,
        -- its sequence handles the entry instead, avoiding duplicate calls.
        local standaloneEnabled = state.autoEnterTower and not state.autoClimbFloor
        if not state.autoEnterTower then
            -- User explicitly turned the standalone option off: re-arm it.
            standaloneWasEnabled = false
            standaloneEnteredThisServer = false
            standaloneRetryAt = 0
        elseif not standaloneEnabled then
            -- Auto Climb took ownership. Preserve any pending/successful
            -- standalone entry so we do not call arena_lobby_enter twice.
            standaloneWasEnabled = false
        else
            if not standaloneWasEnabled then
                standaloneWasEnabled = true
                standaloneEnteredThisServer = false
            end
            if not standaloneBusy and not standaloneEnteredThisServer and
                not matchEnding and os.clock() >= standaloneRetryAt then
                standaloneBusy = true
                task.spawn(function()
                    local ok, response = enterHalloweenTower()
                    if not alive() then return end
                    standaloneBusy = false
                    -- Track the reply even if Auto Climb was enabled while
                    -- this request was waiting: it must reuse the entry.
                    if ok and response ~= false then
                        standaloneEnteredThisServer = true
                        print("[SatisHub] Auto Enter Tower acknowledged")
                    elseif state.autoEnterTower then
                        standaloneRetryAt = os.clock() + 25
                        warn("[SatisHub] Auto Enter Tower failed: " .. tostring(response))
                    end
                end)
            end
        end

        -- One ordered setup for every floor. The old flow issued
        -- open_arena_portal immediately after arena_lobby_enter returned;
        -- the tower may still be loading at that moment. It also wrote the
        -- same saved phase for entry, portal creation and Start retries.
        -- Keep the three phases distinct so we never skip a slow entry.
        if not state.autoClimbFloor then
            climbSequenceId = climbSequenceId + 1
            portalTeleporting = false
            portalTeleportSince = 0
            busy = false
            lastFloor = nil
        else
            local floor = math.max(1, math.floor(tonumber(state.climbFloor) or 2))
            local box = env.SatisHubClimbUI and env.SatisHubClimbUI.floorBox
            if lastFloor ~= floor and box and box.Parent and not box:IsFocused() then
                box.Text = tostring(floor)
            end
            lastFloor = floor
            local phase = tostring(state.climbPhase or "idle")
            local origin = tonumber(state.climbLobbyPlaceId) or 0
            local here = tonumber(game.PlaceId) or 0
            local job = tostring(game.JobId or "")
            local sameLobby = origin == here and job == tostring(state.climbLobbyJobId or "")

            -- Called only for a new floor, or after a resumed entry across a
            -- script reload. It NEVER calls arena_lobby_enter or
            -- open_arena_portal repeatedly on a timer.
            local function setupFloor(id, targetFloor, freshEntry)
                local function stillCurrent(expected)
                    return alive() and state.autoClimbFloor and
                        id == climbSequenceId and
                        math.max(1, math.floor(tonumber(state.climbFloor) or 2)) == targetFloor and
                        (not expected or state.climbPhase == expected)
                end
                local function failStep(step, reason)
                    if not stillCurrent() then return end
                    state.climbPhase = "error"
                    saveSettings()
                    busy = false
                    warn("[SatisHub] Tower floor " .. targetFloor .. ": " .. step ..
                        " failed: " .. tostring(reason) ..
                        ". No automatic retry of Enter/Open. Toggle Auto Climb Floor OFF/ON to retry.")
                end

                if freshEntry and standaloneBusy then
                    print("[SatisHub] Tower: waiting for an existing Auto Enter request; no duplicates")
                    local untilAt = os.clock() + 35
                    while stillCurrent("entering") and standaloneBusy and os.clock() < untilAt do
                        task.wait(0.25)
                    end
                    if not stillCurrent("entering") then busy = false; return end
                    if standaloneBusy or not standaloneEnteredThisServer then
                        failStep("arena_lobby_enter", "previous Auto Enter not confirmed")
                        return
                    end
                end
                local entryWasSent = freshEntry and not standaloneEnteredThisServer
                if entryWasSent then
                    print("[SatisHub] Tower floor " .. targetFloor .. ": entering tower (one request)")
                    -- An InvokeServer may yield while the tower initializes.
                    -- Wait for the reply, with a watchdog so the script cannot
                    -- stay stuck forever. A timeout does NOT send it again.
                    local done, okEnter, response = false, false, nil
                    task.spawn(function()
                        okEnter, response = enterHalloweenTower()
                        done = true
                    end)
                    local deadline = os.clock() + 35
                    while stillCurrent("entering") and not done and os.clock() < deadline do
                        task.wait(0.25)
                    end
                    if not stillCurrent("entering") then busy = false; return end
                    if not done then
                        failStep("arena_lobby_enter", "no server reply within 35 seconds")
                        return
                    end
                    if not okEnter or response == false then
                        failStep("arena_lobby_enter", response)
                        return
                    end
                    print("[SatisHub] Tower floor " .. targetFloor ..
                        ": entry acknowledged; letting the tower finish loading")
                elseif freshEntry then
                    print("[SatisHub] Tower: standalone Auto Enter already succeeded; not sending Enter twice")
                else
                    print("[SatisHub] Tower: continuing earlier entry without sending Enter again")
                end

                -- Give Roblox time to finish loading the tower after the
                -- response. The post-reply delay is longer for slow entries;
                -- if resuming after a reload, use the saved entry timestamp.
                local entryDelay = 7
                local startedAt = tonumber(state.climbEntryStartedAt) or os.time()
                local remaining = freshEntry and entryDelay or
                    math.max(3, entryDelay - (os.time() - startedAt))
                local readyAt = os.clock() + remaining
                while stillCurrent("entering") and os.clock() < readyAt do
                    task.wait(0.2)
                end
                if not stillCurrent("entering") then busy = false; return end

                -- Portal setup is a second, independent one-shot request.
                state.climbPhase = "opening"
                saveSettings()
                print("[SatisHub] Tower floor " .. targetFloor .. ": opening portal (one request)")
                local openDone, okPortal, portalResponse = false, false, nil
                task.spawn(function()
                    okPortal, portalResponse = invokeRet("open_arena_portal", {
                        difficulty = "Hard", mode = "climb", floor = targetFloor
                    })
                    openDone = true
                end)
                local openDeadline = os.clock() + 25
                while stillCurrent("opening") and not openDone and os.clock() < openDeadline do
                    task.wait(0.25)
                end
                if not stillCurrent("opening") then busy = false; return end
                if not openDone then
                    failStep("open_arena_portal", "no server reply within 25 seconds")
                    return
                end
                if not okPortal or portalResponse == false then
                    failStep("open_arena_portal", portalResponse)
                    return
                end

                -- Only NOW is the portal ready for Start requests. On a
                -- script reload, this distinct checkpoint resumes Start only.
                state.climbPhase = "requested"
                saveSettings()
                print("[SatisHub] Tower: portal requested; waiting 3s before Start")
                local portalReadyAt = os.clock() + 3
                while stillCurrent("requested") and os.clock() < portalReadyAt do
                    task.wait(0.2)
                end
                if not stillCurrent("requested") then busy = false; return end
                retryPortalStart(targetFloor, tonumber(state.climbLobbyPlaceId) or 0,
                    tostring(state.climbLobbyJobId or ""), id)
            end

            if phase == "idle" and (origin == 0 or here == origin)
                and not busy and not matchEnding and not portalTeleporting then
                busy = true
                climbSequenceId = climbSequenceId + 1
                local id = climbSequenceId
                state.climbHomePlaceId = here
                state.climbLobbyPlaceId = here
                state.climbLobbyJobId = job
                state.climbPhase = "entering"
                state.climbEntryStartedAt = os.time()
                saveSettings()
                task.spawn(function()
                    setupFloor(id, floor, true)
                end)

            elseif phase == "entering" and not busy and not matchEnding and
                not portalTeleporting and sameLobby then
                -- Saved during tower entry and the script was reloaded.
                -- Never issue a second arena_lobby_enter for that floor.
                busy = true
                climbSequenceId = climbSequenceId + 1
                local id = climbSequenceId
                task.spawn(function()
                    setupFloor(id, floor, false)
                end)

            elseif phase == "opening" and not busy and not matchEnding and
                not portalTeleporting and sameLobby then
                -- We already attempted Open. On script reload, do not send
                -- it a second time: attempt Start, or let the user re-arm.
                busy = true
                climbSequenceId = climbSequenceId + 1
                local id = climbSequenceId
                state.climbPhase = "requested"
                saveSettings()
                task.spawn(function()
                    task.wait(3)
                    if alive() and state.climbPhase == "requested" and id == climbSequenceId then
                        retryPortalStart(floor, here, job, id)
                    else
                        busy = false
                    end
                end)

            elseif phase == "requested" and not busy and not portalTeleporting and sameLobby then
                -- Recover an interrupted Start loop without repeating Enter/Open.
                busy = true
                climbSequenceId = climbSequenceId + 1
                local id = climbSequenceId
                task.spawn(function()
                    retryPortalStart(floor, here, job, id)
                end)
            end
        end
        task.wait(1.5)
    end
end)

-- Auto Redeem All Codes: try each displayed code once on activation.
-- Do NOT use previously persisted redeemedCodes to skip attempts: a successful
-- Lua pcall only means the remote returned, not that the server redeemed the code.
-- A fresh server execution also gets a fresh pass; server ignores duplicates.
local redeemableCodes = {
    "HEAVENSSTADIUM", "MATCHMAKINGFIX1226", "SORRY4SHUTDOWN",
    "NIGHTMAREARENA", "SWORDSMITH", "2MILLIONFAVES",
    "CELESTIALCOMPASSU21", "SUMMERCOMEBACK", "AACOMEBACK",
}
task.spawn(function()
    local ranThisActivation = false
    while alive() do
        if not state.autoRedeemAllCodes then
            ranThisActivation = false
        elseif not ranThisActivation then
            local redeemRemote = c2s and c2s:FindFirstChild("redeem_code")
            if redeemRemote then
                ranThisActivation = true
                for _, code in ipairs(redeemableCodes) do
                    if not alive() or not state.autoRedeemAllCodes then break end
                    local ok, response = invokeRet("redeem_code", code)
                    if not ok then
                        warn("[SatisHub] Redeem " .. code .. " failed: " .. tostring(response))
                    else
                        print("[SatisHub] Redeem attempted: " .. code)
                    end
                    task.wait(1.5) -- avoid rapid-fire requests
                end
            end
        end
        task.wait(2)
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

-- Misc / Automatic 10x banner spins. Both use the same buy_from_banner remote:
-- Special:   InvokeServer("EventClover",  "gems10")
-- Halloween: InvokeServer("Halloween2026", "gems10")
-- These spend gems. A shared queue prevents simultaneous purchase attempts.
-- 5s after a successful spin; 20s on a rejected/error result.
task.spawn(function()
    local nextRequestAt = 0
    local nextBanner = 1
    local busy = false
    local pendingSince = 0
    local serial = 0
    while alive() do
        local special = state.autoSpinSpecialBanner10 == true
        local halloween = state.autoSpinHalloweenBanner10 == true
        if not special and not halloween then
            nextRequestAt = 0
        else
            if busy and os.clock() - pendingSince >= 90 then
                -- Executor/server may never return from a hung RemoteFunction.
                -- Invalidate its late response and retry only after cooldown.
                serial = serial + 1
                busy = false
                nextRequestAt = os.clock() + 20
                warn("[SatisHub] Banner request timed out; cooldown started")
            end
            if not busy and os.clock() >= nextRequestAt then
                local bannerId
                if special and halloween then
                    bannerId = nextBanner == 1 and "EventClover" or "Halloween2026"
                    nextBanner = 3 - nextBanner -- alternate when both enabled
                elseif special then
                    bannerId = "EventClover"
                else
                    bannerId = "Halloween2026"
                end
                busy = true
                pendingSince = os.clock()
                serial = serial + 1
                local thisSerial = serial
                nextRequestAt = pendingSince + 5
                task.spawn(function()
                    local ok, response = invokeRet("buy_from_banner", bannerId, "gems10")
                    if not alive() or thisSerial ~= serial then return end
                    busy = false
                    if not ok or response == false then
                        nextRequestAt = os.clock() + 20
                        warn("[SatisHub] " .. bannerId .. " x10 request failed: " .. tostring(response))
                    else
                        nextRequestAt = os.clock() + 5
                    end
                end)
            end
        end
        task.wait(1)
    end
end)

-- Daily Challenge: send exactly one matchmaking request for each activation.
-- Do not issue requests while the match is ending; Daily Challenge has priority over Event.
local function runDailyChallengeJoin()
    local requested = false
    while alive() do
        if not state.autoJoinDailyChallenge then
            requested = false
        elseif not dailyChallenge.canJoin() or state.autoClimbFloor then
            requested = false -- Another mode has priority; do not queue both.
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
		logo.ScaleType = Enum.ScaleType.Fit
		logo.LayoutOrder = 1
		logo.Parent = card
		corner(logo, 32)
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
    env.SatisHubStartupFinished = true
	-- Start minimized after loading, except when the user must enter the key.
    if keyPage.Visible then
        frame.Visible = true
        miniIcon.Visible = false
    else
        setMinimized(true)
    end
end)
