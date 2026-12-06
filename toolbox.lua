-- ═══════════════════════════════════════════════════════════════
-- ESP 透视 v2 · Drawing 屏幕叠加（手机稳定版）
-- 纯客户端绘制，不改角色属性、不改游戏对象
-- 显示：方块框 / 名字 / 距离 / 血量条
-- ═══════════════════════════════════════════════════════════════

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CoreGui = game:GetService("CoreGui")
local cam = workspace.CurrentCamera
local lp = Players.LocalPlayer

-- ── 先彻底清掉旧实例（含上次残留）──
local function hardCleanup()
    local old = shared["ESPInstance"] or getgenv().ESPActive
    if old and type(old) == "table" then
        pcall(function()
            -- 断开所有连接
            if old.conn then old.conn:Disconnect() end
            if old.addConn then old.addConn:Disconnect() end
            if old.remConn then old.remConn:Disconnect() end
            if old.hbConn then old.hbConn:Disconnect() end
            if old.hbCharConn then old.hbCharConn:Disconnect() end
            if old.radarConn then old.radarConn:Disconnect() end
            -- 断开球和雷达的拖动连接（关键修复）
            if old.ballConns then
                for _, c in ipairs(old.ballConns) do pcall(function() c:Disconnect() end) end
            end
            if old.radarDragConns then
                for _, c in ipairs(old.radarDragConns) do pcall(function() c:Disconnect() end) end
            end
            -- 移除所有 Drawing 对象
            if old.drawings then
                for _, e in pairs(old.drawings) do
                    for _, k in ipairs({"box", "outline", "name", "dist", "healthBg", "healthBar"}) do
                        if e[k] then pcall(function() e[k]:Remove() end) end
                    end
                end
            end
            -- 还原 hitbox 尺寸
            if old.hbOriginals then
                for part, orig in pairs(old.hbOriginals) do
                    pcall(function() part.Size = orig end)
                    pcall(function() part.Transparency = 1 end)
                end
            end
            -- 销毁 GUI
            if old.gui then pcall(function() old.gui:Destroy() end) end
            if old.radarGui then pcall(function() old.radarGui:Destroy() end) end
        end)
    end
    -- 兜底：直接按名字找并删除
    for _, parent in ipairs({CoreGui, lp:FindFirstChild("PlayerGui")}) do
        if parent then
            for _, n in ipairs({"ESPPanel", "ESPRadar", "ESPBall", "ESPExpanded"}) do
                local g = parent:FindFirstChild(n)
                if g then pcall(function() g:Destroy() end) end
            end
        end
    end
    shared["ESPInstance"] = nil
    getgenv().ESPActive = nil
end
hardCleanup()

-- ══════════ 状态 ══════════
local ESP = {
    enabled = true,
    showBox = true,
    showName = true,
    showDist = true,
    showHealth = true,
    maxDist = 800,
    drawings = {},
    conn = nil,
    gui = nil,
    -- ── 人物范围（受击盒放大）──
    hbEnabled = true,
    hbScale = 2.5,
    hbShow = true,
    hbIncludeSelf = false,
    hbHead = true,        -- 放大头部 hitbox
    hbTorso = true,       -- 放大躯干 hitbox
    hbOnlyOne = false,    -- 只放大一块（测试用）
    hbOriginals = {},
    hbConn = nil,
    -- ── 雷达 ──
    radarEnabled = true,
    radarSize = 150,
    radarRange = 300,
    radarRotate = true,
    radarGui = nil,
    radarConn = nil,
    radarDots = {},
}
shared["ESPInstance"] = ESP
getgenv().ESPActive = ESP

local BOX_COLOR = Color3.fromRGB(0, 255, 130)
local NAME_COLOR = Color3.fromRGB(255, 255, 255)
local DIST_COLOR = Color3.fromRGB(190, 190, 210)
local ALERT_COLOR = Color3.fromRGB(255, 70, 70)

-- ══════════ 配置保存/读取 ══════════
local CONFIG_FILE = "operit_esp_config.json"

local function serialize(v, indent)
    indent = indent or ""
    local t = type(v)
    if t == "number" then
        return tostring(v)
    elseif t == "boolean" then
        return tostring(v)
    elseif t == "string" then
        return string.format("%q", v)
    elseif t == "table" then
        local parts = {}
        local ni = indent .. "  "
        for k, val in pairs(v) do
            local key
            if type(k) == "string" and k:match("^[%a_][%w_]*$") then
                key = k
            else
                key = "[" .. serialize(k, ni) .. "]"
            end
            table.insert(parts, ni .. key .. " = " .. serialize(val, ni))
        end
        if #parts == 0 then return "{}" end
        return "{\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "}"
    end
    return "nil"
end

local function saveConfig()
    local data = {
        showBox = ESP.showBox,
        showName = ESP.showName,
        showDist = ESP.showDist,
        showHealth = ESP.showHealth,
        maxDist = ESP.maxDist,
        hbEnabled = ESP.hbEnabled,
        hbScale = ESP.hbScale,
        hbShow = ESP.hbShow,
        hbIncludeSelf = ESP.hbIncludeSelf,
        hbHead = ESP.hbHead,        -- 补：头部开关
        hbTorso = ESP.hbTorso,      -- 补：躯干开关
        radarEnabled = ESP.radarEnabled,
        radarSize = ESP.radarSize,
        radarRange = ESP.radarRange,
        minimized = ESP.minimized or false,
        currentPage = ESP.currentPage or "visual",   -- 补：当前标签页
        ballPosX = ESP.ballPosX,    -- 补：球的位置
        ballPosY = ESP.ballPosY,
    }
    local ok = pcall(function()
        if writefile then
            writefile(CONFIG_FILE, serialize(data, ""))
            return true
        end
        return false
    end)
    return ok
end

local function loadConfig()
    local ok, content = pcall(function()
        if isfile and isfile(CONFIG_FILE) and readfile then
            return readfile(CONFIG_FILE)
        end
        return nil
    end)
    if not ok or not content or #content < 5 then return false end

    local fn = loadstring or load
    local chunk = fn and fn("return " .. content)
    if not chunk then return false end
    local sok, data = pcall(chunk)
    if not sok or type(data) ~= "table" then return false end

    -- 逐项应用（带类型校验）
    local function num(k, min, max)
        if type(data[k]) == "number" then
            ESP[k] = math.clamp(data[k], min, max)
        end
    end
    local function bool(k)
        if type(data[k]) == "boolean" then ESP[k] = data[k] end
    end

    bool("showBox") bool("showName") bool("showDist") bool("showHealth")
    num("maxDist", 50, 5000)
    bool("hbEnabled") num("hbScale", 1, 20)
    bool("hbShow") bool("hbIncludeSelf")
    bool("hbHead") bool("hbTorso")        -- 补：头/躯干
    bool("radarEnabled") num("radarSize", 80, 400) num("radarRange", 50, 2000)
    bool("minimized")
    -- 补：当前页 + 球位置
    if type(data.currentPage) == "string" then ESP.currentPage = data.currentPage end
    if type(data.ballPosX) == "number" then ESP.ballPosX = data.ballPosX end
    if type(data.ballPosY) == "number" then ESP.ballPosY = data.ballPosY end

    print("[ESP] 已读取保存的配置")
    return true
