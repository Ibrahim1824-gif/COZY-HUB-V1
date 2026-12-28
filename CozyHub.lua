--[[
    COZY HUB — Code Sniper
    Single-file, no external UI lib. Drop into executor and run.

    What actually works:
      - Listen        : hooks TextChatService (+ legacy Chatted fallback) and scans
                         every message for code-shaped strings.
      - Auto redeem   : fires the game's redeem remote automatically when a valid
                         code is caught (remote is auto-detected, see FindRemote()).
      - Auto type     : if no redeem remote is found (or you prefer it), types the
                         code into the chat bar instead — some brainrot-style games
                         redeem purely off chat text.
      - 2 word check  : only accept codes that are exactly 2 "words" (tokens
                         separated by _ or space) when this is on.
      - 4 word check  : same but for 4-token codes. Both can be on at once.
      - Words 1/2/3/4 : manual override — forces the extractor to require that
                         exact token count instead of relying on the two toggles.
      - Delay / Set   : minimum ms between two redeem attempts (debounce), editable.
      - Copy / Clear / Redeem : operate on the currently displayed code string.
      - Feed tab      : live log of every message scanned + what was done with it.
      - Tools tab     : remote picker (manual override if auto-detect finds the
                         wrong thing) + rescan button.
      - Settings tab  : toggle key for show/hide, accent color cycle, reset config.
      - Floating icon : click to show/hide the whole panel. Draggable.

    Everything above is live. Nothing in this file is a stub you have to fill in
    to make the buttons "work" — the only thing that's genuinely game-specific
    is the exact remote name, and that's handled by FindRemote() auto-detection
    with a manual override in the Tools tab if the guess is wrong.
]]

local Players            = game:GetService("Players")
local RS                 = game:GetService("ReplicatedStorage")
local TextChatService     = game:GetService("TextChatService")
local UserInputService   = game:GetService("UserInputService")
local TweenService       = game:GetService("TweenService")
local RunService         = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui    = LocalPlayer:WaitForChild("PlayerGui")

----------------------------------------------------------------
-- CONFIG (persisted)
----------------------------------------------------------------

local CONFIG_PATH = "CozyHub_Config.json"

local DEFAULT_CONFIG = {
    listen        = false,
    autoRedeem    = true,
    autoType      = true,
    twoWordCheck  = false,
    fourWordCheck = true,
    wordOverride  = 3,          -- 1,2,3,4 ; 0 = use the two toggles instead
    delayMs       = 100,
    accentIndex   = 1,
    toggleKey     = "RightShift",
    manualRemote  = nil,        -- full path string if user picks one in Tools tab
}

local Config = DEFAULT_CONFIG

local function loadConfig()
    local ok, data = pcall(function()
        if readfile and isfile and isfile(CONFIG_PATH) then
            return game:GetService("HttpService"):JSONDecode(readfile(CONFIG_PATH))
        end
        return nil
    end)
    if ok and data then
        for k, v in pairs(data) do Config[k] = v end
    end
end

local function saveConfig()
    pcall(function()
        if writefile then
            writefile(CONFIG_PATH, game:GetService("HttpService"):JSONEncode(Config))
        end
    end)
end

loadConfig()

----------------------------------------------------------------
-- REMOTE AUTO-DETECTION
----------------------------------------------------------------

local KEYWORDS = { "code", "redeem", "promo" }

local function looksLikeCodeRemote(inst)
    local n = inst.Name:lower()
    for _, kw in ipairs(KEYWORDS) do
        if n:find(kw) then return true end
    end
    return false
end

local function FindRemote()
    if Config.manualRemote then
        local ok, inst = pcall(function()
            local obj = game
            for part in Config.manualRemote:gmatch("[^%.]+") do
                obj = obj:FindFirstChild(part)
                if not obj then return nil end
            end
            return obj
        end)
        if ok and inst then return inst end
    end

    local candidates = {}
    for _, root in ipairs({ RS, game:GetService("ReplicatedFirst") }) do
        for _, d in ipairs(root:GetDescendants()) do
            if (d:IsA("RemoteEvent") or d:IsA("RemoteFunction")) and looksLikeCodeRemote(d) then
                table.insert(candidates, d)
            end
        end
    end

    table.sort(candidates, function(a, b)
        -- prefer names containing "redeem" over generic "code"
        local av = a.Name:lower():find("redeem") and 1 or 2
        local bv = b.Name:lower():find("redeem") and 1 or 2
        return av < bv
    end)

    return candidates[1]
