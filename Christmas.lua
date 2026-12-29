-- Config
local MAX_ITEMS = 500
local INTERACT_RADIUS = 35
local FISHING_KEYWORDS = {
	"fish", "reel", "cast", "bite", "pull", "catch", "rod", "bait", "hook", "minigame",
	"câu", "cá", "giật", "kéo", "thả dây", "hụt"
}

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local ProximityPromptService = game:GetService("ProximityPromptService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local scannedItems = {}
local actionHistory = {}
local hookedButtons = {}
local currentFilter = ""
local isMinimized = false

-- Biến cho mục Theo dõi Fish
local isWatchingFish = false
local fishWatchConns = {}
local fishLogCount = 0

-- ================== HÀM HỖ TRỢ ==================
local function clearTable(tbl)
	if type(table.clear) == "function" then
		table.clear(tbl)
	else
		for k in pairs(tbl) do
			tbl[k] = nil
		end
	end
end

local function cleanText(txt)
	if type(txt) ~= "string" then return "" end
	return string.gsub(txt, "%s+", " "):match("^%s*(.-)%s*$") or ""
end

local function makeCodeHash(str)
	local h = 2166136261
	for i = 1, #str do
		h = bit32.bxor(h, string.byte(str, i))
		h = (h * 16777619) % 4294967296
	end
	return string.format("UI-%08X", h)
end

local function safeGetHui()
	if typeof(gethui) == "function" then
		local ok, hui = pcall(gethui)
		if ok and hui then return hui end
	end
	return nil
end

local huiParent = safeGetHui()

local function cleanupOldGuis()
	for _, root in ipairs({ playerGui, huiParent }) do
		if root then
			for _, name in ipairs({ "ActionScannerMobileGUI", "ActionScannerToggleGUI" }) do
				local old = root:FindFirstChild(name)
				if old then pcall(function() old:Destroy() end) end
			end
		end
	end
end

cleanupOldGuis()

local function isOwnGui(inst)
	for _, root in ipairs({ playerGui, huiParent }) do
		if root then
			for _, name in ipairs({ "ActionScannerMobileGUI", "ActionScannerToggleGUI" }) do
				local g = root:FindFirstChild(name)
				if g and (inst == g or inst:IsDescendantOf(g)) then
					return true
				end
			end
		end
	end
	return false
end

local function isGuiVisibleTree(guiObj)
	local cur = guiObj
	while cur and cur ~= playerGui do
		if cur:IsA("ScreenGui") then
			if not cur.Enabled then return false end
		elseif cur:IsA("GuiObject") then
			if not cur.Visible then return false end
		elseif cur:IsA("LayerCollector") and cur.Enabled == false then
			return false
		end
		cur = cur.Parent
	end
	return true
end

local function hasKeyword(str)
	local low = string.lower(tostring(str or ""))
	for _, kw in ipairs(FISHING_KEYWORDS) do
		if string.find(low, kw, 1, true) then
			return true, kw
		end
	end
	return false, nil
end

local function getWorldPos(inst)
	if not inst then return nil end
	if inst:IsA("BasePart") then return inst.Position end
	if inst:IsA("Attachment") then return inst.WorldPosition end
	if inst:IsA("Model") then
		if inst.PrimaryPart then return inst.PrimaryPart.Position end
		local ok, piv = pcall(function() return inst:GetPivot().Position end)
		if ok then return piv end
	end
	return nil
end

local function findLinkedObjects(obj)
	local seen = {}
	local links = {}
	local roots = { obj }
	if obj.Parent and obj.Parent ~= workspace and obj.Parent ~= playerGui then
		table.insert(roots, obj.Parent)
		if obj.Parent.Parent and obj.Parent.Parent ~= workspace and obj.Parent.Parent ~= playerGui then
			table.insert(roots, obj.Parent.Parent)
		end
	end

	for _, root in ipairs(roots) do
		for _, d in ipairs(root:GetDescendants()) do
			if not seen[d] then
				local isLink = d:IsA("LocalScript") or d:IsA("Script") or d:IsA("ModuleScript")
					or d:IsA("RemoteEvent") or d:IsA("RemoteFunction")
					or d:IsA("BindableEvent") or d:IsA("BindableFunction")
				if isLink then
					seen[d] = true
					table.insert(links, d.ClassName .. ":" .. d.Name)
					if #links >= 10 then break end
				end
			end
		end
		if #links >= 10 then break end
	end

	return #links > 0 and table.concat(links, " | ") or "Không thấy script/remote trực tiếp"
end

local function detectActionLabel(obj)
	if obj:IsA("ProximityPrompt") then
		local act = cleanText(obj.ActionText)
		local otxt = cleanText(obj.ObjectText)
		local hold = string.format("hold:%.1fs", obj.HoldDuration or 0)
		return string.format("PROMPT [%s] %s (%s)", act ~= "" and act or obj.Name, otxt, hold)
	elseif obj:IsA("ClickDetector") then
		return "CLICK (" .. (obj.Parent and obj.Parent.Name or obj.Name) .. ")"
	elseif obj:IsA("TouchTransmitter") then
		return "TOUCH (" .. (obj.Parent and obj.Parent.Name or obj.Name) .. ")"
	end

	local txt = (obj:IsA("TextButton") or obj:IsA("TextLabel") or obj:IsA("TextBox")) and cleanText(obj.Text) or ""
	local nameLower = string.lower(obj.Name)

	local okKw, kw = hasKeyword(obj.Name)
	if okKw then return "CÂU/MINIGAME (" .. kw .. ": " .. obj.Name .. ")" end
	if txt ~= "" then return txt end
	if string.find(nameLower, "dash", 1, true) then return "Dash" end
	if string.find(nameLower, "attack", 1, true) or string.find(nameLower, "m1", 1, true) or string.find(nameLower, "hit", 1, true) then
		return "Đánh"
	end
	return obj.Name
end

local function attachDragHandle(handle, targetFrame)
	local dragging = false
	local activeInput = nil
	local dragStart = Vector2.zero
	local startPos = UDim2.new()

	handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			activeInput = input
			dragStart = Vector2.new(input.Position.X, input.Position.Y)
			startPos = targetFrame.Position
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if not dragging or input ~= activeInput then return end
		local delta = Vector2.new(input.Position.X, input.Position.Y) - dragStart
		local cam = workspace.CurrentCamera
		local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
		local maxX = math.max(0, vp.X - targetFrame.AbsoluteSize.X)
		local maxY = math.max(0, vp.Y - targetFrame.AbsoluteSize.Y)
		targetFrame.Position = UDim2.new(
			0, math.clamp(startPos.X.Offset + delta.X, 0, maxX),
			0, math.clamp(startPos.Y.Offset + delta.Y, 0, maxY)
		)
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input == activeInput then
			dragging = false
			activeInput = nil
		end
	end)