end

local hasSavedConfig = loadConfig()

local FIELDS = {"box", "outline", "name", "dist", "healthBg", "healthBar"}

local function newObj(class)
    local ok, obj = pcall(function() return Drawing.new(class) end)
    if ok then return obj end
    return nil
end

local function createESP(player)
    if player == lp then return nil end
    local e = {}

    e.box = newObj("Square")
    if e.box then
        e.box.Thickness = 1.5
        e.box.Color = BOX_COLOR
        e.box.Filled = false
        e.box.Visible = false
    end

    e.outline = newObj("Square")
    if e.outline then
        e.outline.Thickness = 3
        e.outline.Color = Color3.fromRGB(0, 0, 0)
        e.outline.Filled = false
        e.outline.Visible = false
    end

    e.name = newObj("Text")
    if e.name then
        e.name.Size = 15
        e.name.Center = true
        e.name.Outline = true
        e.name.OutlineColor = Color3.fromRGB(0, 0, 0)
        e.name.Color = NAME_COLOR
        e.name.Font = 2
        e.name.Visible = false
    end

    e.dist = newObj("Text")
    if e.dist then
        e.dist.Size = 13
        e.dist.Center = true
        e.dist.Outline = true
        e.dist.OutlineColor = Color3.fromRGB(0, 0, 0)
        e.dist.Color = DIST_COLOR
        e.dist.Font = 2
        e.dist.Visible = false
    end

    e.healthBg = newObj("Square")
    if e.healthBg then
        e.healthBg.Thickness = 1
        e.healthBg.Color = Color3.fromRGB(25, 25, 25)
        e.healthBg.Filled = true
        e.healthBg.Visible = false
    end

    e.healthBar = newObj("Square")
    if e.healthBar then
        e.healthBar.Thickness = 1
        e.healthBar.Color = Color3.fromRGB(0, 220, 90)
        e.healthBar.Filled = true
        e.healthBar.Visible = false
    end

    return e
end

local function hideAll(e)
    for _, k in ipairs(FIELDS) do
        if e[k] then e[k].Visible = false end
    end
end

local function removeESP(player)
    local e = ESP.drawings[player]
    if not e then return end
    for _, k in ipairs(FIELDS) do
        if e[k] then pcall(function() e[k]:Remove() end) end
    end
    ESP.drawings[player] = nil
end

local function renderPlayer(player)
    if not ESP.enabled or player == lp then
        if ESP.drawings[player] then hideAll(ESP.drawings[player]) end
        return
    end

    local e = ESP.drawings[player]
    if not e then
        e = createESP(player)
        if not e then return end
        ESP.drawings[player] = e
    end

    local char = player.Character
    if not char then hideAll(e) return end

    local hrp = char:FindFirstChild("HumanoidRootPart")
    local head = char:FindFirstChild("Head")
    local hum = char:FindFirstChildOfClass("Humanoid")
    if not hrp or not head or not hum or hum.Health <= 0 then
        hideAll(e)
        return
    end

    local myChar = lp.Character
    local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
    local dist = myHrp and (hrp.Position - myHrp.Position).Magnitude or 0
    if dist > ESP.maxDist then hideAll(e) return end

    local rootPos, rootOn = cam:WorldToViewportPoint(hrp.Position)
    if not rootOn then hideAll(e) return end

    local headPos, headOn = cam:WorldToViewportPoint(head.Position + Vector3.new(0, 0.6, 0))
    local footPos, footOn = cam:WorldToViewportPoint(hrp.Position - Vector3.new(0, 3, 0))
    if not headOn or not footOn then hideAll(e) return end

    local height = math.abs(footPos.Y - headPos.Y)
    local width = height * 0.55
    if height < 3 then hideAll(e) return end

    local x = headPos.X - width / 2
    local y = headPos.Y

    local hpRatio = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
    local barColor = Color3.fromRGB(0, 220, 90)
    if hpRatio < 0.3 then
        barColor = ALERT_COLOR
    elseif hpRatio < 0.6 then
        barColor = Color3.fromRGB(255, 190, 60)
    end

    if ESP.showBox then
        if e.outline then
            e.outline.Position = Vector2.new(x - 1, y - 1)
            e.outline.Size = Vector2.new(width + 2, height + 2)
            e.outline.Visible = true
        end
        if e.box then
            e.box.Position = Vector2.new(x, y)
            e.box.Size = Vector2.new(width, height)
            e.box.Color = BOX_COLOR
            e.box.Visible = true
        end
    else
        if e.box then e.box.Visible = false end
        if e.outline then e.outline.Visible = false end
    end

    if ESP.showName and e.name then
        e.name.Text = player.Name
        e.name.Position = Vector2.new(rootPos.X, y - 18)
        e.name.Color = (hpRatio < 0.3) and ALERT_COLOR or NAME_COLOR
        e.name.Visible = true
    elseif e.name then
        e.name.Visible = false
    end

    if ESP.showDist and e.dist then
        e.dist.Text = string.format("%d m", math.floor(dist))
        e.dist.Position = Vector2.new(rootPos.X, y + height + 3)
        e.dist.Visible = true
    elseif e.dist then
        e.dist.Visible = false
    end

    if ESP.showHealth and e.healthBg and e.healthBar then
        local barW = 3
        local barX = x - barW - 4
        e.healthBg.Position = Vector2.new(barX, y)
        e.healthBg.Size = Vector2.new(barW, height)
        e.healthBg.Visible = true
        local hH = math.max(height * hpRatio, 1)
        e.healthBar.Position = Vector2.new(barX, y + (height - hH))
        e.healthBar.Size = Vector2.new(barW, hH)
        e.healthBar.Color = barColor
        e.healthBar.Visible = true
    else
        if e.healthBg then e.healthBg.Visible = false end
        if e.healthBar then e.healthBar.Visible = false end
    end
end

-- 主循环
ESP.conn = RunService.RenderStepped:Connect(function()
    for _, p in ipairs(Players:GetPlayers()) do
        local ok = pcall(renderPlayer, p)
        if not ok then end
    end
end)

ESP.addConn = Players.PlayerAdded:Connect(function(p)
    if p ~= lp then ESP.drawings[p] = createESP(p) end
end)
ESP.remConn = Players.PlayerRemoving:Connect(function(p)
    removeESP(p)
end)

-- ══════════ 人物范围（受击盒放大）══════════
local function isHitboxPart(part)
    return part.Name:lower():find("hitbox") ~= nil
end

