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

local scannedItems = {}
local actionHistory = {}
local hookedButtons = {}
local currentFilter = ""
local isMinimized = false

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

-- Kéo thả mượt dành riêng cho Frame / Handle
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
		local newX = math.clamp(startPos.X.Offset + delta.X, 0, maxX)
		local newY = math.clamp(startPos.Y.Offset + delta.Y, 0, maxY)
		targetFrame.Position = UDim2.new(0, newX, 0, newY)
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input == activeInput then
			dragging = false
			activeInput = nil
		end
	end)
end

-- Ưu tiên PlayerGui để tránh executor chặn input trên gethui()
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

	local x = math.clamp(frame.Position.X.Offset, 8, math.max(8, vp.X - frame.Size.X.Offset - 8))
	local y = math.clamp(frame.Position.Y.Offset, 8, math.max(8, vp.Y - frame.Size.Y.Offset - 8))
	frame.Position = UDim2.new(0, x, 0, y)
end

-- ================== NÚT BẬT/TẮT (TÁCH RIÊNG + CÓ TAY KÉO) ==================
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
dragPill.Position = UDim2.new(0, 0, 0, 0)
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
local menuWidth = math.clamp(math.floor(vpNow.X * 0.66), 310, 500)
local menuHeight = math.clamp(math.floor(vpNow.Y * 0.70), 250, 410)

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
titleLabel.Text = "Action Scanner Mobile v2"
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
statusLabel.Text = "Sẵn sàng - chạm Quét để lấy danh sách"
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
	b.TextSize = 11
	b.Text = text
	b.Parent = btnRow
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 7)
	return b
end

local scanBtn     = makeButton("Quét", Color3.fromRGB(40, 165, 90), 0.00, 0.17)
local clearBtn    = makeButton("Xóa", Color3.fromRGB(180, 110, 40), 0.17, 0.14)
local copyBtn     = makeButton("Copy thứ tự", Color3.fromRGB(60, 115, 220), 0.31, 0.26)
local copyJsonBtn = makeButton("Copy JSON", Color3.fromRGB(45, 150, 165), 0.57, 0.25)
local outBtn      = makeButton("Output", Color3.fromRGB(95, 80, 185), 0.82, 0.18)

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
filterBox.PlaceholderText = "Lọc: đánh, dash, câu cá..."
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
	clearTable(scannedItems)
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

-- ================== SỰ KIỆN NÚT (BẮT ĐỦ CLICK + ACTIVATED) ==================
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
	if vis then
		clampFrameToViewport(mainFrame)
	end
	toggleBtn.Text = vis and "Đóng Menu" or "Mở Menu"
	toggleBtn.BackgroundColor3 = vis and Color3.fromRGB(205, 72, 78) or Color3.fromRGB(35, 115, 235)
end

bindPress(toggleBtn, function()
	setMenuVisible(not mainFrame.Visible)
end)

bindPress(closeBtn, function()
	setMenuVisible(false)
end)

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

bindPress(scanBtn, scanScreen)
bindPress(clearBtn, function()
	clearTable(scannedItems)
	clearTable(actionHistory)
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