end

local function makeScreenGui(name, displayOrder)
	local sg = Instance.new("ScreenGui")
	sg.Name = name
	sg.Enabled = true
	sg.ResetOnSpawn = false
	sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	sg.DisplayOrder = math.clamp(displayOrder, 1, 10000)
	sg.IgnoreGuiInset = true
	sg.Parent = playerGui
	return sg
end

local function clampFrameToViewport(frame)
	local cam = workspace.CurrentCamera
	local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
	local w = math.min(frame.Size.X.Offset, math.max(240, vp.X - 16))
	local h = math.min(frame.Size.Y.Offset, math.max(40, vp.Y - 16))
	frame.Size = UDim2.new(0, math.max(240, w), 0, math.max(40, h))
	frame.Position = UDim2.new(
		0, math.clamp(frame.Position.X.Offset, 8, math.max(8, vp.X - frame.Size.X.Offset - 8)),
		0, math.clamp(frame.Position.Y.Offset, 8, math.max(8, vp.Y - frame.Size.Y.Offset - 8))
	)
end

-- ================== NÚT BẬT/TẮT ==================
local toggleGui = makeScreenGui("ActionScannerToggleGUI", 9999)

local toggleDock = Instance.new("Frame")
toggleDock.Name = "ToggleDock"
toggleDock.Size = UDim2.new(0, 146, 0, 44)
toggleDock.Position = UDim2.new(0, 14, 0, 56)
toggleDock.BackgroundColor3 = Color3.fromRGB(22, 26, 36)
toggleDock.BorderSizePixel = 0
toggleDock.Active = true
toggleDock.ZIndex = 4
toggleDock.Parent = toggleGui
Instance.new("UICorner", toggleDock).CornerRadius = UDim.new(0, 10)
local dockStroke = Instance.new("UIStroke", toggleDock)
dockStroke.Color = Color3.fromRGB(80, 145, 255)
dockStroke.Thickness = 1.5