-- 判断该 hitbox 是否应该被放大（区分头部/躯干）
local function shouldScalePart(part)
    local n = part.Name:lower()
    if n:find("head") then
        return ESP.hbHead
    elseif n:find("root") or n:find("torso") or n:find("body") then
        return ESP.hbTorso
    end
    return true   -- 其它 hitbox 默认放大
end

local function hbRemember(part)
    if not ESP.hbOriginals[part] then
        ESP.hbOriginals[part] = part.Size
    end
end

local function hbScaleChar(char)
    if not char then return end
    for _, part in ipairs(char:GetDescendants()) do
        if part:IsA("BasePart") and isHitboxPart(part) then
            if not shouldScalePart(part) then
                -- 这块不该放大 → 确保还原
                local o = ESP.hbOriginals[part]
                if o then
                    pcall(function() part.Size = o end)
                end
                pcall(function()
                    part.Transparency = 1
                    part.Material = Enum.Material.SmoothPlastic
                end)
            else
                hbRemember(part)
                local o = ESP.hbOriginals[part]
                local s = ESP.hbScale
                pcall(function()
                    part.Size = Vector3.new(o.X * s, o.Y * s, o.Z * s)
                    part.CanCollide = false
                    part.Massless = true
                    if ESP.hbShow then
                        part.Transparency = 0.72
                        part.Color = Color3.fromRGB(255, 60, 60)
                        part.Material = Enum.Material.Neon
                    else
                        part.Transparency = 1
                        part.Material = Enum.Material.SmoothPlastic
                    end
                end)
            end
        end
    end
end

local function hbRestoreChar(char)
    if not char then return end
    for _, part in ipairs(char:GetDescendants()) do
        if part:IsA("BasePart") and isHitboxPart(part) then
            local o = ESP.hbOriginals[part]
            if o then
                pcall(function() part.Size = o end)
                ESP.hbOriginals[part] = nil
            end
            pcall(function() part.Transparency = 1 end)
        end
    end
end

function ESP.hbRefreshAll()
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then
            -- 判断这个角色该不该放大
            local shouldScale = ESP.hbEnabled and (p ~= lp or ESP.hbIncludeSelf)
            if shouldScale then
                hbScaleChar(p.Character)
            else
                -- 不该放大：必须主动还原（关键修复）
                hbRestoreChar(p.Character)
            end
        end
    end
end

-- 新角色自动处理
ESP.hbCharConn = Players.PlayerAdded:Connect(function(p)
    p.CharacterAdded:Connect(function(char)
        task.wait(0.4)
        if ESP.hbEnabled and (p ~= lp or ESP.hbIncludeSelf) then hbScaleChar(char) end
    end)
end)
for _, p in ipairs(Players:GetPlayers()) do
    p.CharacterAdded:Connect(function(char)
        task.wait(0.4)
        if ESP.hbEnabled and (p ~= lp or ESP.hbIncludeSelf) then hbScaleChar(char) end
    end)
end

-- 维持循环（游戏可能重置尺寸）
ESP.hbConn = RunService.Heartbeat:Connect(function()
    if not ESP.hbEnabled then return end
    for _, p in ipairs(Players:GetPlayers()) do
        -- 关键：自己且没开 hbIncludeSelf → 跳过且还原
        local shouldScale = (p ~= lp) or ESP.hbIncludeSelf
        if p.Character then
            if shouldScale then
                for _, part in ipairs(p.Character:GetDescendants()) do
                    if part:IsA("BasePart") and isHitboxPart(part) then
                        if not shouldScalePart(part) then
                            -- 不该放大的那块 → 强制还原
                            local o = ESP.hbOriginals[part]
                            if o and (part.Size - o).Magnitude > 0.05 then
                                pcall(function() part.Size = o end)
                            end
                            if part.Transparency ~= 1 or part.Material == Enum.Material.Neon then
                                pcall(function()
                                    part.Transparency = 1
                                    part.Material = Enum.Material.SmoothPlastic
                                end)
                            end
                        else
                            local o = ESP.hbOriginals[part]
                            if o then
                                local s = ESP.hbScale
                                local want = Vector3.new(o.X * s, o.Y * s, o.Z * s)
                                if (part.Size - want).Magnitude > 0.05 then
                                    pcall(function() part.Size = want end)
                                end
                                if ESP.hbShow then
                                    if part.Transparency ~= 0.72 or part.Material ~= Enum.Material.Neon then
                                        pcall(function()
                                            part.Transparency = 0.72
                                            part.Material = Enum.Material.Neon
                                            part.Color = Color3.fromRGB(255, 60, 60)
                                        end)
                                    end
                                else
                                    if part.Transparency ~= 1 or part.Material == Enum.Material.Neon then
                                        pcall(function()
                                            part.Transparency = 1
                                            part.Material = Enum.Material.SmoothPlastic
                                        end)
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end)

-- 初始化：立即放大现有敌人
ESP.hbRefreshAll()

-- ══════════ 雷达 ══════════
-- 原理：以自己为中心，把敌人的世界坐标投影到小地图圆盘上
-- 始终保持「上方 = 你的朝向前方」
local radarGui = Instance.new("ScreenGui")
radarGui.Name = "ESPRadar"
radarGui.ResetOnSpawn = false
radarGui.DisplayOrder = 997
radarGui.IgnoreGuiInset = true
local okR = pcall(function() radarGui.Parent = CoreGui end)
if not okR or not radarGui.Parent then
    radarGui.Parent = lp:FindFirstChild("PlayerGui") or lp:WaitForChild("PlayerGui")
end
ESP.radarGui = radarGui

-- 雷达容器
local radarFrame = Instance.new("Frame")
radarFrame.Name = "RadarFrame"
radarFrame.Size = UDim2.new(0, ESP.radarSize, 0, ESP.radarSize)
radarFrame.Position = UDim2.new(0, 20, 0.5, -ESP.radarSize / 2)
radarFrame.BackgroundColor3 = Color3.fromRGB(12, 18, 22)
radarFrame.BackgroundTransparency = 0.25
radarFrame.BorderSizePixel = 0
radarFrame.ClipsDescendants = true
radarFrame.Parent = radarGui
local radarCorner = Instance.new("UICorner")
radarCorner.CornerRadius = UDim.new(0.5, 0)
radarCorner.Parent = radarFrame
local radarStroke = Instance.new("UIStroke")
radarStroke.Color = Color3.fromRGB(0, 200, 140)
radarStroke.Thickness = 1.5
radarStroke.Transparency = 0.3
radarStroke.Parent = radarFrame

-- ══════════ 雷达拖动（手机可拖） ══════════
local UIS = game:GetService("UserInputService")
local dragStart = nil
local startPos = nil
local isDragging = false

radarFrame.Active = true
radarFrame.Interactable = true