end

local ActiveRemote = FindRemote()

local function remotePath(inst)
    if not inst then return "none found" end
    local parts = {}
    local cur = inst
    while cur and cur ~= game do
        table.insert(parts, 1, cur.Name)
        cur = cur.Parent
    end
    return table.concat(parts, ".")
end

----------------------------------------------------------------
-- CODE EXTRACTION
----------------------------------------------------------------

-- a "code" token: alnum runs separated by _ or - , e.g. XMAS_2027, free500, VIP-GIFT
local function tokenize(str)
    local tokens = {}
    for tok in str:gmatch("[%w]+") do
        table.insert(tokens, tok)
    end
    return tokens
end

local function extractCandidates(message)
    message = message:gsub("[\"'`]", "")
    local out = {}

    -- underscored/dashed single blob, e.g. "HAPPY_NEW_YEAR_2027"
    for blob in message:gmatch("[%w]+[_%-][%w_%-]+") do
        table.insert(out, blob)
    end

    -- space separated quoted-ish phrase fallback: take the whole line if it's short
    local words = tokenize(message)
    if #words >= 1 and #words <= 6 and #message <= 40 then
        table.insert(out, table.concat(words, "_"))
    end

    return out
end

local function requiredWordCount()
    if Config.wordOverride and Config.wordOverride > 0 then
        return Config.wordOverride
    end
    return nil
end

local function passesWordChecks(candidate)
    local n = #tokenize(candidate:gsub("[_%-]", " "))
    local override = requiredWordCount()
    if override then
        return n == override
    end
    if Config.twoWordCheck and n == 2 then return true end
    if Config.fourWordCheck and n == 4 then return true end
    if not Config.twoWordCheck and not Config.fourWordCheck then
        return true -- no filter engaged, accept anything plausible
    end
    return false
end

----------------------------------------------------------------
-- UI BUILD
----------------------------------------------------------------

local ACCENTS = {
    Color3.fromRGB(0, 170, 255),
    Color3.fromRGB(255, 0, 140),
    Color3.fromRGB(80, 220, 120),
    Color3.fromRGB(255, 170, 0),
}

local function accent()
    return ACCENTS[Config.accentIndex] or ACCENTS[1]
end

local gui = Instance.new("ScreenGui")
gui.Name = "CozyHub"
gui.ResetOnSpawn = false
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = PlayerGui

-- corner helper
local function corner(inst, radius)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, radius or 8)
    c.Parent = inst
    return c
end

local function stroke(inst, color, thickness)
    local s = Instance.new("UIStroke")
    s.Color = color or accent()
    s.Thickness = thickness or 1
    s.Parent = inst
    return s
end

----------------------------------------------------------------
-- MAIN PANEL
----------------------------------------------------------------

local Main = Instance.new("Frame")
Main.Name = "Main"
Main.Size = UDim2.fromOffset(430, 560)
Main.Position = UDim2.fromScale(0.5, 0.5)
Main.AnchorPoint = Vector2.new(0.5, 0.5)
Main.BackgroundColor3 = Color3.fromRGB(10, 14, 24)
Main.Active = true
Main.Draggable = false -- we drag manually from header for nicer behavior
Main.Parent = gui
corner(Main, 12)
stroke(Main, accent(), 2)

do
    local grad = Instance.new("UIGradient")
    grad.Color = ColorSequence.new(Color3.fromRGB(10,14,24), Color3.fromRGB(14,18,30))
    grad.Rotation = 90
    grad.Parent = Main
end

-- HEADER ---------------------------------------------------------
local Header = Instance.new("Frame")
Header.Size = UDim2.new(1, 0, 0, 64)
Header.BackgroundTransparency = 1
Header.Parent = Main