local dragPill = Instance.new("TextLabel")
dragPill.Name = "DragHandle"
dragPill.Size = UDim2.new(0, 30, 1, 0)
dragPill.BackgroundColor3 = Color3.fromRGB(36, 44, 62)
dragPill.TextColor3 = Color3.fromRGB(190, 210, 245)
dragPill.Font = Enum.Font.GothamBold
dragPill.TextSize = 14
dragPill.Text = "⋮⋮"
dragPill.Active = true
dragPill.ZIndex = 6
dragPill.Parent = toggleDock
Instance.new("UICorner", dragPill).CornerRadius = UDim.new(0, 10)

local toggleBtn = Instance.new("TextButton")
toggleBtn.Name = "ToggleMenuButton"
toggleBtn.Size = UDim2.new(1, -34, 1, -6)
toggleBtn.Position = UDim2.new(0, 32, 0, 3)
toggleBtn.BackgroundColor3 = Color3.fromRGB(35, 115, 235)
toggleBtn.TextColor3 = Color3.new(1, 1, 1)
toggleBtn.Font = Enum.Font.GothamBold
toggleBtn.TextSize = 13
toggleBtn.Text = "Mở Menu"
toggleBtn.AutoButtonColor = true
toggleBtn.Active = true
toggleBtn.ZIndex = 5
toggleBtn.Parent = toggleDock
Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 8)

attachDragHandle(dragPill, toggleDock)

-- ================== MENU CHÍNH ==================
local mainGui = makeScreenGui("ActionScannerMobileGUI", 9998)

local vpNow = (workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize) or Vector2.new(1280, 720)
local menuWidth = math.clamp(math.floor(vpNow.X * 0.68), 320, 520)
local menuHeight = math.clamp(math.floor(vpNow.Y * 0.72), 260, 420)

local mainFrame = Instance.new("Frame")
mainFrame.Name = "MainMenu"
mainFrame.Size = UDim2.new(0, menuWidth, 0, menuHeight)
mainFrame.Position = UDim2.new(0, 14, 0, 108)
mainFrame.BackgroundColor3 = Color3.fromRGB(18, 20, 27)
mainFrame.BorderSizePixel = 0
mainFrame.Visible = false
mainFrame.Active = true
mainFrame.ZIndex = 4
mainFrame.Parent = mainGui
Instance.new("UICorner", mainFrame).CornerRadius = UDim.new(0, 12)
local mStroke = Instance.new("UIStroke", mainFrame)
mStroke.Color = Color3.fromRGB(70, 82, 112)
mStroke.Thickness = 1.2

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 40)
header.BackgroundColor3 = Color3.fromRGB(28, 32, 44)
header.BorderSizePixel = 0
header.Active = true
header.Parent = mainFrame
Instance.new("UICorner", header).CornerRadius = UDim.new(0, 12)

local titleLabel = Instance.new("TextLabel")
titleLabel.Size = UDim2.new(1, -104, 1, 0)
titleLabel.Position = UDim2.new(0, 12, 0, 0)
titleLabel.BackgroundTransparency = 1
titleLabel.TextColor3 = Color3.fromRGB(240, 246, 255)
titleLabel.Font = Enum.Font.GothamBold
titleLabel.TextSize = 13
titleLabel.TextXAlignment = Enum.TextXAlignment.Left
titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
titleLabel.Text = "Action Scanner v5 (+ Theo dõi Fish)"
titleLabel.Parent = header