-- 用一个透明按钮覆盖雷达作为拖动热区（避免点到圆内小点拦截）
local dragZone = Instance.new("TextButton")
dragZone.Name = "RadarDragZone"
dragZone.Size = UDim2.new(1, 0, 1, 0)
dragZone.BackgroundTransparency = 1
dragZone.Text = ""
dragZone.ZIndex = 1
dragZone.AutoButtonColor = false
dragZone.Parent = radarFrame

local function beginDrag(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        dragStart = Vector2.new(input.Position.X, input.Position.Y)
        startPos = radarFrame.Position
        isDragging = true
    end
end

local function moveDrag(input)
    if not isDragging or not dragStart or not startPos then return end
    local now = Vector2.new(input.Position.X, input.Position.Y)
    local delta = now - dragStart
    radarFrame.Position = UDim2.new(
        startPos.X.Scale, startPos.X.Offset + delta.X,
        startPos.Y.Scale, startPos.Y.Offset + delta.Y
    )
    ESP.radarPos = radarFrame.Position
end

local function endDrag()
    isDragging = false
    dragStart = nil
    startPos = nil
    if radarFrame then
        ESP.radarPos = radarFrame.Position
    end
end

ESP.radarDragConns = {}
table.insert(ESP.radarDragConns, dragZone.InputBegan:Connect(beginDrag))
table.insert(ESP.radarDragConns, UIS.InputChanged:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseMovement
        or input.UserInputType == Enum.UserInputType.Touch then
        moveDrag(input)
    end
end))
table.insert(ESP.radarDragConns, UIS.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        endDrag()
    end
end))

-- 还原位置（双指／双击标题可复位，这里用右键或长按）
dragZone.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton2 then
        radarFrame.Position = UDim2.new(0, 20, 0.5, -ESP.radarSize / 2)
    end
end)

-- 中心点（自己）
local selfDot = Instance.new("Frame")
selfDot.Size = UDim2.new(0, 8, 0, 8)
selfDot.Position = UDim2.new(0.5, -4, 0.5, -4)
selfDot.BackgroundColor3 = Color3.fromRGB(80, 255, 180)
selfDot.BorderSizePixel = 0
selfDot.Parent = radarFrame
local selfCorner = Instance.new("UICorner")
selfCorner.CornerRadius = UDim.new(0.5, 0)
selfCorner.Parent = selfDot

-- 朝向指示（三角形用 Frame 旋转模拟，简单用一条短线）
local dirLine = Instance.new("Frame")
dirLine.Size = UDim2.new(0, 2, 0, 14)
dirLine.Position = UDim2.new(0.5, -1, 0.5, -18)
dirLine.BackgroundColor3 = Color3.fromRGB(80, 255, 180)
dirLine.BackgroundTransparency = 0.4
dirLine.BorderSizePixel = 0
dirLine.Parent = radarFrame

-- 距离刻度圈
for i = 1, 2 do
    local ring = Instance.new("Frame")
    ring.Size = UDim2.new(0, ESP.radarSize * (i / 3), 0, ESP.radarSize * (i / 3))
    ring.AnchorPoint = Vector2.new(0.5, 0.5)
    ring.Position = UDim2.new(0.5, 0, 0.5, 0)
    ring.BackgroundTransparency = 1
    ring.BorderSizePixel = 0
    ring.Parent = radarFrame
    local rc = Instance.new("UICorner")
    rc.CornerRadius = UDim.new(0.5, 0)
    rc.Parent = ring
    local rs = Instance.new("UIStroke")
    rs.Color = Color3.fromRGB(0, 200, 140)
    rs.Thickness = 1
    rs.Transparency = 0.78
    rs.Parent = ring
end

-- 距离标签
local distLbl = Instance.new("TextLabel")
distLbl.Size = UDim2.new(1, 0, 0, 14)
distLbl.Position = UDim2.new(0, 0, 1, -15)
distLbl.BackgroundTransparency = 1
distLbl.Font = Enum.Font.Code
distLbl.TextSize = 10
distLbl.TextColor3 = Color3.fromRGB(0, 220, 150)
distLbl.TextTransparency = 0.35
distLbl.Text = ESP.radarRange .. "m"
distLbl.Parent = radarFrame

-- 单个玩家小点（池化复用）
local dotPool = {}
local function getDot(i)
    if dotPool[i] then return dotPool[i] end
    local d = Instance.new("Frame")
    d.Size = UDim2.new(0, 6, 0, 6)
    d.AnchorPoint = Vector2.new(0.5, 0.5)
    d.BorderSizePixel = 0
    d.BackgroundColor3 = Color3.fromRGB(255, 80, 80)
    d.Visible = false
    d.Parent = radarFrame
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0.5, 0)
    c.Parent = d
    local s = Instance.new("UIStroke")
    s.Color = Color3.fromRGB(0, 0, 0)
    s.Thickness = 1
    s.Transparency = 0.5
    s.Parent = d
    dotPool[i] = d
    return d
end

-- 隐藏所有池
local function hideAllDots()
    for _, d in ipairs(dotPool) do d.Visible = false end
end

-- 投影计算
function ESP.radarUpdate()
    if not ESP.radarEnabled then
        hideAllDots()
        return
    end
    local myChar = lp.Character
    local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
    if not myHrp or not cam then hideAllDots() return end

    local origin = myHrp.Position
    -- 用相机水平朝向（更能反映你正在看的方向）
    local look = cam.CFrame.LookVector
    local fwd = Vector3.new(look.X, 0, look.Z)
    if fwd.Magnitude < 0.01 then
        fwd = Vector3.new(0, 0, -1)
    else
        fwd = fwd.Unit
    end
    local right = Vector3.new(fwd.Z, 0, -fwd.X)  -- 右方向

    local radius = ESP.radarSize / 2 - 6
    local rng = ESP.radarRange
    local idx = 0

    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= lp then
            local char = p.Character
            local hrp = char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("UpperTorso"))
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            if hrp and hum and hum.Health > 0 then
                local rel = hrp.Position - origin
                local dist = Vector3.new(rel.X, 0, rel.Z).Magnitude
                if dist <= rng then
                    idx = idx + 1
                    local dot = getDot(idx)
                    -- 投影到 2D（前 = 上，右 = 右）
                    local fx = rel.X * fwd.X + rel.Z * fwd.Z      -- 前向分量
                    local rx = rel.X * right.X + rel.Z * right.Z  -- 右向分量
                    local px = (rx / rng) * radius
                    local py = -(fx / rng) * radius   -- 屏幕 y 向下，前方在顶部
                    -- 限制在圆内
                    local m = math.sqrt(px * px + py * py)
                    if m > radius then
                        px = px / m * radius
                        py = py / m * radius
                    end
                    dot.Position = UDim2.new(0.5, px, 0.5, py)
                    -- 血量颜色
                    local ratio = hum.Health / math.max(hum.MaxHealth, 1)
                    dot.BackgroundColor3 = (ratio < 0.3) and Color3.fromRGB(255, 50, 50)
                        or (ratio < 0.6) and Color3.fromRGB(255, 180, 60)
                        or Color3.fromRGB(255, 100, 100)
                    dot.Size = UDim2.new(0, 6, 0, 6)
                    dot.Visible = true
                end
            end
        end
    end
    -- 隐藏多余的
    for i = idx + 1, #dotPool do
        if dotPool[i] then dotPool[i].Visible = false end
    end
    distLbl.Text = rng .. "m"