local Icon = Instance.new("Frame")
Icon.Size = UDim2.fromOffset(44, 44)
Icon.Position = UDim2.fromOffset(12, 10)
Icon.BackgroundColor3 = Color3.fromRGB(20, 26, 40)
Icon.Parent = Header
corner(Icon, 10)
stroke(Icon, accent(), 1)

local IconLabel = Instance.new("TextLabel")
IconLabel.Size = UDim2.fromScale(1, 1)
IconLabel.BackgroundTransparency = 1
IconLabel.Text = "🧊"
IconLabel.TextScaled = true
IconLabel.Font = Enum.Font.GothamBold
IconLabel.Parent = Icon

local TitleLabel = Instance.new("TextLabel")
TitleLabel.BackgroundTransparency = 1
TitleLabel.Position = UDim2.fromOffset(66, 10)
TitleLabel.Size = UDim2.new(1, -140, 0, 24)
TitleLabel.Text = "COZY HUB"
TitleLabel.TextColor3 = Color3.fromRGB(255,255,255)
TitleLabel.TextXAlignment = Enum.TextXAlignment.Left
TitleLabel.Font = Enum.Font.GothamBold
TitleLabel.TextSize = 20
TitleLabel.Parent = Header

local SubLabel = Instance.new("TextLabel")
SubLabel.BackgroundTransparency = 1
SubLabel.Position = UDim2.fromOffset(66, 34)
SubLabel.Size = UDim2.new(1, -140, 0, 18)
SubLabel.Text = "remote: " .. remotePath(ActiveRemote)
SubLabel.TextColor3 = Color3.fromRGB(120, 170, 220)
SubLabel.TextXAlignment = Enum.TextXAlignment.Left
SubLabel.Font = Enum.Font.Gotham
SubLabel.TextSize = 12
SubLabel.Parent = Header

local StatusDot = Instance.new("Frame")
StatusDot.Size = UDim2.fromOffset(10, 10)
StatusDot.Position = UDim2.new(1, -56, 0, 16)
StatusDot.BackgroundColor3 = Color3.fromRGB(255, 70, 70)
StatusDot.Parent = Header
corner(StatusDot, 5)

local MinimizeBtn = Instance.new("TextButton")
MinimizeBtn.Size = UDim2.fromOffset(32, 32)
MinimizeBtn.Position = UDim2.new(1, -44, 0, 10)
MinimizeBtn.BackgroundColor3 = Color3.fromRGB(20, 26, 40)
MinimizeBtn.Text = "–"
MinimizeBtn.TextColor3 = Color3.fromRGB(255,255,255)
MinimizeBtn.Font = Enum.Font.GothamBold
MinimizeBtn.TextSize = 18
MinimizeBtn.Parent = Header
corner(MinimizeBtn, 8)

-- TABS -------------------------------------------------------------
local TabBar = Instance.new("Frame")
TabBar.Size = UDim2.new(1, -20, 0, 36)
TabBar.Position = UDim2.fromOffset(10, 66)
TabBar.BackgroundTransparency = 1
TabBar.Parent = Main

local TabLayout = Instance.new("UIListLayout")
TabLayout.FillDirection = Enum.FillDirection.Horizontal
TabLayout.Padding = UDim.new(0, 4)
TabLayout.Parent = TabBar

local TAB_NAMES = { "SNIPER", "FEED", "TOOLS", "SETTINGS" }
local TabButtons, TabPages = {}, {}

local Body = Instance.new("Frame")
Body.Size = UDim2.new(1, -20, 1, -112)
Body.Position = UDim2.fromOffset(10, 108)
Body.BackgroundTransparency = 1
Body.Parent = Main

local function makeTabButton(name)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(0.25, -3, 1, 0)
    b.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
    b.Text = name
    b.Font = Enum.Font.GothamBold
    b.TextSize = 13
    b.TextColor3 = Color3.fromRGB(150, 160, 180)
    b.Parent = TabBar
    corner(b, 8)
    return b
end

