--!nocheck
-- SUPERNATIONS ROLL RIG · Delta Executor (mobile)

local genv = (getgenv and getgenv()) or _G

if genv.__SN_RIG_STOP then pcall(genv.__SN_RIG_STOP); genv.__SN_RIG_STOP = nil end
if genv.__SN_RIG_OLD_NAMECALL then
    pcall(function() hookmetamethod(game, "__namecall", genv.__SN_RIG_OLD_NAMECALL) end)
    genv.__SN_RIG_OLD_NAMECALL = nil
end

local RS  = game:GetService("ReplicatedStorage")
local RF  = game:GetService("ReplicatedFirst")
local PG  = game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")
local UIS = game:GetService("UserInputService")

local STOP = false

local CFG = {
    RollRemote = nil,
    RollArgs   = nil,
    SpamDelay  = 0.15,
    RigEnabled = true,
    Values = { Health = "99999", Power = "Admin", Height = "999" },
    -- Positional = { Power = 1, Health = 2, Height = 3 },
    Positional = nil,
}

local STAT_ALIASES = {
    Health = { "health", "hp", "maxhealth", "vitality" },
    Power  = { "power", "powers", "superpower", "ability", "abilities", "skill", "skills", "trait" },
    Height = { "height", "tall", "scale" },
}

local function normKey(k)
    local s = tostring(k):lower()
    s = s:gsub("[^%w]", "")
    return s
end

local aliasLookup = {}
for stat, list in pairs(STAT_ALIASES) do
    for _, a in ipairs(list) do
        aliasLookup[normKey(a)] = stat
    end
end

local function targetValue(stat)
    local raw = CFG.Values[stat]
    if raw == nil or raw == "" then return nil end
    local n = tonumber(raw)
    if n then return n end
    return tostring(raw)
end

local function rigTable(t, seen)
    if seen[t] then return 0 end
    seen[t] = true
    local changed = 0
    for k, v in pairs(t) do
        if type(k) == "string" then
            local stat = aliasLookup[normKey(k)]
            if stat then
                local nv = targetValue(stat)
                if nv ~= nil then
                    t[k] = nv
                    changed += 1
                end
            end
        end
        if type(v) == "table" and v ~= t then
            changed += rigTable(v, seen)
        end
    end
    if CFG.Positional then
        for stat, idx in pairs(CFG.Positional) do
            local cur = t[idx]
            if type(cur) == "number" or type(cur) == "string" then
                local nv = targetValue(stat)
                if nv ~= nil then
                    t[idx] = nv
                    changed += 1
                end
            end
        end
    end
    return changed
end

local function rigArgs(args, n)
    local changed, seen = 0, {}
    for i = 1, n do
        local v = args[i]
        if type(v) == "table" then
            changed += rigTable(v, seen)
        end
    end
    return changed
end

local function describe(v, depth)
    depth = depth or 0
    local tv = typeof(v)
    if tv == "table" then
        if depth >= 3 then return "{...}" end
        local parts, c = {}, 0
        for k, val in pairs(v) do
            c += 1
            if c > 10 then table.insert(parts, "..."); break end
            table.insert(parts, tostring(k) .. "=" .. describe(val, depth + 1))
        end
        return "{" .. table.concat(parts, ", ") .. "}"
    elseif tv == "string" then
        if #v > 40 then v = v:sub(1, 40) .. "..." end
        return string.format("%q", v)
    elseif tv == "Instance" then
        return "<" .. v.Name .. ">"
    end
    return tostring(v)
end

local function describeArgs(args, n)
    local out = {}
    for i = 1, n do out[i] = describe(args[i], 0) end
    return table.concat(out, ", ")
end

local statusLabel, refreshFooter

local function status(msg)
    print("[SNRig] " .. tostring(msg))
    if statusLabel then statusLabel.Text = tostring(msg) end
end

