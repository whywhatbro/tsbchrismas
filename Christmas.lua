-- Config
local MAX_ITEMS = 120
local FISHING_KEYWORDS = {
	"fish", "reel", "cast", "bite", "pull", "catch", "rod", "bait", "hook",
	"câu", "cá", "giật", "kéo", "thả dây", "hụt"
}

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local camera = workspace.CurrentCamera

local scannedItems = {}
local actionHistory = {} -- keyed by item.code (ổn định qua các lần quét)
local hookedButtons = {}
local currentFilter = ""
local isMinimized = false

-- ================== HÀM HỖ TRỢ ==================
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

local function getGuiParent()
	if typeof(gethui) == "function" then
		local ok, hui = pcall(gethui)
		if ok and hui then return hui end
	end
	return playerGui
end

local guiParent = getGuiParent()

local function isOwnGui(inst)
	local g1 = playerGui:FindFirstChild("ActionScannerMobileGUI")
	local g2 = guiParent and guiParent:FindFirstChild("ActionScannerMobileGUI")
	for _, gui in ipairs({ g1, g2 }) do
		if gui and (inst == gui or inst:IsDescendantOf(gui)) then
			return true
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
		end
		cur = cur.Parent
	end
	return true
end

local function findAttachedScripts(obj)
	local names = {}
	local searchRoots = { obj }
	if obj.Parent and obj.Parent:IsA("GuiObject") then
		table.insert(searchRoots, obj.Parent)
	end

	for _, root in ipairs(searchRoots) do
		for _, d in ipairs(root:GetDescendants()) do
			if d:IsA("LocalScript") or d:IsA("Script") or d:IsA("ModuleScript") then
				local srcInfo = " [không đọc được source]"
				if typeof(decompile) == "function" then
					srcInfo = " [decompile]"
				elseif typeof(getscriptbytecode) == "function" then
					srcInfo = " [bytecode]"
				end
				table.insert(names, d.ClassName .. ":" .. d.Name .. srcInfo)
			end
		end
	end

	return #names > 0 and table.concat(names, " | ") or "Không có script con trực tiếp"
end

local function detectActionLabel(obj)
	local txt = (obj:IsA("TextButton") or obj:IsA("TextLabel")) and cleanText(obj.Text) or ""
	local nameLower = string.lower(obj.Name)

	if txt ~= "" then return txt end

	for _, kw in ipairs(FISHING_KEYWORDS) do
		if string.find(nameLower, kw, 1, true) then
			return "Câu cá (" .. obj.Name .. ")"
		end
	end

	if string.find(nameLower, "dash", 1, true) then return "Dash" end
	if string.find(nameLower, "attack", 1, true) or string.find(nameLower, "m1", 1, true) or string.find(nameLower, "hit", 1, true) then
		return "Đánh"
	end
	return obj.Name
end