end

-- 雷达主循环
ESP.radarConn = RunService.Heartbeat:Connect(function()
    local ok = pcall(ESP.radarUpdate)
    if not ok then end
end)


-- ══════════ 控制面板 · 悬浮球版（无雷达） ══════════
local pg = lp:FindFirstChild("PlayerGui") or lp:WaitForChild("PlayerGui")
local sg = Instance.new("ScreenGui")
sg.Name = "ESPPanel"
sg.ResetOnSpawn = false
sg.DisplayOrder = 999
sg.IgnoreGuiInset = true
local okParent = pcall(function() sg.Parent = CoreGui end)
if not okParent or not sg.Parent then
    sg.Parent = pg
end
ESP.gui = sg

-- 顺便关掉旧雷达
if ESP.radarGui then
    pcall(function() ESP.radarGui:Destroy() end)
    ESP.radarGui = nil
end
if ESP.radarConn then
    pcall(function() ESP.radarConn:Disconnect() end)
    ESP.radarConn = nil
end
ESP.radarEnabled = false

-- ══════════ 悬浮球 ══════════
local BALL_SIZE = 52
local VIEW = workspace.CurrentCamera.ViewportSize

-- 恢复上次保存的位置（如果有）
local initBallX = ESP.ballPosX or 20
local initBallY = ESP.ballPosY or (VIEW.Y / 2 - BALL_SIZE / 2)
-- 边界钳制，防止保存的位置超出当前屏幕
initBallX = math.clamp(initBallX, 0, math.max(0, VIEW.X - BALL_SIZE))
initBallY = math.clamp(initBallY, 0, math.max(0, VIEW.Y - BALL_SIZE))

local ball = Instance.new("TextButton")
ball.Name = "ESPBall"
ball.Size = UDim2.new(0, BALL_SIZE, 0, BALL_SIZE)
ball.Position = UDim2.new(0, initBallX, 0, initBallY)
ball.BackgroundColor3 = Color3.fromRGB(20, 22, 30)
ball.BackgroundTransparency = 0.1
ball.BorderSizePixel = 0
ball.Text = "◈"
ball.Font = Enum.Font.GothamBold
ball.TextSize = 22
ball.TextColor3 = Color3.fromRGB(0, 255, 140)
ball.AutoButtonColor = false
ball.Active = true
ball.Parent = sg

local ballCorner = Instance.new("UICorner")
ballCorner.CornerRadius = UDim.new(1, 0)
ballCorner.Parent = ball

local ballStroke = Instance.new("UIStroke")
ballStroke.Color = Color3.fromRGB(0, 220, 130)
ballStroke.Thickness = 2
ballStroke.Transparency = 0.25
ballStroke.Parent = ball

-- 球内小状态点（有敌人在附近时亮）
local dot = Instance.new("Frame")
dot.Size = UDim2.new(0, 8, 0, 8)
dot.Position = UDim2.new(1, -13, 0, 5)
dot.BackgroundColor3 = Color3.fromRGB(255, 80, 80)
dot.BorderSizePixel = 0
dot.Visible = false
dot.Parent = ball
local dotC = Instance.new("UICorner")
dotC.CornerRadius = UDim.new(1, 0)
dotC.Parent = dot

-- ══════════ 展开面板 ══════════
local PANEL_W = 200
local panel = Instance.new("Frame")
panel.Name = "ESPExpanded"
panel.Size = UDim2.new(0, PANEL_W, 0, 340)
panel.Position = UDim2.new(0, 20, 0, 60)
panel.BackgroundColor3 = Color3.fromRGB(16, 16, 22)
panel.BackgroundTransparency = 0.06
panel.BorderSizePixel = 0
panel.Visible = false
panel.Active = true
panel.Parent = sg
local pc = Instance.new("UICorner")
pc.CornerRadius = UDim.new(0, 12)
pc.Parent = panel
local pStroke = Instance.new("UIStroke")
pStroke.Color = Color3.fromRGB(0, 200, 130)
pStroke.Thickness = 1.5
pStroke.Transparency = 0.55
pStroke.Parent = panel

-- 标题栏（可拖）
local titleBar = Instance.new("Frame")
titleBar.Size = UDim2.new(1, 0, 0, 28)
titleBar.BackgroundTransparency = 1
titleBar.Active = true
titleBar.Parent = panel

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -60, 0, 28)
title.Position = UDim2.new(0, 12, 0, 0)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBold
title.TextSize = 13
title.TextColor3 = Color3.fromRGB(0, 255, 140)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Text = "◈ TOOLBOX"
title.Parent = titleBar

-- 收起按钮
local collapseBtn = Instance.new("TextButton")
collapseBtn.Size = UDim2.new(0, 24, 0, 20)
collapseBtn.Position = UDim2.new(1, -32, 0, 4)
collapseBtn.BackgroundColor3 = Color3.fromRGB(45, 45, 58)
collapseBtn.BorderSizePixel = 0
collapseBtn.Font = Enum.Font.GothamBold
collapseBtn.TextSize = 14
collapseBtn.TextColor3 = Color3.fromRGB(220, 220, 230)
collapseBtn.Text = "×"
collapseBtn.AutoButtonColor = false
collapseBtn.Parent = titleBar
local cbC = Instance.new("UICorner")
cbC.CornerRadius = UDim.new(0, 5)
cbC.Parent = collapseBtn

-- ══════════ 标签栏 ══════════
local TAB_Y = 30
local TAB_H = 26
local tabBar = Instance.new("Frame")
tabBar.Size = UDim2.new(1, -16, 0, TAB_H)
tabBar.Position = UDim2.new(0, 8, 0, TAB_Y)
tabBar.BackgroundTransparency = 1
tabBar.Parent = panel

local content = Instance.new("Frame")
content.Size = UDim2.new(1, -16, 0, 236)
content.Position = UDim2.new(0, 8, 0, TAB_Y + TAB_H + 4)
content.BackgroundColor3 = Color3.fromRGB(24, 24, 32)
content.BackgroundTransparency = 0.2
content.BorderSizePixel = 0
content.ClipsDescendants = true
content.Parent = panel
local cC = Instance.new("UICorner")
cC.CornerRadius = UDim.new(0, 8)
cC.Parent = content