local bypassing = false
local spying, spyList = false, {}
local probeOn = false
local autoRolling, autoToken = false, 0
local wrappedFns = setmetatable({}, { __mode = "k" })

local function listRemotes()
    local out = {}
    for _, root in ipairs({ RS, RF }) do
        for _, d in ipairs(root:GetDescendants()) do
            if d:IsA("RemoteEvent") or d:IsA("UnreliableRemoteEvent") or d:IsA("RemoteFunction") then
                table.insert(out, d)
            end
        end
    end
    return out
end

local function guessRollRemote()
    local best, score = nil, 0
    for _, d in ipairs(listRemotes()) do
        local n = d.Name:lower()
        local s = 0
        if n == "roll" then
            s = 100
        elseif n:find("requestroll", 1, true) or n:find("rollrequest", 1, true) then
            s = 95
        elseif n:find("reroll", 1, true) then
            s = 85
        elseif n:find("roll", 1, true) then
            s = 60
            if n:find("result") or n:find("response") or n:find("update")
               or n:find("announce") or n:find("broadcast") or n:find("send") then
                s = 0
            end
        elseif n:find("spin") or n:find("gacha") or n:find("summon") or n:find("draw") or n:find("luck") then
            s = 40
        end
        if s > score then best, score = d, s end
    end
    return best
end

local function fireRemote(remote, args)
    bypassing = true
    local ok, err = pcall(function()
        if remote:IsA("RemoteFunction") then
            remote:InvokeServer(table.unpack(args or {}))
        else
            remote:FireServer(table.unpack(args or {}))
        end
    end)
    bypassing = false
    if not ok then status("fire error: " .. tostring(err)) end
    return ok
end

local function makeHandler(remote, callFn)
    return function(...)
        local n = select("#", ...)
        local args = {...}
        if probeOn then
            print("[SNRig][IN] " .. remote:GetFullName() .. " (" .. n .. ") " .. describeArgs(args, n))
        end
        if CFG.RigEnabled then
            local ch = 0
            pcall(function() ch = rigArgs(args, n) end)
            if ch > 0 then status("RIGGED IN " .. remote.Name .. " (" .. ch .. " fields)") end
        end
        return callFn(table.unpack(args, 1, n))
    end
end

local function wrapRemote(remote)
    if not (remote:IsA("RemoteEvent") or remote:IsA("UnreliableRemoteEvent")) then return end
    local conns
    if not pcall(function() conns = getconnections(remote.OnClientEvent) end) then return end
    if not conns then return end
    for _, c in ipairs(conns) do
        local fn, once = nil, false
        pcall(function()
            fn = c.Function
            once = c.Once
        end)
        if type(fn) == "function" and not once and not wrappedFns[fn] then
            local disabled = false
            pcall(function()
                c:Disable()
                disabled = true
            end)
            if disabled then
                local handler = makeHandler(remote, fn)
                wrappedFns[fn] = true
                wrappedFns[handler] = true
                remote.OnClientEvent:Connect(handler)
            elseif hookfunction then
                local origFn
                local handler = makeHandler(remote, function(...) return origFn(...) end)
                local okh, orig = pcall(hookfunction, fn, handler)
                if okh then
                    origFn = orig
                    wrappedFns[fn] = true
                end
            end
        end
    end
end

local function wrapAll()
    for _, r in ipairs(listRemotes()) do
        if r:IsA("RemoteEvent") or r:IsA("UnreliableRemoteEvent") then
            pcall(wrapRemote, r)
        end
    end
end

local function startProbe()
    probeOn = not probeOn
    if probeOn then
        status("PROBE on 10s — roll once, read console (F9 / Delta log)")
        task.delay(10, function()
            if probeOn then
                probeOn = false
                status("PROBE off")
            end
        end)
    else
        status("PROBE off")
    end
end