local miniBtn = Instance.new("TextButton")
miniBtn.Size = UDim2.new(0, 36, 0, 28)
miniBtn.Position = UDim2.new(1, -86, 0.5, -14)
miniBtn.BackgroundColor3 = Color3.fromRGB(68, 76, 98)
miniBtn.TextColor3 = Color3.new(1, 1, 1)
miniBtn.Font = Enum.Font.GothamBold
miniBtn.TextSize = 15
miniBtn.Text = "-"
miniBtn.Parent = header
Instance.new("UICorner", miniBtn).CornerRadius = UDim.new(0, 7)

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.new(0, 36, 0, 28)
closeBtn.Position = UDim2.new(1, -44, 0.5, -14)
closeBtn.BackgroundColor3 = Color3.fromRGB(200, 62, 68)
closeBtn.TextColor3 = Color3.new(1, 1, 1)
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 13
closeBtn.Text = "X"
closeBtn.Parent = header
Instance.new("UICorner", closeBtn).CornerRadius = UDim.new(0, 7)

attachDragHandle(header, mainFrame)

local bodyFrame = Instance.new("Frame")
bodyFrame.Size = UDim2.new(1, 0, 1, -40)
bodyFrame.Position = UDim2.new(0, 0, 0, 40)
bodyFrame.BackgroundTransparency = 1
bodyFrame.Parent = mainFrame

local statusLabel = Instance.new("TextLabel")
statusLabel.Size = UDim2.new(1, -16, 0, 20)
statusLabel.Position = UDim2.new(0, 8, 0, 4)
statusLabel.BackgroundTransparency = 1
statusLabel.TextColor3 = Color3.fromRGB(165, 182, 210)
statusLabel.Font = Enum.Font.Gotham
statusLabel.TextSize = 11
statusLabel.TextXAlignment = Enum.TextXAlignment.Left
statusLabel.TextTruncate = Enum.TextTruncate.AtEnd
statusLabel.Text = "Sẵn sàng - bấm 'Theo dõi Fish' rồi vào câu để bắt sự kiện"
statusLabel.Parent = bodyFrame

local btnRow = Instance.new("Frame")
btnRow.Size = UDim2.new(1, -16, 0, 36)
btnRow.Position = UDim2.new(0, 8, 0, 26)
btnRow.BackgroundTransparency = 1
btnRow.Parent = bodyFrame

local function makeButton(text, color, posScaleX, sizeScaleX)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(sizeScaleX, -4, 1, 0)
	b.Position = UDim2.new(posScaleX, 0, 0, 0)
	b.BackgroundColor3 = color
	b.TextColor3 = Color3.new(1, 1, 1)
	b.Font = Enum.Font.GothamSemibold
	b.TextSize = 10
	b.Text = text
	b.Parent = btnRow
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 7)
	return b
end

local scanBtn     = makeButton("Quét", Color3.fromRGB(40, 165, 90), 0.00, 0.13)
local fishBtn     = makeButton("Theo dõi Fish", Color3.fromRGB(215, 120, 30), 0.13, 0.25)
local clearBtn    = makeButton("Xóa", Color3.fromRGB(140, 90, 45), 0.38, 0.11)
local copyBtn     = makeButton("Copy text", Color3.fromRGB(60, 115, 220), 0.49, 0.18)
local copyJsonBtn = makeButton("Copy JSON", Color3.fromRGB(45, 150, 165), 0.67, 0.18)
local outBtn      = makeButton("Output", Color3.fromRGB(95, 80, 185), 0.85, 0.15)

local filterRow = Instance.new("Frame")
filterRow.Size = UDim2.new(1, -16, 0, 32)
filterRow.Position = UDim2.new(0, 8, 0, 68)
filterRow.BackgroundTransparency = 1
filterRow.Parent = bodyFrame

local filterBox = Instance.new("TextBox")
filterBox.Size = UDim2.new(1, -56, 1, 0)
filterBox.BackgroundColor3 = Color3.fromRGB(12, 14, 19)
filterBox.TextColor3 = Color3.fromRGB(235, 242, 255)
filterBox.PlaceholderColor3 = Color3.fromRGB(120, 130, 150)
filterBox.PlaceholderText = "Lọc: fish_log, interact, prompt, spawn..."
filterBox.ClearTextOnFocus = false
filterBox.Font = Enum.Font.Gotham
filterBox.TextSize = 12
filterBox.TextXAlignment = Enum.TextXAlignment.Left
filterBox.Text = ""
filterBox.Parent = filterRow
Instance.new("UICorner", filterBox).CornerRadius = UDim.new(0, 7)
Instance.new("UIPadding", filterBox).PaddingLeft = UDim.new(0, 8)