-- 关闭按钮
local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.new(1, -16, 0, 26)
closeBtn.Position = UDim2.new(0, 8, 0, TAB_Y + TAB_H + 4 + 236 + 4)
closeBtn.BackgroundColor3 = Color3.fromRGB(90, 35, 45)
closeBtn.BorderSizePixel = 0
closeBtn.Font = Enum.Font.GothamMedium
closeBtn.TextSize = 11
closeBtn.TextColor3 = Color3.fromRGB(255, 200, 200)
closeBtn.Text = "还原并关闭"
closeBtn.AutoButtonColor = false
closeBtn.Parent = panel
local closeC = Instance.new("UICorner")
closeC.CornerRadius = UDim.new(0, 6)
closeC.Parent = closeBtn

local PANEL_H = TAB_Y + TAB_H + 4 + 236 + 4 + 26 + 8
panel.Size = UDim2.new(0, PANEL_W, 0, PANEL_H)
panel.Position = UDim2.new(0, 20, 0, 60)

-- ══════════ 控件工厂 ══════════
local function mkBtn(parent, text, x, y, w, h, color, cb)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(0, w, 0, h)
    b.Position = UDim2.new(0, x, 0, y)
    b.BackgroundColor3 = color
    b.BorderSizePixel = 0
    b.Font = Enum.Font.GothamMedium
    b.TextSize = 11
    b.TextColor3 = Color3.fromRGB(235, 235, 240)
    b.Text = text
    b.AutoButtonColor = false
    b.Parent = parent
    local cc = Instance.new("UICorner")
    cc.CornerRadius = UDim.new(0, 5)
    cc.Parent = b
    b.MouseButton1Click:Connect(cb)
    return b
end

local function mkLbl(parent, text, x, y, w, h, color, size)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(0, w, 0, h)
    l.Position = UDim2.new(0, x, 0, y)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Code
    l.TextSize = size or 11
    l.TextColor3 = color
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Text = text
    l.Parent = parent
    return l
end

-- ══════════ 两个页面 ══════════
local pageVisual = Instance.new("Frame")
pageVisual.Size = UDim2.new(1, 0, 1, 0)
pageVisual.BackgroundTransparency = 1
pageVisual.Parent = content

local pageHitbox = Instance.new("Frame")
pageHitbox.Size = UDim2.new(1, 0, 1, 0)
pageHitbox.BackgroundTransparency = 1
pageHitbox.Visible = false
pageHitbox.Parent = content

local tabVisual = mkBtn(tabBar, "透视", 0, 0, 90, TAB_H, Color3.fromRGB(30, 110, 75), function() end)
local tabHitbox = mkBtn(tabBar, "人物范围", 94, 0, 90, TAB_H, Color3.fromRGB(46, 40, 44), function() end)

local function switchPage(name)
    ESP.currentPage = name
    pageVisual.Visible = (name == "visual")
    pageHitbox.Visible = (name == "hitbox")
    tabVisual.BackgroundColor3 = (name == "visual") and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44)
    tabHitbox.BackgroundColor3 = (name == "hitbox") and Color3.fromRGB(150, 50, 55) or Color3.fromRGB(46, 40, 44)
end
ESP.switchPage = switchPage
tabVisual.MouseButton1Click:Connect(function() switchPage("visual") end)
tabHitbox.MouseButton1Click:Connect(function() switchPage("hitbox") end)

-- ══════════ 页面 1：透视 ══════════
local VY = 8

local function mkESPToggle(text, x, y, w, key)
    local b = mkBtn(pageVisual, text, x, y, w, 28, Color3.fromRGB(40, 40, 52), function()
        ESP[key] = not ESP[key]
        b.Text = (ESP[key] and "✓ " or "○ ") .. text
        b.BackgroundColor3 = ESP[key] and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(40, 40, 52)
        print("[ESP] " .. text .. " = " .. tostring(ESP[key]))
    end)
    b.Text = (ESP[key] and "✓ " or "○ ") .. text
    b.BackgroundColor3 = ESP[key] and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(40, 40, 52)
    return b
end

mkESPToggle("方块框", 8, VY, 88, "showBox")
mkESPToggle("名字", 100, VY, 88, "showName")
mkESPToggle("距离", 8, VY + 34, 88, "showDist")
mkESPToggle("血量条", 100, VY + 34, 88, "showHealth")

local espRangeLbl = mkLbl(pageVisual, "范围 " .. ESP.maxDist .. " m", 8, VY + 70, 180, 18, Color3.fromRGB(255, 220, 100), 12)
mkBtn(pageVisual, "−200", 8, VY + 92, 88, 26, Color3.fromRGB(45, 45, 58), function()
    ESP.maxDist = math.clamp(ESP.maxDist - 200, 50, 5000)
    espRangeLbl.Text = "范围 " .. ESP.maxDist .. " m"
end)
mkBtn(pageVisual, "+200", 100, VY + 92, 88, 26, Color3.fromRGB(45, 45, 58), function()
    ESP.maxDist = math.clamp(ESP.maxDist + 200, 50, 5000)
    espRangeLbl.Text = "范围 " .. ESP.maxDist .. " m"
end)

local espCountLbl = mkLbl(pageVisual, "追踪 0 人", 8, VY + 126, 180, 18, Color3.fromRGB(150, 150, 170), 11)
espCountLbl.TextXAlignment = Enum.TextXAlignment.Center

mkBtn(pageVisual, "保存设置", 8, VY + 152, 88, 26, Color3.fromRGB(35, 90, 130), function()
    local ok = saveConfig()
    print("[ESP] " .. (ok and "配置已保存" or "保存失败"))
end)
local resetBtn1
resetBtn1 = mkBtn(pageVisual, "重置默认", 100, VY + 152, 88, 26, Color3.fromRGB(70, 55, 45), function()
    ESP.showBox = true ESP.showName = true ESP.showDist = true ESP.showHealth = true
    ESP.maxDist = 800
    ESP.hbEnabled = true ESP.hbScale = 2.0 ESP.hbShow = true ESP.hbIncludeSelf = false
    ESP.hbHead = true ESP.hbTorso = true
    ESP.hbRefreshAll()
    resetBtn1.Text = "已重置"
    task.delay(1.5, function()
        if resetBtn1 and resetBtn1.Parent then resetBtn1.Text = "重置默认" end
    end)
end)

-- ══════════ 页面 2：人物范围 ══════════
local HY = 8

local hbToggle
hbToggle = mkBtn(pageHitbox, "■ 放大中 2.0x", 8, HY, 180, 30, Color3.fromRGB(150, 50, 55), function()
    ESP.hbEnabled = not ESP.hbEnabled
    ESP.hbRefreshAll()
    if not ESP.hbEnabled then
        for _, p in ipairs(Players:GetPlayers()) do
            if p.Character then
                for _, part in ipairs(p.Character:GetDescendants()) do
                    if part:IsA("BasePart") and isHitboxPart(part) then
                        pcall(function()
                            part.Transparency = 1
                            part.Material = Enum.Material.SmoothPlastic
                        end)
                    end
                end
            end
        end
    end
    print("[ESP] 人物范围 = " .. tostring(ESP.hbEnabled))
end)