local function finalizeSpy()
    if not spying then return end
    spying = false
    local pick
    for _, e in ipairs(spyList) do
        local n = e.name:lower()
        if n:find("roll", 1, true) or n:find("spin", 1, true) or n:find("gacha", 1, true)
           or n:find("summon", 1, true) or n:find("draw", 1, true) or n:find("luck", 1, true) then
            pick = e
        end
    end
    if not pick and #spyList > 0 then pick = spyList[#spyList] end
    if pick then
        CFG.RollRemote = pick.remote
        CFG.RollArgs = pick.args
        status("Captured " .. pick.remote:GetFullName())
    else
        status("SPY empty — game blocks rolls locally; try PROBE or name scan")
    end
    if refreshFooter then refreshFooter() end
end

local function startSpy()
    spyList = {}
    spying = true
    status("SPY on — tap the game's ROLL button now (8s)")
    task.delay(8, function()
        finalizeSpy()
    end)
end

local oldNamecall
oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
    local method = getnamecallmethod()
    if method ~= "FireServer" and method ~= "InvokeServer" then
        return oldNamecall(self, ...)
    end
    local n = select("#", ...)
    local args = {...}
    local ok, err = pcall(function()
        if typeof(self) ~= "Instance" then return end
        if not (self:IsA("RemoteEvent") or self:IsA("UnreliableRemoteEvent") or self:IsA("RemoteFunction")) then return end
        if bypassing then return end
        if probeOn then
            print("[SNRig][OUT] " .. self:GetFullName() .. " (" .. n .. ") " .. describeArgs(args, n))
        end
        if spying then
            local c = {}
            for i = 1, n do
                local v = args[i]
                if type(v) == "table" then
                    local cc = {}
                    for k, vv in pairs(v) do cc[k] = vv end
                    c[i] = cc
                else
                    c[i] = v
                end
            end
            table.insert(spyList, { remote = self, args = c, name = self.Name })
        end
        if CFG.RigEnabled then
            local ch = rigArgs(args, n)
            if ch > 0 then status("RIGGED OUT " .. self.Name .. " (" .. ch .. " fields)") end
        end
    end)
    if not ok then warn("[SNRig] hook err: " .. tostring(err)) end
    return oldNamecall(self, table.unpack(args, 1, n))
end)
genv.__SN_RIG_OLD_NAMECALL = oldNamecall

local C = {
    panel = Color3.fromRGB(24, 26, 34),
    row = Color3.fromRGB(34, 37, 48),
    accent = Color3.fromRGB(0, 220, 180),
    accentDim = Color3.fromRGB(0, 120, 100),
    text = Color3.fromRGB(235, 240, 245),
    dim = Color3.fromRGB(140, 150, 165),
    danger = Color3.fromRGB(220, 70, 70),
    off = Color3.fromRGB(48, 52, 64),
}

local function new(class, props)
    local o = Instance.new(class)
    for k, v in pairs(props) do
        if k ~= "Parent" then o[k] = v end
    end
    if props.Parent then o.Parent = props.Parent end
    return o
end

local oldGui = PG:FindFirstChild("SNRigGui")
if oldGui then oldGui:Destroy() end

local gui = new("ScreenGui", {
    Name = "SNRigGui", Parent = PG,
    IgnoreGuiInset = true, ResetOnSpawn = false, DisplayOrder = 999,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
})

local bubble = new("TextButton", {
    Name = "Bubble", Parent = gui,
    Size = UDim2.new(0, 48, 0, 48), Position = UDim2.new(1, -60, 0, 70),
    BackgroundColor3 = C.accentDim, BorderSizePixel = 0, Text = "SN",
    TextColor3 = C.text, Font = Enum.Font.GothamBold, TextSize = 16, ZIndex = 20,
})
new("UICorner", { Parent = bubble, CornerRadius = UDim.new(1, 0) })