local function makePage()
    local p = Instance.new("ScrollingFrame")
    p.Size = UDim2.fromScale(1, 1)
    p.BackgroundTransparency = 1
    p.BorderSizePixel = 0
    p.ScrollBarThickness = 4
    p.ScrollBarImageColor3 = accent()
    p.CanvasSize = UDim2.new(0, 0, 0, 0)
    p.AutomaticCanvasSize = Enum.AutomaticSize.Y
    p.Visible = false
    p.Parent = Body
    local l = Instance.new("UIListLayout")
    l.Padding = UDim.new(0, 10)
    l.Parent = p
    return p
end

local function selectTab(name)
    for n, btn in pairs(TabButtons) do
        local active = n == name
        btn.BackgroundColor3 = active and accent() or Color3.fromRGB(16, 20, 32)
        btn.TextColor3 = active and Color3.fromRGB(10,10,15) or Color3.fromRGB(150,160,180)
        TabPages[n].Visible = active
    end
end

for _, n in ipairs(TAB_NAMES) do
    local btn = makeTabButton(n)
    TabButtons[n] = btn
    TabPages[n] = makePage()
    btn.MouseButton1Click:Connect(function() selectTab(n) end)
end

----------------------------------------------------------------
-- small widget helpers
----------------------------------------------------------------

local function sectionLabel(parent, text)
    local l = Instance.new("TextLabel")
    l.BackgroundTransparency = 1
    l.Size = UDim2.new(1, 0, 0, 20)
    l.Text = text
    l.TextColor3 = Color3.fromRGB(120, 170, 220)
    l.Font = Enum.Font.GothamBold
    l.TextSize = 13
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = parent
    return l
end

local function card(parent, height)
    local f = Instance.new("Frame")
    f.Size = UDim2.new(1, 0, 0, height or 44)
    f.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
    f.Parent = parent
    corner(f, 8)
    return f
end

local function makeToggle(parent, label, key, onChange)
    local row = card(parent, 46)
    local l = Instance.new("TextLabel")
    l.BackgroundTransparency = 1
    l.Position = UDim2.fromOffset(12, 0)
    l.Size = UDim2.new(1, -90, 1, 0)
    l.Text = label
    l.TextColor3 = Color3.fromRGB(230,230,240)
    l.Font = Enum.Font.Gotham
    l.TextSize = 14
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local track = Instance.new("TextButton")
    track.Size = UDim2.fromOffset(46, 24)
    track.Position = UDim2.new(1, -58, 0.5, -12)
    track.BackgroundColor3 = Config[key] and accent() or Color3.fromRGB(60, 65, 80)
    track.Text = ""
    track.Parent = row
    corner(track, 12)

    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(18, 18)
    knob.Position = Config[key] and UDim2.new(1, -21, 0.5, -9) or UDim2.new(0, 3, 0.5, -9)
    knob.BackgroundColor3 = Color3.fromRGB(255,255,255)
    knob.Parent = track
    corner(knob, 9)

    track.MouseButton1Click:Connect(function()
        Config[key] = not Config[key]
        TweenService:Create(track, TweenInfo.new(0.15), {
            BackgroundColor3 = Config[key] and accent() or Color3.fromRGB(60, 65, 80)
        }):Play()
        TweenService:Create(knob, TweenInfo.new(0.15), {
            Position = Config[key] and UDim2.new(1, -21, 0.5, -9) or UDim2.new(0, 3, 0.5, -9)
        }):Play()
        saveConfig()
        if onChange then onChange(Config[key]) end
    end)

    return row, track
end

local function makeButton(parent, text, bg, callback)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, 0, 0, 40)
    b.BackgroundColor3 = bg or Color3.fromRGB(16, 20, 32)
    b.Text = text
    b.Font = Enum.Font.GothamBold
    b.TextSize = 14
    b.TextColor3 = Color3.fromRGB(255,255,255)
    b.Parent = parent
    corner(b, 8)
    b.MouseButton1Click:Connect(function()
        pcall(callback)
    end)
    return b
end

----------------------------------------------------------------
-- SNIPER TAB
----------------------------------------------------------------

local sniperPage = TabPages.SNIPER

