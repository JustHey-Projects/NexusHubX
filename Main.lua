-- Vanta loader: https://getvanta.vip/loader.lua
--
--   script_key = "your key"   -- optional
--   loadstring(game:HttpGet("https://getvanta.vip/loader.lua"))(script_key)
--
-- A valid key (the one passed in, else the one saved by the key system) starts the script straight away.
-- No key, or only keys that are not valid, opens the Vanta key system.
-- The site only says whether a key would be accepted; FlowAuth still checks it when the script starts.

local passedKey = ...

local SITE = "https://getvanta.vip"
local FLOW_LOADER = "https://flowauth.net/v1/loaders/VantaHub.lua"
local KEY_SYSTEM = SITE .. "/keysystem.lua"
local SAVE_FILE = "VantaKey_Save.txt"

local HttpService = game:GetService("HttpService")
local genv = (type(getgenv) == "function" and getgenv()) or _G

local REASONS = {
    format = "That is not a valid Vanta key.",
    not_found = "This key does not exist.",
    expired = "This key has expired.",
    revoked = "This key was revoked.",
    blacklisted = "This key was blacklisted.",
    consumed = "This key was already used up.",
    paused = "This key is paused.",
    not_linked = "This key is not linked to a Discord account. Redeem it at getvanta.vip/dashboard."
}

-- A saved key is only deleted when it can never work again; an unlinked or paused key can still be fixed.
local KEEP_SAVED = {not_linked = true, paused = true}

local function clean(value)
    if type(value) ~= "string" then
        return nil
    end
    local quoted = value:match("script_key%s*=%s*[\"']([^\"']+)[\"']")
    value = (quoted or value):gsub("[%c%s]", ""):gsub(";+$", "")
    if value == "" then
        return nil
    end
    return value
end

-- FlowAuth reads script_key from the calling script's own globals before getgenv(). A player who wrote
-- script_key = "..." at the top of their script has a copy there, so that copy must be set too, or FlowAuth
-- keeps checking the player's (possibly invalid) key instead of the one handed to it.
local function setScriptKey(value)
    pcall(function() script_key = value end)
    pcall(function() genv.script_key = value end)
    pcall(function() _G.script_key = value end)
    pcall(function() shared.script_key = value end)
end

local hasFiles = type(isfile) == "function" and type(readfile) == "function" and type(writefile) == "function"

local function readSaved()
    if not hasFiles then
        return nil
    end
    local ok, value = pcall(function()
        return isfile(SAVE_FILE) and readfile(SAVE_FILE) or nil
    end)
    return ok and value or nil
end

local function writeSaved(key)
    if hasFiles then
        pcall(writefile, SAVE_FILE, key)
    end
end

local function clearSaved()
    if hasFiles and type(delfile) == "function" then
        pcall(function()
            if isfile(SAVE_FILE) then
                delfile(SAVE_FILE)
            end
        end)
    end
end

local requestFn = nil
pcall(function()
    requestFn = (type(request) == "function" and request)
        or (type(http_request) == "function" and http_request)
        or (type(syn) == "table" and type(syn.request) == "function" and syn.request)
        or (type(http) == "table" and type(http.request) == "function" and http.request)
        or nil
end)

-- true / false, or nil when the site could not answer (FlowAuth then decides on its own).
local function checkKey(key)
    if not requestFn then
        return nil
    end
    local ok, response = pcall(requestFn, {
        Url = SITE .. "/api/key/check",
        Method = "POST",
        Headers = {["Content-Type"] = "application/json", ["x-vanta-client"] = "VantaLoader-v1"},
        Body = HttpService:JSONEncode({key = key})
    })
    if not ok or type(response) ~= "table" or response.StatusCode ~= 200 or type(response.Body) ~= "string" then
        return nil
    end
    local decoded, data = pcall(function()
        return HttpService:JSONDecode(response.Body)
    end)
    if not decoded or type(data) ~= "table" or data.ok ~= true then
        return nil
    end
    return data.valid == true, data.reason
end