local panel = new("Frame", {
    Name = "Panel", Parent = gui,
    Size = UDim2.new(0, 304, 0, 462), Position = UDim2.new(1, -320, 0, 70),
    BackgroundColor3 = C.panel, BorderSizePixel = 0, ZIndex = 10,
})
new("UICorner", { Parent = panel, CornerRadius = UDim.new(0, 12) })
new("UIStroke", { Parent = panel, Color = C.accentDim, Thickness = 1.5 })

local header = new("Frame", {
    Name = "Header", Parent = panel, Size = UDim2.new(1, 0, 0, 36),
    BackgroundTransparency = 1, Active = true, ZIndex = 11,
})
new("TextLabel", {
    Parent = header, Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1,
    Text = "SUPERNATIONS · ROLL RIG", TextColor3 = C.accent,
    Font = Enum.Font.GothamBold, TextSize = 16, ZIndex = 12,
})

statusLabel = new("TextLabel", {
    Parent = panel, Position = UDim2.new(0, 12, 0, 40), Size = UDim2.new(0, 280, 0, 30),
    BackgroundTransparency = 1, Text = "ready", TextColor3 = C.dim,
    Font = Enum.Font.Code, TextSize = 12,
    TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
    TextWrapped = true, ZIndex = 11,
})

local rowY = 76
for _, stat in ipairs({"Health", "Power", "Height"}) do
    new("TextLabel", {
        Parent = panel, Position = UDim2.new(0, 14, 0, rowY), Size = UDim2.new(0, 76, 0, 30),
        BackgroundTransparency = 1, Text = stat, TextColor3 = C.text,
        Font = Enum.Font.GothamSemibold, TextSize = 14,
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 11,
    })
    local box = new("TextBox", {
        Parent = panel, Position = UDim2.new(0, 96, 0, rowY), Size = UDim2.new(0, 192, 0, 30),
        BackgroundColor3 = C.row, BorderSizePixel = 0, Text = CFG.Values[stat],
        PlaceholderText = stat, PlaceholderColor3 = C.dim, TextColor3 = C.text,
        Font = Enum.Font.Code, TextSize = 15, ClearTextOnFocus = false, ZIndex = 11,
    })
    new("UICorner", { Parent = box, CornerRadius = UDim.new(0, 6) })
    box.FocusLost:Connect(function()
        CFG.Values[stat] = box.Text
        status(string.format("%s set to %s", stat, box.Text))
    end)
    rowY += 36
end

local rigBtn = new("TextButton", {
    Parent = panel, Position = UDim2.new(0, 14, 0, 190), Size = UDim2.new(0, 276, 0, 32),
    BackgroundColor3 = C.accentDim, BorderSizePixel = 0, Text = "RIG: ON",
    TextColor3 = C.text, Font = Enum.Font.GothamBold, TextSize = 14, ZIndex = 11,
})
new("UICorner", { Parent = rigBtn, CornerRadius = UDim.new(0, 8) })

local function refreshRigBtn()
    rigBtn.Text = CFG.RigEnabled and "RIG: ON  (results overwritten)" or "RIG: OFF"
    rigBtn.BackgroundColor3 = CFG.RigEnabled and C.accentDim or C.off
end
refreshRigBtn()
rigBtn.MouseButton1Click:Connect(function()
    CFG.RigEnabled = not CFG.RigEnabled
    refreshRigBtn()
    if refreshFooter then refreshFooter() end
    status(CFG.RigEnabled and "Rig ON" or "Rig OFF")
end)

local rollBtn = new("TextButton", {
    Parent = panel, Position = UDim2.new(0, 14, 0, 232), Size = UDim2.new(0, 276, 0, 42),
    BackgroundColor3 = C.accentDim, BorderSizePixel = 0, Text = "ROLL (FREE)",
    TextColor3 = C.text, Font = Enum.Font.GothamBold, TextSize = 18, ZIndex = 11,
})
new("UICorner", { Parent = rollBtn, CornerRadius = UDim.new(0, 8) })
rollBtn.MouseButton1Click:Connect(function()
    local r = CFG.RollRemote
    if not r then
        status("No roll remote — SPY then tap the game's Roll")
        return
    end
    fireRemote(r, CFG.RollArgs or {})
    status("Fired " .. r.Name)
end)