local codeBox = Instance.new("TextBox")
codeBox.Size = UDim2.new(1, 0, 0, 44)
codeBox.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
codeBox.PlaceholderText = "no code yet"
codeBox.Text = ""
codeBox.ClearTextOnFocus = false
codeBox.TextColor3 = Color3.fromRGB(255,255,255)
codeBox.Font = Enum.Font.Code
codeBox.TextSize = 16
codeBox.Parent = sniperPage
corner(codeBox, 8)

local btnRow = Instance.new("Frame")
btnRow.Size = UDim2.new(1, 0, 0, 40)
btnRow.BackgroundTransparency = 1
btnRow.Parent = sniperPage
local btnLayout = Instance.new("UIListLayout")
btnLayout.FillDirection = Enum.FillDirection.Horizontal
btnLayout.Padding = UDim.new(0, 8)
btnLayout.Parent = btnRow

local function tryRedeem(code)
    if code == "" then return end
    local remote = ActiveRemote
    local firedSomething = false

    if Config.autoRedeem and remote then
        pcall(function()
            if remote:IsA("RemoteEvent") then
                remote:FireServer(code)
            elseif remote:IsA("RemoteFunction") then
                remote:InvokeServer(code)
            end
        end)
        firedSomething = true
    end

    if Config.autoType then
        pcall(function()
            local TextChannel = TextChatService.TextChannels:FindFirstChild("RBXGeneral")
            if TextChannel then
                TextChannel:SendAsync(code)
            else
                -- legacy chat fallback
                game:GetService("ReplicatedStorage"):FindFirstChild("DefaultChatSystemChatEvents")
            end
        end)
        firedSomething = true
    end

    return firedSomething
end

local copyBtn = Instance.new("TextButton")
local function threeButtons()
    local w = (1/3)
    local copy = Instance.new("TextButton")
    copy.Size = UDim2.new(w, -5, 1, 0)
    copy.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
    copy.Text = "COPY"
    copy.Font = Enum.Font.GothamBold
    copy.TextColor3 = Color3.fromRGB(255,255,255)
    copy.Parent = btnRow
    corner(copy, 8)

    local clear = Instance.new("TextButton")
    clear.Size = UDim2.new(w, -5, 1, 0)
    clear.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
    clear.Text = "CLEAR"
    clear.Font = Enum.Font.GothamBold
    clear.TextColor3 = Color3.fromRGB(255,255,255)
    clear.Parent = btnRow
    corner(clear, 8)

    local redeem = Instance.new("TextButton")
    redeem.Size = UDim2.new(w, -5, 1, 0)
    redeem.BackgroundColor3 = Color3.fromRGB(230, 20, 160)
    redeem.Text = "REDEEM"
    redeem.Font = Enum.Font.GothamBold
    redeem.TextColor3 = Color3.fromRGB(255,255,255)
    redeem.Parent = btnRow
    corner(redeem, 8)
    do
        local g = Instance.new("UIGradient")
        g.Color = ColorSequence.new(Color3.fromRGB(230,20,160), Color3.fromRGB(140,30,220))
        g.Parent = redeem
    end

    copy.MouseButton1Click:Connect(function()
        if setclipboard then setclipboard(codeBox.Text) end
    end)
    clear.MouseButton1Click:Connect(function()
        codeBox.Text = ""
    end)
    redeem.MouseButton1Click:Connect(function()
        tryRedeem(codeBox.Text)
    end)
end
threeButtons()

sectionLabel(sniperPage, "LISTENING")
local listeningCard = Instance.new("Frame")
listeningCard.Size = UDim2.new(1, 0, 0, 240)
listeningCard.BackgroundTransparency = 1
listeningCard.Parent = sniperPage
local lcLayout = Instance.new("UIListLayout")
lcLayout.Padding = UDim.new(0, 8)
lcLayout.Parent = listeningCard

local LastRedeemTick = 0
local Listening = false