local function getSignalInfo(btn)
	local info = {}
	if typeof(getconnections) == "function" then
		local okClick, connsClick = pcall(getconnections, btn.MouseButton1Click)
		if okClick and type(connsClick) == "table" then
			table.insert(info, "Click:" .. tostring(#connsClick))
		end
		local okAct, connsAct = pcall(getconnections, btn.Activated)
		if okAct and type(connsAct) == "table" then
			table.insert(info, "Activated:" .. tostring(#connsAct))
		end
	end
	return #info > 0 and table.concat(info, ", ") or "N/A"
end

-- Kéo thả mượt, phân biệt Tap vs Drag để không nuốt cú chạm nút
local function makeDraggable(dragHandle, targetFrame)
	local dragging = false
	local movedFar = false
	local activeInput = nil
	local dragStart = Vector2.zero
	local startPos = UDim2.new()

	dragHandle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			movedFar = false
			activeInput = input
			dragStart = Vector2.new(input.Position.X, input.Position.Y)
			startPos = targetFrame.Position
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if not dragging or input ~= activeInput then return end
		local cur = Vector2.new(input.Position.X, input.Position.Y)
		local delta = cur - dragStart
		if delta.Magnitude > 6 then
			movedFar = true
		end
		if movedFar then
			local cam = workspace.CurrentCamera
			local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
			local maxX = math.max(0, vp.X - targetFrame.AbsoluteSize.X)
			local maxY = math.max(0, vp.Y - targetFrame.AbsoluteSize.Y)
			local newX = math.clamp(startPos.X.Offset + delta.X, 0, maxX)
			local newY = math.clamp(startPos.Y.Offset + delta.Y, 0, maxY)
			targetFrame.Position = UDim2.new(0, newX, 0, newY)
		end
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input == activeInput then
			dragging = false
			activeInput = nil
			task.delay(0.05, function()
				movedFar = false
			end)
		end
	end)

	return function()
		return movedFar
	end
end

local function bindTap(btn, callback)
	local lastFire = 0
	local function fire()
		local now = os.clock()
		if now - lastFire < 0.15 then return end
		lastFire = now
		callback()
	end
	btn.Activated:Connect(fire)
	btn.MouseButton1Click:Connect(fire)
end

-- Xóa GUI cũ nếu chạy lại script
local oldGui = guiParent:FindFirstChild("ActionScannerMobileGUI")
if oldGui then oldGui:Destroy() end

-- ================== GIAO DIỆN MOBILE ==================
local screenGui = Instance.new("ScreenGui")
screenGui.Name = "ActionScannerMobileGUI"
screenGui.ResetOnSpawn = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.DisplayOrder = 2147483647
screenGui.IgnoreGuiInset = true
screenGui.Parent = guiParent

local vpNow = (workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize) or Vector2.new(1280, 720)
local menuWidth = math.clamp(math.floor(vpNow.X * 0.62), 300, 480)
local menuHeight = math.clamp(math.floor(vpNow.Y * 0.68), 240, 390)

-- Nút mở/đóng nổi cho điện thoại
local toggleBtn = Instance.new("TextButton")
toggleBtn.Name = "MobileToggle"
toggleBtn.Size = UDim2.new(0, 108, 0, 40)
toggleBtn.Position = UDim2.new(0, 12, 0, 48)
toggleBtn.BackgroundColor3 = Color3.fromRGB(35, 110, 225)
toggleBtn.TextColor3 = Color3.new(1, 1, 1)
toggleBtn.Font = Enum.Font.GothamBold
toggleBtn.TextSize = 13
toggleBtn.Text = "Mở Menu"
toggleBtn.Active = true
toggleBtn.ZIndex = 10
toggleBtn.Parent = screenGui
Instance.new("UICorner", toggleBtn).CornerRadius = UDim2.new(0, 8)
local tStroke = Instance.new("UIStroke", toggleBtn)
tStroke.Color = Color3.fromRGB(140, 190, 255)
tStroke.Thickness = 1

-- Khung menu chính
local mainFrame = Instance.new("Frame")
mainFrame.Name = "MainMenu"
mainFrame.Size = UDim2.new(0, menuWidth, 0, menuHeight)
mainFrame.Position = UDim2.new(0, 12, 0, 96)
mainFrame.BackgroundColor3 = Color3.fromRGB(20, 21, 28)
mainFrame.BorderSizePixel = 0
mainFrame.Visible = false
mainFrame.Active = true
mainFrame.ZIndex = 20
mainFrame.Parent = screenGui
Instance.new("UICorner", mainFrame).CornerRadius = UDim2.new(0, 12)
local mStroke = Instance.new("UIStroke", mainFrame)
mStroke.Color = Color3.fromRGB(65, 72, 95)
mStroke.Thickness = 1

-- Thanh tiêu đề
local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 38)
header.BackgroundColor3 = Color3.fromRGB(29, 31, 42)
header.BorderSizePixel = 0
header.Active = true
header.Parent = mainFrame
Instance.new("UICorner", header).CornerRadius = UDim2.new(0, 12)

local titleLabel = Instance.new("TextLabel")
titleLabel.Size = UDim2.new(1, -96, 1, 0)
titleLabel.Position = UDim2.new(0, 10, 0, 0)
titleLabel.BackgroundTransparency = 1
titleLabel.TextColor3 = Color3.fromRGB(240, 246, 255)
titleLabel.Font = Enum.Font.GothamBold
titleLabel.TextSize = 13
titleLabel.TextXAlignment = Enum.TextXAlignment.Left
titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
titleLabel.Text = "Quét Màn Hình (Mobile)"
titleLabel.Parent = header

local miniBtn = Instance.new("TextButton")
miniBtn.Size = UDim2.new(0, 34, 0, 26)
miniBtn.Position = UDim2.new(1, -80, 0.5, -13)
miniBtn.BackgroundColor3 = Color3.fromRGB(65, 70, 88)
miniBtn.TextColor3 = Color3.new(1, 1, 1)
miniBtn.Font = Enum.Font.GothamBold
miniBtn.TextSize = 14
miniBtn.Text = "-"
miniBtn.ZIndex = 25
miniBtn.Parent = header
Instance.new("UICorner", miniBtn).CornerRadius = UDim2.new(0, 6)

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.new(0, 34, 0, 26)
closeBtn.Position = UDim2.new(1, -40, 0.5, -13)
closeBtn.BackgroundColor3 = Color3.fromRGB(190, 60, 65)
closeBtn.TextColor3 = Color3.new(1, 1, 1)
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 13
closeBtn.Text = "X"
closeBtn.ZIndex = 25
closeBtn.Parent = header
Instance.new("UICorner", closeBtn).CornerRadius = UDim2.new(0, 6)

makeDraggable(header, mainFrame)
local toggleWasDragged = makeDraggable(toggleBtn, toggleBtn)

-- Vùng nội dung
local bodyFrame = Instance.new("Frame")
bodyFrame.Size = UDim2.new(1, 0, 1, -38)
bodyFrame.Position = UDim2.new(0, 0, 0, 38)
bodyFrame.BackgroundTransparency = 1
bodyFrame.Parent = mainFrame

local statusLabel = Instance.new("TextLabel")
statusLabel.Size = UDim2.new(1, -16, 0, 20)
statusLabel.Position = UDim2.new(0, 8, 0, 4)
statusLabel.BackgroundTransparency = 1
statusLabel.TextColor3 = Color3.fromRGB(165, 178, 200)
statusLabel.Font = Enum.Font.Gotham
statusLabel.TextSize = 11
statusLabel.TextXAlignment = Enum.TextXAlignment.Left
statusLabel.TextTruncate = Enum.TextTruncate.AtEnd
statusLabel.Text = "Chạm Quét để lấy danh sách trên màn hình"
statusLabel.Parent = bodyFrame

-- Hàng nút cảm ứng
local btnRow = Instance.new("Frame")
btnRow.Size = UDim2.new(1, -16, 0, 34)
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
	b.TextSize = 11
	b.Text = text
	b.Parent = btnRow
	Instance.new("UICorner", b).CornerRadius = UDim2.new(0, 7)
	return b
end

local scanBtn     = makeButton("Quét", Color3.fromRGB(40, 165, 90), 0.00, 0.17)
local clearBtn    = makeButton("Xóa", Color3.fromRGB(180, 110, 40), 0.17, 0.14)
local copyBtn     = makeButton("Copy thứ tự", Color3.fromRGB(60, 115, 220), 0.31, 0.26)
local copyJsonBtn = makeButton("Copy JSON", Color3.fromRGB(45, 150, 165), 0.57, 0.25)
local outBtn      = makeButton("Output", Color3.fromRGB(95, 80, 185), 0.82, 0.18)

-- Ô lọc + nút xóa lọc nhanh
local filterRow = Instance.new("Frame")
filterRow.Size = UDim2.new(1, -16, 0, 32)
filterRow.Position = UDim2.new(0, 8, 0, 66)
filterRow.BackgroundTransparency = 1
filterRow.Parent = bodyFrame

local filterBox = Instance.new("TextBox")
filterBox.Size = UDim2.new(1, -54, 1, 0)
filterBox.BackgroundColor3 = Color3.fromRGB(13, 14, 19)
filterBox.TextColor3 = Color3.fromRGB(235, 242, 255)
filterBox.PlaceholderColor3 = Color3.fromRGB(120, 130, 150)
filterBox.PlaceholderText = "Lọc: đánh, dash, câu cá..."
filterBox.ClearTextOnFocus = false
filterBox.Font = Enum.Font.Gotham
filterBox.TextSize = 12
filterBox.TextXAlignment = Enum.TextXAlignment.Left
filterBox.Text = ""
filterBox.Parent = filterRow
Instance.new("UICorner", filterBox).CornerRadius = UDim2.new(0, 7)
Instance.new("UIPadding", filterBox).PaddingLeft = UDim2.new(0, 8)

local clearFilterBtn = Instance.new("TextButton")
clearFilterBtn.Size = UDim2.new(0, 48, 1, 0)
clearFilterBtn.Position = UDim2.new(1, -48, 0, 0)
clearFilterBtn.BackgroundColor3 = Color3.fromRGB(68, 72, 88)
clearFilterBtn.TextColor3 = Color3.new(1, 1, 1)
clearFilterBtn.Font = Enum.Font.GothamBold
clearFilterBtn.TextSize = 11
clearFilterBtn.Text = "Bỏ lọc"
clearFilterBtn.Parent = filterRow
Instance.new("UICorner", clearFilterBtn).CornerRadius = UDim2.new(0, 7)

-- Danh sách cuộn
local scroll = Instance.new("ScrollingFrame")
scroll.Size = UDim2.new(1, -16, 1, -110)
scroll.Position = UDim2.new(0, 8, 0, 104)
scroll.BackgroundColor3 = Color3.fromRGB(13, 14, 19)
scroll.BorderSizePixel = 0
scroll.ScrollBarThickness = 6
scroll.ScrollingDirection = Enum.ScrollingDirection.Y
scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
scroll.Parent = bodyFrame
Instance.new("UICorner", scroll).CornerRadius = UDim2.new(0, 7)

local listLayout = Instance.new("UIListLayout")
listLayout.SortOrder = Enum.SortOrder.LayoutOrder
listLayout.Padding = UDim2.new(0, 5)
listLayout.Parent = scroll

local pad = Instance.new("UIPadding", scroll)
pad.PaddingTop = UDim2.new(0, 6)
pad.PaddingLeft = UDim2.new(0, 6)
pad.PaddingRight = UDim2.new(0, 6)
pad.PaddingBottom = UDim2.new(0, 8)

-- ================== ĐỊNH DẠNG & XUẤT ==================
local function getHistoryFor(code)
	local history = actionHistory[code]
	return (history and #history > 0) and history or {}
end

local function formatItemBlock(item)
	local history = getHistoryFor(item.code)
	local actionText = (#history > 0)
		and table.concat(history, " -> ")
		or ("Chưa chạm (dự đoán: " .. item.action .. ", sig: " .. item.signals .. ")")

	return table.concat({
		string.format("%d %s", item.index, item.action),
		string.format("name:%s", item.name),
		string.format("script:%s", item.scriptInfo),
		string.format("mã:%s", item.code),
		string.format("hành động:%s", actionText),
		string.format("path:%s", item.path),
		string.format("size/pos:%dx%d @ (%d,%d)", item.sizeX, item.sizeY, item.posX, item.posY),
	}, "\n")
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
			action = item.action,
			name = item.name,
			className = item.className,
			script = item.scriptInfo,
			code = item.code,
			signals = item.signals,
			actionsRecorded = getHistoryFor(item.code),
			path = item.path,
			size = { x = item.sizeX, y = item.sizeY },
			position = { x = item.posX, y = item.posY },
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
		lbl.BackgroundColor3 = Color3.fromRGB(24, 26, 36)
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

	statusLabel.Text = string.format("Quét: %d mục (hiện %d)", #scannedItems, #items)
end

local function recordAction(code, eventName)
	actionHistory[code] = actionHistory[code] or {}
	local t = string.format("%.1fs", os.clock() % 1000)
	table.insert(actionHistory[code], eventName .. "@" .. t)
	if mainFrame.Visible and not isMinimized then
		renderList()
	end
end

local function hookInteractive(btn, code)
	if hookedButtons[btn] then return end
	hookedButtons[btn] = true
	if btn:IsA("GuiButton") then
		btn.Activated:Connect(function()
			recordAction(code, "Activated")
		end)
		btn.MouseButton1Click:Connect(function()
			recordAction(code, "Tap")
		end)
	end
end

-- ================== QUÉT MÀN HÌNH ==================
local function scanScreen()
	table.clear(scannedItems)
	local idx = 0

	for _, gui in ipairs(playerGui:GetChildren()) do
		if gui:IsA("ScreenGui") and not isOwnGui(gui) and gui.Enabled then
			for _, d in ipairs(gui:GetDescendants()) do
				if #scannedItems >= MAX_ITEMS then break end
				if d:IsA("GuiObject") and not isOwnGui(d) and isGuiVisibleTree(d) then
					local sz = d.AbsoluteSize
					local isInteractive = d:IsA("GuiButton")
					local hasText = (d:IsA("TextLabel") or d:IsA("TextBox")) and cleanText(d.Text) ~= ""

					if isInteractive or hasText or (sz.X >= 40 and sz.Y >= 24) then
						idx += 1
						local fullName = d:GetFullName()
						local code = makeCodeHash(fullName .. "|" .. d.ClassName)
						local item = {
							index = idx,
							action = detectActionLabel(d),
							name = d.Name,
							className = d.ClassName,
							path = fullName,
							code = code,
							scriptInfo = findAttachedScripts(d),
							signals = isInteractive and getSignalInfo(d) or "N/A",
							sizeX = math.floor(sz.X),
							sizeY = math.floor(sz.Y),
							posX = math.floor(d.AbsolutePosition.X),
							posY = math.floor(d.AbsolutePosition.Y),
						}
						table.insert(scannedItems, item)

						if isInteractive then
							hookInteractive(d, code)
						end
					end
				end
			end
		end
	end

	renderList()
end

-- ================== SỰ KIỆN NÚT ==================
local function setMenuVisible(vis)
	mainFrame.Visible = vis
	toggleBtn.Text = vis and "Đóng Menu" or "Mở Menu"
end

bindTap(toggleBtn, function()
	if toggleWasDragged() then return end
	setMenuVisible(not mainFrame.Visible)
end)

bindTap(closeBtn, function()
	setMenuVisible(false)
end)

bindTap(miniBtn, function()
	isMinimized = not isMinimized
	bodyFrame.Visible = not isMinimized
	miniBtn.Text = isMinimized and "+" or "-"
	mainFrame.Size = isMinimized
		and UDim2.new(0, menuWidth, 0, 38)
		or UDim2.new(0, menuWidth, 0, menuHeight)
end)

bindTap(scanBtn, scanScreen)

bindTap(clearBtn, function()
	table.clear(scannedItems)
	table.clear(actionHistory)
	renderList()
end)

bindTap(copyBtn, function()
	local payload, count = buildTextPayload()
	sendToClipboardOrOutput("text thứ tự", payload, count)
end)

bindTap(copyJsonBtn, function()
	local payload, count = buildJsonPayload()
	sendToClipboardOrOutput("JSON", payload, count)
end)

bindTap(outBtn, function()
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

bindTap(clearFilterBtn, function()
	filterBox.Text = ""
	currentFilter = ""
	renderList()
end)
