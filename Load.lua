local repo = "https://raw.githubusercontent.com/ferg-coder/supernations-script/refs/heads/main/"

local a = ...
local cacheName = type(a) == "table" and a[1] or "script-cache"
local title     = type(a) == "table" and a[2] or "SCRIPT"
local path      = type(a) == "table" and a[3] or "main.lua"

local function notify(msg, dur)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = title, Text = msg, Duration = dur or 3,
        })
    end)
end

notify("Loading...", 2)

local ok, src = pcall(function()
    return game:HttpGet(repo .. path, true)
end)

if not ok or type(src) ~= "string" or #src < 10 or src:find("404: Not Found", 1, true) then
    notify("Load failed: " .. tostring(src):sub(1, 90), 5)
    return
end

local fn, err = loadstring(src, "@" .. tostring(cacheName))
if not fn then
    notify("Compile error: " .. tostring(err):sub(1, 90), 5)
    return
end

local ran, runErr = pcall(fn)
if not ran then
    notify("Runtime error: " .. tostring(runErr):sub(1, 90), 5)
    return
end

notify("Loaded", 2)