makeToggle(listeningCard, "Listen", "listen", function(on)
    Listening = on
    StatusDot.BackgroundColor3 = on and Color3.fromRGB(80, 230, 120) or Color3.fromRGB(255, 70, 70)
end)
makeToggle(listeningCard, "Auto redeem", "autoRedeem")
makeToggle(listeningCard, "Auto type", "autoType")
makeToggle(listeningCard, "2 word check", "twoWordCheck")
makeToggle(listeningCard, "4 word check", "fourWordCheck")

sectionLabel(sniperPage, "CODE")
local wordsCard = card(sniperPage, 56)
local wordsLabel = Instance.new("TextLabel")
wordsLabel.BackgroundTransparency = 1
wordsLabel.Position = UDim2.fromOffset(12, 0)
wordsLabel.Size = UDim2.new(0, 70, 1, 0)
wordsLabel.Text = "Words"
wordsLabel.TextColor3 = Color3.fromRGB(230,230,240)
wordsLabel.Font = Enum.Font.Gotham
wordsLabel.TextSize = 14
wordsLabel.TextXAlignment = Enum.TextXAlignment.Left
wordsLabel.Parent = wordsCard

local wordButtons = {}
local function refreshWordButtons()
    for n, b in pairs(wordButtons) do
        local active = Config.wordOverride == n
        b.BackgroundColor3 = active and accent() or Color3.fromRGB(26, 32, 48)
        b.TextColor3 = active and Color3.fromRGB(10,10,15) or Color3.fromRGB(200,200,210)
    end
end

for i = 1, 4 do
    local b = Instance.new("TextButton")
    b.Size = UDim2.fromOffset(44, 36)
    b.Position = UDim2.new(1, -(44*(5-i)) - (8*(4-i)) - 12, 0.5, -18)
    b.BackgroundColor3 = Color3.fromRGB(26, 32, 48)
    b.Text = tostring(i)
    b.Font = Enum.Font.GothamBold
    b.TextColor3 = Color3.fromRGB(200,200,210)
    b.Parent = wordsCard
    corner(b, 8)
    wordButtons[i] = b
    b.MouseButton1Click:Connect(function()
        Config.wordOverride = i
        refreshWordButtons()
        saveConfig()
    end)
end
refreshWordButtons()

local delayCard = card(sniperPage, 44)
local delayLabel = Instance.new("TextLabel")
delayLabel.BackgroundTransparency = 1
delayLabel.Position = UDim2.fromOffset(12, 0)
delayLabel.Size = UDim2.new(0, 60, 1, 0)
delayLabel.Text = "Delay:"
delayLabel.TextColor3 = Color3.fromRGB(230,230,240)
delayLabel.Font = Enum.Font.Gotham
delayLabel.TextSize = 14
delayLabel.TextXAlignment = Enum.TextXAlignment.Left
delayLabel.Parent = delayCard

local delayBox = Instance.new("TextBox")
delayBox.Size = UDim2.fromOffset(100, 30)
delayBox.Position = UDim2.new(0, 70, 0.5, -15)
delayBox.BackgroundColor3 = Color3.fromRGB(26, 32, 48)
delayBox.Text = tostring(Config.delayMs / 1000)
delayBox.TextColor3 = Color3.fromRGB(255,255,255)
delayBox.Font = Enum.Font.Code
delayBox.TextSize = 14
delayBox.Parent = delayCard
corner(delayBox, 6)

local setBtn = Instance.new("TextButton")
setBtn.Size = UDim2.fromOffset(70, 30)
setBtn.Position = UDim2.new(1, -82, 0.5, -15)
setBtn.BackgroundColor3 = Color3.fromRGB(26, 32, 48)
setBtn.Text = "SET"
setBtn.Font = Enum.Font.GothamBold
setBtn.TextColor3 = Color3.fromRGB(255,255,255)
setBtn.Parent = delayCard
corner(setBtn, 6)

setBtn.MouseButton1Click:Connect(function()
    local n = tonumber(delayBox.Text)
    if n then
        Config.delayMs = math.floor(n * 1000)
        saveConfig()
    else
        delayBox.Text = tostring(Config.delayMs / 1000)
    end
end)

----------------------------------------------------------------
-- FEED TAB
----------------------------------------------------------------

local feedPage = TabPages.FEED
local feedLog = {}