-- Runs the FlowAuth loader with the key. Returns ok, FlowAuth error code, message.
local function runFlowAuth(key)
    setScriptKey(key)
    local ok, err = pcall(function()
        local source = game:HttpGet(FLOW_LOADER)
        local fn, compileError = loadstring(source)
        if type(fn) ~= "function" then
            error(compileError or "the FlowAuth loader could not be compiled", 0)
        end
        fn()
    end)
    -- FlowAuth only clears getgenv().script_key once it has read it; the other copies must not outlive this
    -- run, or the next execute would pick the old key up again.
    setScriptKey(nil)
    if ok then
        return true
    end
    local text = tostring(err)
    local code, message = text:match("%[FlowAuthError:([%w_%-]+)%]%s*(.-)%s*$")
    return false, code, message or text
end

local DASHBOARD = SITE .. "/dashboard"

-- The end of a key, so players can tell which of their keys a message is about.
local function keyTail(key)
    return "..." .. tostring(key):sub(-4)
end

-- An unlinked key the player passed in is never let in: they are kicked with the link to the dashboard
-- (also copied).
local function kickUnlinked(key)
    setScriptKey(nil)
    pcall(function()
        if type(setclipboard) == "function" then
            setclipboard(DASHBOARD)
        end
    end)
    pcall(function()
        game:GetService("Players").LocalPlayer:Kick(
            "Your Vanta key (" .. keyTail(key) .. ") is not linked to a Discord account.\n\nLink it at " .. DASHBOARD
            .. " (sign in with Discord, then Redeem a key).\nThe link was copied to your clipboard."
        )
    end)
end

local function openKeySystem(rejected, reason)
    setScriptKey(nil)
    genv.VantaKeyHandoff = {Rejected = rejected, Reason = reason}
    local ok, err = pcall(function()
        local fn, compileError = loadstring(game:HttpGet(KEY_SYSTEM))
        if type(fn) ~= "function" then
            error(compileError or "the key system could not be compiled", 0)
        end
        fn()
    end)
    if not ok then
        genv.VantaKeyHandoff = nil
        warn("[Vanta] The key system could not be loaded: " .. tostring(err))
    end
end

-- Keys to try, in order: the one passed in (or set as script_key), then the saved one.
local candidates, seen = {}, {}
local function add(value, source)
    local key = clean(value)
    if key and not seen[key] then
        seen[key] = true
        table.insert(candidates, {Key = key, Source = source})
    end
end
add(passedKey, "passed")
pcall(function() add(rawget(genv, "script_key"), "passed") end)
pcall(function() add(rawget(_G, "script_key"), "passed") end)
pcall(function() add(rawget(shared, "script_key"), "passed") end)
add(readSaved(), "saved")
setScriptKey(nil)

local rejected, lastReason, unlinkedPassedKey = {}, nil, nil
for _, candidate in ipairs(candidates) do
    local valid, reason = checkKey(candidate.Key)
    if valid == false then
        lastReason = REASONS[reason] or "This key is not valid."
        if reason == "not_linked" then
            if candidate.Source == "passed" then
                unlinkedPassedKey = unlinkedPassedKey or candidate.Key
            else
                -- A saved key is often an old one (free keys last a day) while the player linked a newer key:
                -- open the key system so they can paste the linked one, instead of kicking.
                lastReason = "Your saved key (" .. keyTail(candidate.Key) .. ") is not linked to a Discord account. "
                    .. "Paste the key you linked at getvanta.vip/dashboard."
            end
        end
        if candidate.Source == "saved" and not KEEP_SAVED[reason] then
            clearSaved()
        end
    else
        local ok, code, message = runFlowAuth(candidate.Key)
        if ok then
            writeSaved(candidate.Key)
            return
        end
        if code == "no_script_for_game" then
            pcall(function()
                game:GetService("Players").LocalPlayer:Kick("Vanta does not support this game.")
            end)
            return
        end
        -- A FlowAuth refusal never deletes the saved key: only the site's own check (above) does that.
        lastReason = (message and message ~= "" and tostring(message):sub(1, 140)) or "This key was not accepted."
    end
    rejected[candidate.Key] = true
end

-- No key got in. If the key the player passed in only failed for not being linked, the fix is on the
-- dashboard: kick there.
if unlinkedPassedKey then
    kickUnlinked(unlinkedPassedKey)
    return
end

openKeySystem(rejected, lastReason)