local function smallBtn(x, y, w, text, color, cb)
    local b = new("TextButton", {
        Parent = panel, Position = UDim2.new(0, x, 0, y), Size = UDim2.new(0, w, 0, 32),
        BackgroundColor3 = color or C.row, BorderSizePixel = 0, Text = text,
        TextColor3 = C.text, Font = Enum.Font.GothamSemibold, TextSize = 13, ZIndex = 11,
    })
    new("UICorner", { Parent = b, CornerRadius = UDim.new(0, 8) })
    b.MouseButton1Click:Connect(cb)
    return b
end

local function toggleAuto(btn)
    autoRolling = not autoRolling
    autoToken += 1
    local myToken = autoToken
    if autoRolling then
        btn.Text = "AUTO: ON"
        btn.BackgroundColor3 = C.danger
        status("Auto roll ON (" .. tostring(CFG.SpamDelay) .. "s)")
        task.spawn(function()
            while autoRolling and autoToken == myToken and not STOP do
                local r = CFG.RollRemote
                if r and typeof(r) == "Instance" and r.Parent then
                    fireRemote(r, CFG.RollArgs or {})
                end
                task.wait(CFG.SpamDelay)
            end
        end)
    else
        btn.Text = "AUTO: OFF"
        btn.BackgroundColor3 = C.off
        status("Auto roll OFF")
    end
end

local autoBtn = smallBtn(14, 282, 134, "AUTO: OFF", C.off, function()
    toggleAuto(autoBtn)
end)
smallBtn(156, 282, 134, "SPY (8s)", C.row, function() startSpy() end)
smallBtn(14, 320, 134, "PROBE (10s)", C.row, function() startProbe() end)
smallBtn(156, 320, 134, "REWRAP", C.row, function()
    wrapAll()
    status("Re-wrapped remote handlers")
end)

local footer = new("TextLabel", {
    Parent = panel, Position = UDim2.new(0, 14, 0, 362), Size = UDim2.new(0, 276, 0, 84),
    BackgroundTransparency = 1, Text = "", TextColor3 = C.dim,
    Font = Enum.Font.Code, TextSize = 11, TextWrapped = true,
    TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 11,
})

refreshFooter = function()
    local r = CFG.RollRemote
    footer.Text = string.format(
        "remote: %s\nargs: %s\nrig: %s",
        r and r:GetFullName() or "none (use SPY)",
        CFG.RollArgs and "captured" or "none (0 args)",
        CFG.RigEnabled and "ON" or "OFF"
    )
end
refreshFooter()

bubble.MouseButton1Click:Connect(function()
    panel.Visible = not panel.Visible
end)

local dragging, dragStart, startPos, dragInput = false, nil, nil, nil
header.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging = true
        dragStart = input.Position
        startPos = panel.Position
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then dragging = false end
        end)
    end
end)
header.InputChanged:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement then
        dragInput = input
    end
end)
UIS.InputChanged:Connect(function(input)
    if dragging and input == dragInput then
        local delta = input.Position - dragStart
        panel.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
    end
end)

CFG.RollRemote = guessRollRemote()
if CFG.RollRemote then
    status("Auto-detected: " .. CFG.RollRemote:GetFullName() .. " (SPY to override)")
else
    status("No roll remote found — SPY then tap the game's Roll button")
end
refreshFooter()

wrapAll()

task.spawn(function()
    while not STOP do
        task.wait(8)
        if STOP then break end
        wrapAll()
    end
end)

genv.__SN_RIG_STOP = function()
    STOP = true
    autoRolling = false
    pcall(function() gui:Destroy() end)
    pcall(function() hookmetamethod(game, "__namecall", oldNamecall) end)
end
genv.__SN_RIG_LOADED = true
print("[SNRig] loaded")