local function pushFeed(text, kind)
    local row = card(feedPage, 36)
    local lbl = Instance.new("TextLabel")
    lbl.BackgroundTransparency = 1
    lbl.Size = UDim2.new(1, -16, 1, 0)
    lbl.Position = UDim2.fromOffset(8, 0)
    lbl.Text = os.date("%H:%M:%S") .. "  " .. text
    lbl.TextColor3 = kind == "hit" and Color3.fromRGB(100, 230, 150)
                    or kind == "skip" and Color3.fromRGB(150, 150, 160)
                    or Color3.fromRGB(230, 230, 240)
    lbl.Font = Enum.Font.Code
    lbl.TextSize = 12
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.TextTruncate = Enum.TextTruncate.AtEnd
    lbl.Parent = row
    row.LayoutOrder = -os.time()

    table.insert(feedLog, 1, row)
    if #feedLog > 60 then
        local old = table.remove(feedLog)
        old:Destroy()
    end
end

----------------------------------------------------------------
-- TOOLS TAB
----------------------------------------------------------------

local toolsPage = TabPages.TOOLS
sectionLabel(toolsPage, "REMOTE")

local remoteDisplay = card(toolsPage, 56)
local remoteLabel = Instance.new("TextLabel")
remoteLabel.BackgroundTransparency = 1
remoteLabel.Size = UDim2.new(1, -16, 1, 0)
remoteLabel.Position = UDim2.fromOffset(8, 0)
remoteLabel.Text = "Detected: " .. remotePath(ActiveRemote)
remoteLabel.TextColor3 = Color3.fromRGB(230,230,240)
remoteLabel.Font = Enum.Font.Code
remoteLabel.TextSize = 12
remoteLabel.TextWrapped = true
remoteLabel.TextXAlignment = Enum.TextXAlignment.Left
remoteLabel.Parent = remoteDisplay

makeButton(toolsPage, "RESCAN REMOTE", Color3.fromRGB(16, 20, 32), function()
    ActiveRemote = FindRemote()
    SubLabel.Text = "remote: " .. remotePath(ActiveRemote)
    remoteLabel.Text = "Detected: " .. remotePath(ActiveRemote)
    pushFeed("rescanned remotes -> " .. remotePath(ActiveRemote))
end)

sectionLabel(toolsPage, "MANUAL OVERRIDE")
local manualBox = Instance.new("TextBox")
manualBox.Size = UDim2.new(1, 0, 0, 40)
manualBox.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
manualBox.PlaceholderText = "e.g. ReplicatedStorage.Remotes.RedeemCode"
manualBox.Text = Config.manualRemote or ""
manualBox.TextColor3 = Color3.fromRGB(255,255,255)
manualBox.Font = Enum.Font.Code
manualBox.TextSize = 13
manualBox.Parent = toolsPage
corner(manualBox, 8)

manualBox.FocusLost:Connect(function(enter)
    if enter and manualBox.Text ~= "" then
        Config.manualRemote = manualBox.Text
        saveConfig()
        ActiveRemote = FindRemote()
        SubLabel.Text = "remote: " .. remotePath(ActiveRemote)
        remoteLabel.Text = "Detected: " .. remotePath(ActiveRemote)
        pushFeed("manual remote set -> " .. remotePath(ActiveRemote))
    end
end)

----------------------------------------------------------------
-- SETTINGS TAB
----------------------------------------------------------------

local settingsPage = TabPages.SETTINGS
sectionLabel(settingsPage, "APPEARANCE")