local clearFilterBtn = Instance.new("TextButton")
clearFilterBtn.Size = UDim2.new(0, 50, 1, 0)
clearFilterBtn.Position = UDim2.new(1, -50, 0, 0)
clearFilterBtn.BackgroundColor3 = Color3.fromRGB(68, 72, 88)
clearFilterBtn.TextColor3 = Color3.new(1, 1, 1)
clearFilterBtn.Font = Enum.Font.GothamBold
clearFilterBtn.TextSize = 11
clearFilterBtn.Text = "Bỏ lọc"
clearFilterBtn.Parent = filterRow
Instance.new("UICorner", clearFilterBtn).CornerRadius = UDim.new(0, 7)

local scroll = Instance.new("ScrollingFrame")
scroll.Size = UDim2.new(1, -16, 1, -114)
scroll.Position = UDim2.new(0, 8, 0, 106)
scroll.BackgroundColor3 = Color3.fromRGB(12, 14, 19)
scroll.BorderSizePixel = 0
scroll.ScrollBarThickness = 6
scroll.ScrollingDirection = Enum.ScrollingDirection.Y
scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
scroll.Parent = bodyFrame
Instance.new("UICorner", scroll).CornerRadius = UDim.new(0, 7)

local listLayout = Instance.new("UIListLayout")
listLayout.SortOrder = Enum.SortOrder.LayoutOrder
listLayout.Padding = UDim.new(0, 5)
listLayout.Parent = scroll

local pad = Instance.new("UIPadding", scroll)
pad.PaddingTop = UDim.new(0, 6)
pad.PaddingLeft = UDim.new(0, 6)
pad.PaddingRight = UDim.new(0, 6)
pad.PaddingBottom = UDim.new(0, 8)