local hbScaleLbl = mkLbl(pageHitbox, string.format("%.1fx", ESP.hbScale), 8, HY + 36, 60, 26, Color3.fromRGB(255, 200, 90), 13)
mkBtn(pageHitbox, "−", 72, HY + 36, 52, 26, Color3.fromRGB(50, 42, 46), function()
    ESP.hbScale = math.max(ESP.hbScale - 0.5, 1)
    hbScaleLbl.Text = string.format("%.1fx", ESP.hbScale)
    ESP.hbRefreshAll()
end)
mkBtn(pageHitbox, "＋", 128, HY + 36, 60, 26, Color3.fromRGB(50, 42, 46), function()
    ESP.hbScale = math.min(ESP.hbScale + 0.5, 20)
    hbScaleLbl.Text = string.format("%.1fx", ESP.hbScale)
    ESP.hbRefreshAll()
end)

local hbShowBtn
hbShowBtn = mkBtn(pageHitbox, (ESP.hbShow and "✓ " or "○ ") .. "显示红框", 8, HY + 68, 180, 28,
    ESP.hbShow and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44), function()
    ESP.hbShow = not ESP.hbShow
    hbShowBtn.Text = (ESP.hbShow and "✓ " or "○ ") .. "显示红框"
    hbShowBtn.BackgroundColor3 = ESP.hbShow and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44)
    for _, p in ipairs(Players:GetPlayers()) do
        if (p ~= lp or ESP.hbIncludeSelf) and p.Character then
            for _, part in ipairs(p.Character:GetDescendants()) do
                if part:IsA("BasePart") and isHitboxPart(part) then
                    pcall(function()
                        if ESP.hbShow then
                            part.Transparency = 0.72
                            part.Material = Enum.Material.Neon
                            part.Color = Color3.fromRGB(255, 60, 60)
                        else
                            part.Transparency = 1
                            part.Material = Enum.Material.SmoothPlastic
                        end
                    end)
                end
            end
        end
    end
    print("[ESP] 红框 = " .. tostring(ESP.hbShow))
end)

local hbSelf
hbSelf = mkBtn(pageHitbox, (ESP.hbIncludeSelf and "✓" or "○") .. "自己", 8, HY + 102, 56, 26,
    ESP.hbIncludeSelf and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44), function()
    ESP.hbIncludeSelf = not ESP.hbIncludeSelf
    hbSelf.Text = (ESP.hbIncludeSelf and "✓" or "○") .. "自己"
    hbSelf.BackgroundColor3 = ESP.hbIncludeSelf and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44)
    if not ESP.hbIncludeSelf and lp.Character then
        for _, part in ipairs(lp.Character:GetDescendants()) do
            if part:IsA("BasePart") and isHitboxPart(part) then
                local o = ESP.hbOriginals[part]
                if o then
                    pcall(function() part.Size = o end)
                    ESP.hbOriginals[part] = nil
                end
                pcall(function() part.Transparency = 1 end)
                pcall(function() part.Material = Enum.Material.SmoothPlastic end)
            end
        end
    end
    ESP.hbRefreshAll()
end)

local hbHeadBtn
hbHeadBtn = mkBtn(pageHitbox, (ESP.hbHead and "✓" or "○") .. "头", 68, HY + 102, 56, 26,
    ESP.hbHead and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44), function()
    ESP.hbHead = not ESP.hbHead
    hbHeadBtn.Text = (ESP.hbHead and "✓" or "○") .. "头"
    hbHeadBtn.BackgroundColor3 = ESP.hbHead and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44)
    ESP.hbRefreshAll()
    print("[ESP] 头 = " .. tostring(ESP.hbHead))
end)

local hbTorsoBtn
hbTorsoBtn = mkBtn(pageHitbox, (ESP.hbTorso and "✓" or "○") .. "躯干", 128, HY + 102, 60, 26,
    ESP.hbTorso and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44), function()
    ESP.hbTorso = not ESP.hbTorso
    hbTorsoBtn.Text = (ESP.hbTorso and "✓" or "○") .. "躯干"
    hbTorsoBtn.BackgroundColor3 = ESP.hbTorso and Color3.fromRGB(30, 110, 75) or Color3.fromRGB(46, 40, 44)
    ESP.hbRefreshAll()
    print("[ESP] 躯干 = " .. tostring(ESP.hbTorso))
end)

local hbCountLbl = mkLbl(pageHitbox, "已放大 0 个", 8, HY + 136, 180, 18, Color3.fromRGB(150, 140, 140), 11)
hbCountLbl.TextXAlignment = Enum.TextXAlignment.Center

mkBtn(pageHitbox, "保存设置", 8, HY + 162, 88, 26, Color3.fromRGB(35, 90, 130), function()
    local ok = saveConfig()
    print("[ESP] " .. (ok and "配置已保存" or "保存失败"))
end)
local resetBtn2
resetBtn2 = mkBtn(pageHitbox, "重置默认", 100, HY + 162, 88, 26, Color3.fromRGB(70, 55, 45), function()
    ESP.hbScale = 2.0 ESP.hbShow = true ESP.hbEnabled = true
    hbScaleLbl.Text = "2.0x"
    ESP.hbRefreshAll()
    resetBtn2.Text = "已重置"
    task.delay(1.5, function()
        if resetBtn2 and resetBtn2.Parent then resetBtn2.Text = "重置默认" end
    end)
end)

-- ══════════ 球的拖动 + 点击展开 ══════════
local UIS = game:GetService("UserInputService")
local ballDragging = false
local ballDragStart, ballStartPos

local function ballBegin(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        ballDragging = true
        ballDragStart = Vector2.new(input.Position.X, input.Position.Y)
        ballStartPos = ball.Position
    end
end

local function ballMove(input)
    if not ballDragging then return end
    local now = Vector2.new(input.Position.X, input.Position.Y)
    local d = now - ballDragStart
    -- 钳制到屏幕内（关键修复：防止拖出屏幕外）
    local vs = workspace.CurrentCamera.ViewportSize
    local nx = math.clamp(ballStartPos.X.Offset + d.X, 0, math.max(0, vs.X - BALL_SIZE))
    local ny = math.clamp(ballStartPos.Y.Offset + d.Y, 0, math.max(0, vs.Y - BALL_SIZE))
    ball.Position = UDim2.new(0, nx, 0, ny)
end

local function ballEnd(input)
    if not ballDragging then return end
    ballDragging = false
    -- 保存球的最终位置（关键修复：下次启动能恢复）
    ESP.ballPosX = ball.Position.X.Offset
    ESP.ballPosY = ball.Position.Y.Offset

    -- 如果没有移动太多，视为点击
    local now = Vector2.new(input.Position.X, input.Position.Y)
    local dist = (now - ballDragStart).Magnitude
    if dist < 8 then
        -- 点击：展开面板
        ball.Visible = false
        panel.Visible = true
        -- 用球的实际像素位置定位面板
        local bx = ball.Position.X.Offset
        local by = ball.Position.Y.Offset
        local vs = workspace.CurrentCamera.ViewportSize
        -- 钳制面板位置（用像素计算，不用 Scale）
        local px = math.clamp(bx, 0, math.max(0, vs.X - PANEL_W))
        local py = math.clamp(by, 0, math.max(0, vs.Y - PANEL_H))
        panel.Position = UDim2.new(0, px, 0, py)
    end
end

ESP.ballConns = {}
table.insert(ESP.ballConns, ball.InputBegan:Connect(ballBegin))
table.insert(ESP.ballConns, UIS.InputChanged:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch then
        ballMove(i)
    end
end))
table.insert(ESP.ballConns, UIS.InputEnded:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
        ballEnd(i)
    end
end))