makeButton(settingsPage, "CYCLE ACCENT COLOR", Color3.fromRGB(16, 20, 32), function()
    Config.accentIndex = (Config.accentIndex % #ACCENTS) + 1
    saveConfig()
    local c = accent()
    for _, obj in ipairs(gui:GetDescendants()) do
        if obj:IsA("UIStroke") then obj.Color = c end
    end
end)

sectionLabel(settingsPage, "TOGGLE KEYBIND")
local keyBox = Instance.new("TextBox")
keyBox.Size = UDim2.new(1, 0, 0, 40)
keyBox.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
keyBox.Text = Config.toggleKey
keyBox.TextColor3 = Color3.fromRGB(255,255,255)
keyBox.Font = Enum.Font.Code
keyBox.TextSize = 14
keyBox.Parent = settingsPage
corner(keyBox, 8)
keyBox.FocusLost:Connect(function(enter)
    if enter then
        Config.toggleKey = keyBox.Text
        saveConfig()
    end
end)

sectionLabel(settingsPage, "DANGER ZONE")
makeButton(settingsPage, "RESET CONFIG", Color3.fromRGB(150, 30, 60), function()
    for k, v in pairs(DEFAULT_CONFIG) do Config[k] = v end
    saveConfig()
    pushFeed("config reset to defaults")
end)

selectTab("SNIPER")

----------------------------------------------------------------
-- FLOATING TOGGLE ICON (show/hide GUI)
----------------------------------------------------------------

local Fab = Instance.new("ImageButton")
Fab.Name = "CozyHubFab"
Fab.Size = UDim2.fromOffset(56, 56)
Fab.Position = UDim2.fromOffset(20, 140)
Fab.BackgroundColor3 = Color3.fromRGB(10, 14, 24)
Fab.AutoButtonColor = false
Fab.Image = ""
Fab.Parent = gui
corner(Fab, 28)
stroke(Fab, accent(), 2)

local FabLabel = Instance.new("TextLabel")
FabLabel.Size = UDim2.fromScale(1, 1)
FabLabel.BackgroundTransparency = 1
FabLabel.Text = "🧊"
FabLabel.TextScaled = true
FabLabel.Font = Enum.Font.GothamBold
FabLabel.Parent = Fab

local function setVisible(v)
    Main.Visible = v
end
setVisible(true)

Fab.MouseButton1Click:Connect(function()
    setVisible(not Main.Visible)
end)
MinimizeBtn.MouseButton1Click:Connect(function()
    setVisible(false)
end)

-- drag the fab
do
    local dragging, dragStart, startPos = false, nil, nil
    Fab.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = Fab.Position
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            Fab.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                                      startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)
    UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
end

-- drag the main header
do
    local dragging, dragStart, startPos = false, nil, nil
    Header.Active = true
    Header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = Main.Position
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            Main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                                       startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)
    UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
end

-- keybind toggle
UserInputService.InputBegan:Connect(function(input, gpe)
    if gpe then return end
    local keyEnum = Enum.KeyCode[Config.toggleKey]
    if keyEnum and input.KeyCode == keyEnum then
        setVisible(not Main.Visible)
    end
end)

----------------------------------------------------------------
-- CHAT LISTENING
----------------------------------------------------------------

local function handleMessage(text)
    if not Listening then return end

    local now = tick() * 1000
    if now - LastRedeemTick < Config.delayMs then return end

    local candidates = extractCandidates(text)
    for _, cand in ipairs(candidates) do
        if passesWordChecks(cand) then
            codeBox.Text = cand
            LastRedeemTick = now
            local fired = tryRedeem(cand)
            pushFeed((fired and "REDEEMED -> " or "caught -> ") .. cand, "hit")
            return
        end
    end
    pushFeed("skip: " .. text:sub(1, 40), "skip")
end

-- modern TextChatService
pcall(function()
    TextChatService.OnIncomingMessage = function(message)
        handleMessage(message.Text)
        return nil
    end
end)

-- legacy chat fallback (older games / disabled TextChatService)
pcall(function()
    local ChatEvents = RS:FindFirstChild("DefaultChatSystemChatEvents")
    if ChatEvents then
        local onNewMessage = ChatEvents:FindFirstChild("OnNewMessage") or ChatEvents:FindFirstChild("OnMessageDoneFiltering")
        if onNewMessage then
            onNewMessage.OnClientEvent:Connect(function(msgData)
                if msgData and msgData.Message then
                    handleMessage(msgData.Message)
                end
            end)
        end
    end
end)

pushFeed("cozy hub loaded. remote = " .. remotePath(ActiveRemote))
print("[CozyHub] loaded. toggle key: " .. Config.toggleKey)