-- ================== ĐỊNH DẠNG & XUẤT ==================
local function getHistoryFor(code)
	local history = actionHistory[code]
	return (history and #history > 0) and history or {}
end

local function formatItemBlock(item)
	local history = getHistoryFor(item.code)
	local actionText = (#history > 0)
		and table.concat(history, " -> ")
		or ("Chưa kích hoạt (note: " .. (item.signals or "N/A") .. ")")

	local lines = {
		string.format("%d [%s] %s", item.index, item.category or "GUI", item.action),
		string.format("name:%s (%s)", item.name, item.className),
		string.format("links:%s", item.links or "N/A"),
		string.format("mã:%s", item.code),
		string.format("hành động:%s", actionText),
		string.format("path:%s", item.path),
	}
	if item.dist ~= nil then
		table.insert(lines, string.format("dist:%.1f studs", item.dist))
	end
	return table.concat(lines, "\n")
end

local function getFilteredItems()
	local out = {}
	for _, item in ipairs(scannedItems) do
		if currentFilter == "" or string.find(string.lower(formatItemBlock(item)), currentFilter, 1, true) ~= nil then
			table.insert(out, item)
		end
	end
	return out
end

local function buildTextPayload()
	local items = getFilteredItems()
	local blocks = {}
	for _, item in ipairs(items) do
		table.insert(blocks, formatItemBlock(item))
	end
	return table.concat(blocks, "\n\n"), #items
end

local function buildJsonPayload()
	local items = getFilteredItems()
	local payloadTable = {}
	for _, item in ipairs(items) do
		table.insert(payloadTable, {
			index = item.index,
			category = item.category,
			action = item.action,
			name = item.name,
			className = item.className,
			links = item.links,
			code = item.code,
			signals = item.signals,
			actionsRecorded = getHistoryFor(item.code),
			path = item.path,
			dist = item.dist,
		})
	end
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(payloadTable)
	end)
	return ok and encoded or "[]", #items
end

local function sendToClipboardOrOutput(label, payload, count)
	if typeof(setclipboard) == "function" then
		pcall(setclipboard, payload)
		statusLabel.Text = string.format("Đã copy %s (%d mục)!", label, count)
	else
		print(string.format("=== MOBILE SCANNER %s ===\n%s", string.upper(label), payload))
		statusLabel.Text = string.format("Không có setclipboard -> đã in %s ra Output", label)
	end
end

local function renderList()
	for _, c in ipairs(scroll:GetChildren()) do
		if c:IsA("TextLabel") then c:Destroy() end
	end

	local items = getFilteredItems()
	for _, item in ipairs(items) do
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, 0, 0, 0)
		lbl.AutomaticSize = Enum.AutomaticSize.Y
		lbl.BackgroundColor3 = (item.category == "FISH_LOG") and Color3.fromRGB(58, 38, 18)
			or (item.category == "INTERACT") and Color3.fromRGB(22, 46, 36)
			or (item.category == "GUI_BTN") and Color3.fromRGB(28, 34, 52)
			or Color3.fromRGB(24, 26, 36)
		lbl.TextColor3 = Color3.fromRGB(228, 236, 250)
		lbl.Font = Enum.Font.Code
		lbl.TextSize = 11
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.TextWrapped = true
		lbl.LayoutOrder = item.index
		lbl.Text = formatItemBlock(item)
		lbl.Parent = scroll
		Instance.new("UICorner", lbl).CornerRadius = UDim.new(0, 6)
		local lp = Instance.new("UIPadding", lbl)
		lp.PaddingTop = UDim.new(0, 5)
		lp.PaddingBottom = UDim.new(0, 5)
		lp.PaddingLeft = UDim.new(0, 7)
		lp.PaddingRight = UDim.new(0, 7)
	end

	statusLabel.Text = string.format("Tổng: %d mục (hiện %d) | Fish Log: %d", #scannedItems, #items, fishLogCount)
end

local function addFishLog(eventLabel, inst)
	if not isWatchingFish then return end
	if isOwnGui(inst) then return end
	if #scannedItems >= MAX_ITEMS then
		table.remove(scannedItems, #scannedItems)
	end

	fishLogCount += 1
	local fullName = inst and inst:GetFullName() or "N/A"
	local t = string.format("%.2fs", os.clock() % 1000)
	local item = {
		index = 0,
		category = "FISH_LOG",
		action = eventLabel .. " @ " .. t,
		name = inst and inst.Name or "?",
		className = inst and inst.ClassName or "?",
		path = fullName,
		code = makeCodeHash("FISH|" .. fullName .. "|" .. tostring(fishLogCount)),
		links = inst and findLinkedObjects(inst) or "N/A",
		signals = "LiveWatch",
	}
	table.insert(scannedItems, 1, item)
	for i, it in ipairs(scannedItems) do
		it.index = i
	end
	if mainFrame.Visible and not isMinimized then
		renderList()
	end
end

local function stopFishWatch()
	isWatchingFish = false
	for _, conn in ipairs(fishWatchConns) do
		pcall(function() conn:Disconnect() end)
	end
	clearTable(fishWatchConns)
	fishBtn.Text = "Theo dõi Fish"
	fishBtn.BackgroundColor3 = Color3.fromRGB(215, 120, 30)
	statusLabel.Text = "Đã tắt theo dõi Fish"
end

local function startFishWatch()
	stopFishWatch()
	isWatchingFish = true
	fishBtn.Text = "Đang theo dõi..."
	fishBtn.BackgroundColor3 = Color3.fromRGB(210, 60, 60)

	-- 1. Nghe mọi sự kiện ProximityPrompt liên quan đến câu cá
	table.insert(fishWatchConns, ProximityPromptService.PromptButtonHoldBegan:Connect(function(prompt)
		if hasKeyword(prompt.Name) or hasKeyword(prompt.ActionText) or hasKeyword(prompt.ObjectText) then
			addFishLog("HOLD_BEGAN", prompt)
		end
	end))

	table.insert(fishWatchConns, ProximityPromptService.PromptButtonHoldEnded:Connect(function(prompt)
		if hasKeyword(prompt.Name) or hasKeyword(prompt.ActionText) or hasKeyword(prompt.ObjectText) then
			addFishLog("HOLD_ENDED", prompt)
		end
	end))

	table.insert(fishWatchConns, ProximityPromptService.PromptTriggered:Connect(function(prompt)
		if hasKeyword(prompt.Name) or hasKeyword(prompt.ActionText) or hasKeyword(prompt.ObjectText) then
			addFishLog("TRIGGERED", prompt)
		end
	end))

	-- 2. Bắt mọi GUI vừa spawn/bật trong lúc câu
	table.insert(fishWatchConns, playerGui.DescendantAdded:Connect(function(d)
		if isOwnGui(d) then return end
		if d:IsA("ScreenGui") or d:IsA("Frame") or d:IsA("BillboardGui") or d:IsA("SurfaceGui") or d:IsA("ImageLabel") then
			addFishLog("GUI_SPAWN", d)
		end
	end))

	-- 3. Bắt hiệu ứng/đồ vật vừa spawn quanh nhân vật
	local char = player.Character
	if char then
		table.insert(fishWatchConns, char.DescendantAdded:Connect(function(d)
			if d:IsA("Highlight") or d:IsA("Beam") or d:IsA("ParticleEmitter") or d:IsA("Tool") or d:IsA("BillboardGui") or d:IsA("Model") then
				addFishLog("CHAR_SPAWN", d)
			end
		end))
	end

	-- 4. Bắt thay đổi quanh vùng câu Workspace.Map.Christmas.ICE
	local okIce, iceFolder = pcall(function()
		return workspace:FindFirstChild("Map")
			and workspace.Map:FindFirstChild("Christmas")
			and workspace.Map.Christmas:FindFirstChild("ICE")
	end)
	if okIce and iceFolder then
		table.insert(fishWatchConns, iceFolder.DescendantAdded:Connect(function(d)
			addFishLog("ICE_SPAWN", d)
		end))
	end

	statusLabel.Text = "Đang theo dõi Fish! Hãy dí/câu thử để bắt sự kiện"
end

local function recordAction(code, eventName)
	actionHistory[code] = actionHistory[code] or {}
	local t = string.format("%.1fs", os.clock() % 1000)
	table.insert(actionHistory[code], eventName .. "@" .. t)
	if mainFrame.Visible and not isMinimized then
		renderList()
	end
end

local function hookInteractive(inst, code)
	if hookedButtons[inst] then return end
	hookedButtons[inst] = true
	if inst:IsA("GuiButton") then
		inst.Activated:Connect(function() recordAction(code, "Activated") end)
		inst.MouseButton1Click:Connect(function() recordAction(code, "Tap") end)
	elseif inst:IsA("ProximityPrompt") then
		inst.Triggered:Connect(function() recordAction(code, "Triggered") end)
		inst.PromptButtonHoldBegan:Connect(function() recordAction(code, "HoldBegan") end)
	elseif inst:IsA("ClickDetector") then
		inst.MouseClick:Connect(function() recordAction(code, "MouseClick") end)
	end
end

-- ================== QUÉT TƯƠNG TÁC ==================
local function scanAll()
	clearTable(scannedItems)
	local idx = 0
	local seenCodes = {}

	local function pushItem(item)
		if #scannedItems >= MAX_ITEMS then return false end
		if seenCodes[item.code] then return false end
		seenCodes[item.code] = true
		idx += 1
		item.index = idx
		table.insert(scannedItems, item)
		return true
	end

	local char = player.Character
	local rootPart = char and char:FindFirstChild("HumanoidRootPart")

	for _, d in ipairs(workspace:GetDescendants()) do
		if #scannedItems >= MAX_ITEMS then break end
		local isPrompt = d:IsA("ProximityPrompt")
		local isClick = d:IsA("ClickDetector")
		local isTouch = d:IsA("TouchTransmitter")

		if isPrompt or isClick or isTouch then
			local targetObj = (isTouch and d.Parent) or d
			local wPos = getWorldPos(d.Parent) or getWorldPos(d)
			local dist = (rootPart and wPos) and (wPos - rootPart.Position).Magnitude or nil
			local kwMatch = hasKeyword(d.Name) or (d.Parent and hasKeyword(d.Parent.Name))

			if kwMatch or (dist == nil) or (dist <= INTERACT_RADIUS) then
				local fullName = targetObj:GetFullName()
				local code = makeCodeHash(fullName .. "|" .. d.ClassName)
				pushItem({
					category = "INTERACT",
					action = detectActionLabel(d),
					name = targetObj.Name,
					className = d.ClassName,
					path = fullName,
					code = code,
					links = findLinkedObjects(targetObj),
					signals = "StandardEvent",
					dist = dist,
				})
				if isPrompt or isClick then
					hookInteractive(d, code)
				end
			end
		end
	end

	local guiRoots = { playerGui }
	if huiParent then table.insert(guiRoots, huiParent) end
	for _, root in ipairs(guiRoots) do
		for _, gui in ipairs(root:GetChildren()) do
			if #scannedItems >= MAX_ITEMS then break end
			if gui:IsA("ScreenGui") and not isOwnGui(gui) and gui.Enabled then
				for _, d in ipairs(gui:GetDescendants()) do
					if #scannedItems >= MAX_ITEMS then break end
					if d:IsA("GuiButton") and not isOwnGui(d) and isGuiVisibleTree(d) then
						local fullName = d:GetFullName()
						local code = makeCodeHash(fullName .. "|" .. d.ClassName)
						pushItem({
							category = "GUI_BTN",
							action = detectActionLabel(d),
							name = d.Name,
							className = d.ClassName,
							path = fullName,
							code = code,
							links = findLinkedObjects(d),
							signals = "StandardEvent",
						})
						hookInteractive(d, code)
					end
				end
			end
		end
	end

	renderList()
end

-- ================== SỰ KIỆN NÚT ==================
local function bindPress(button, callback)
	local lastTime = 0
	local function fire()
		local now = os.clock()
		if now - lastTime < 0.16 then return end
		lastTime = now
		local ok, err = pcall(callback)
		if not ok then
			warn("[ActionScanner] Lỗi nút:", err)
		end
	end
	button.MouseButton1Click:Connect(fire)
	button.Activated:Connect(fire)
end

local function setMenuVisible(vis)
	mainGui.Enabled = true
	mainFrame.Visible = vis
	if vis then clampFrameToViewport(mainFrame) end
	toggleBtn.Text = vis and "Đóng Menu" or "Mở Menu"
	toggleBtn.BackgroundColor3 = vis and Color3.fromRGB(205, 72, 78) or Color3.fromRGB(35, 115, 235)
end

bindPress(toggleBtn, function() setMenuVisible(not mainFrame.Visible) end)
bindPress(closeBtn, function() setMenuVisible(false) end)

bindPress(miniBtn, function()
	isMinimized = not isMinimized
	bodyFrame.Visible = not isMinimized
	miniBtn.Text = isMinimized and "+" or "-"
	mainFrame.Size = isMinimized
		and UDim2.new(0, menuWidth, 0, 40)
		or UDim2.new(0, menuWidth, 0, menuHeight)
	if not isMinimized and mainFrame.Visible then
		clampFrameToViewport(mainFrame)
	end
end)

bindPress(scanBtn, scanAll)
bindPress(fishBtn, function()
	if isWatchingFish then
		stopFishWatch()
	else
		startFishWatch()
	end
end)

bindPress(clearBtn, function()
	clearTable(scannedItems)
	clearTable(actionHistory)
	fishLogCount = 0
	renderList()
end)

bindPress(copyBtn, function()
	local payload, count = buildTextPayload()
	sendToClipboardOrOutput("text thứ tự", payload, count)
end)

bindPress(copyJsonBtn, function()
	local payload, count = buildJsonPayload()
	sendToClipboardOrOutput("JSON", payload, count)
end)

bindPress(outBtn, function()
	local textPayload, count = buildTextPayload()
	local jsonPayload = buildJsonPayload()
	print(string.format("=== MOBILE SCANNER TEXT (%d) ===\n%s", count, textPayload))
	print(string.format("=== MOBILE SCANNER JSON (%d) ===\n%s", count, jsonPayload))
	statusLabel.Text = string.format("Đã in Text & JSON (%d mục) ra Output", count)
end)

filterBox:GetPropertyChangedSignal("Text"):Connect(function()
	currentFilter = string.lower(cleanText(filterBox.Text))
	renderList()
end)

bindPress(clearFilterBtn, function()
	filterBox.Text = ""
	currentFilter = ""
	renderList()
end)