-- 面板拖动
local panelDragging = false
local panelDragStart, panelStartPos
titleBar.InputBegan:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
        panelDragging = true
        panelDragStart = Vector2.new(i.Position.X, i.Position.Y)
        panelStartPos = panel.Position
    end
end)
table.insert(ESP.ballConns, UIS.InputChanged:Connect(function(i)
    if not panelDragging then return end
    if i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch then
        local now = Vector2.new(i.Position.X, i.Position.Y)
        local d = now - panelDragStart
        panel.Position = UDim2.new(panelStartPos.X.Scale, panelStartPos.X.Offset + d.X,
                                   panelStartPos.Y.Scale, panelStartPos.Y.Offset + d.Y)
    end
end))
table.insert(ESP.ballConns, UIS.InputEnded:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
        panelDragging = false
    end
end))

-- 收起
collapseBtn.MouseButton1Click:Connect(function()
    panel.Visible = false
    ball.Visible = true
    -- 用面板的实际像素位置反推球的中心（统一用 Offset）
    local vs = workspace.CurrentCamera.ViewportSize
    local bx = panel.Position.X.Offset + PANEL_W / 2 - BALL_SIZE / 2
    local by = panel.Position.Y.Offset + 14 - BALL_SIZE / 2
    bx = math.clamp(bx, 0, math.max(0, vs.X - BALL_SIZE))
    by = math.clamp(by, 0, math.max(0, vs.Y - BALL_SIZE))
    ball.Position = UDim2.new(0, bx, 0, by)
    ESP.ballPosX = bx
    ESP.ballPosY = by
end)

-- ══════════ 关闭逻辑 ══════════
local confirmStage = 0
local confirmTask = nil

ESP.destroy = function()
    pcall(function()
        if ESP.conn then ESP.conn:Disconnect() ESP.conn = nil end
        if ESP.addConn then ESP.addConn:Disconnect() ESP.addConn = nil end
        if ESP.remConn then ESP.remConn:Disconnect() ESP.remConn = nil end
        if ESP.hbConn then ESP.hbConn:Disconnect() ESP.hbConn = nil end
        if ESP.hbCharConn then ESP.hbCharConn:Disconnect() ESP.hbCharConn = nil end
        if ESP.radarConn then ESP.radarConn:Disconnect() ESP.radarConn = nil end
    end)
    for _, p in ipairs(Players:GetPlayers()) do
        if p.Character then
            for _, part in ipairs(p.Character:GetDescendants()) do
                if part:IsA("BasePart") and isHitboxPart(part) then
                    local o = ESP.hbOriginals[part]
                    if o then pcall(function() part.Size = o end) end
                    pcall(function() part.Transparency = 1 end)
                end
            end
        end
    end
    ESP.hbOriginals = {}
    for p, _ in pairs(ESP.drawings) do removeESP(p) end
    if sg then pcall(function() sg:Destroy() end) end
    if ESP.radarGui then pcall(function() ESP.radarGui:Destroy() end) end
    if ESP.ballConns then
        for _, c in ipairs(ESP.ballConns) do pcall(function() c:Disconnect() end) end
        ESP.ballConns = nil
    end
    if ESP.radarDragConns then
        for _, c in ipairs(ESP.radarDragConns) do pcall(function() c:Disconnect() end) end
        ESP.radarDragConns = nil
    end
    if shared["ESPInstance"] == ESP then shared["ESPInstance"] = nil end
    if getgenv().ESPActive == ESP then getgenv().ESPActive = nil end
    print("[ESP] 已还原并关闭")
end

closeBtn.MouseButton1Click:Connect(function()
    confirmStage = confirmStage + 1
    if confirmStage == 1 then
        closeBtn.Text = "再点一次确认"
        closeBtn.BackgroundColor3 = Color3.fromRGB(150, 50, 60)
        if confirmTask then pcall(function() task.cancel(confirmTask) end) end
        confirmTask = task.delay(3, function()
            confirmStage = 0
            if closeBtn and closeBtn.Parent then
                closeBtn.Text = "还原并关闭"
                closeBtn.BackgroundColor3 = Color3.fromRGB(90, 35, 45)
            end
        end)
    else
        if confirmTask then pcall(function() task.cancel(confirmTask) end) end
        ESP.destroy()
    end
end)

-- ══════════ 状态刷新 ══════════
task.spawn(function()
    while sg.Parent do
        local n = 0
        for _ in pairs(ESP.drawings) do n = n + 1 end
        espCountLbl.Text = "追踪 " .. n .. " 人"

        -- 球上的红点：有敌人时显示
        if n > 0 then
            dot.Visible = true
            dot.BackgroundColor3 = Color3.fromRGB(255, 80, 80)
        else
            dot.Visible = false
        end

        local hn = 0
        for _, p in ipairs(Players:GetPlayers()) do
            if (p ~= lp or ESP.hbIncludeSelf) and p.Character then
                for _, part in ipairs(p.Character:GetDescendants()) do
                    if part:IsA("BasePart") and isHitboxPart(part) then hn = hn + 1 end
                end
            end
        end
        hbCountLbl.Text = "已放大 " .. hn .. " 个"

        if ESP.hbEnabled then
            hbToggle.Text = string.format("■ 放大中 %.1fx", ESP.hbScale)
            hbToggle.BackgroundColor3 = Color3.fromRGB(150, 50, 55)
        else
            hbToggle.Text = string.format("▶ 已关闭 %.1fx", ESP.hbScale)
            hbToggle.BackgroundColor3 = Color3.fromRGB(55, 90, 70)
        end

        task.wait(0.5)
    end
end)

switchPage(ESP.currentPage or "visual")

print("═══════════════════════════════")
print("[ESP] 已启动 · 悬浮球模式")
print("[ESP] 点球展开面板 · 标题栏可拖动")
print("═══════════════════════════════")