require("ISUI/ISInventoryPane")
require("ISUI/ISInventoryPage")

local ScrollToContainerFix = {}

ScrollToContainerFix.DEBUG = false
ScrollToContainerFix.TOP_PADDING = 4
ScrollToContainerFix.PENDING_SCROLL_TICKS = 2

local function debugLog(...)
	if not ScrollToContainerFix.DEBUG then
		return
	end

	local msg = "[INVENTORY_TETRISP] ScrollToContainerFix:"
	for i = 1, select("#", ...) do
		msg = msg .. " " .. tostring(select(i, ...))
	end
	print(msg)
end

local function safeCall(fn, fallback)
	local ok, result = pcall(fn)
	if ok then
		return result
	end
	return fallback
end

local function getInventoryName(inventory)
	if not inventory then
		return "nil"
	end

	local item = inventory:getContainingItem()
	if item then
		return tostring(item:getFullType()) .. " / " .. tostring(item:getName())
	end

	return tostring(inventory:getType())
end

local function getPaneContentHeight(pane)
	if pane and pane.tetrisContentPane and pane.tetrisContentPane.getHeight then
		return pane.tetrisContentPane:getHeight() or 0
	end

	if pane and pane.getHeight then
		return pane:getHeight() or 0
	end

	return 0
end

local function getPaneScrollHeight(pane)
	if pane and pane.getScrollHeight then
		return pane:getScrollHeight() or 0
	end

	return 0
end

local function getPaneYScroll(pane)
	if pane and pane.getYScroll then
		return pane:getYScroll() or 0
	end

	return 0
end

local function setPaneYScroll(pane, value)
	if pane and pane.setYScroll then
		pane:setYScroll(value)
	end
end

local function findContainerUiForInventory(pane, inventory)
	if not pane or not inventory or not pane.gridContainerUis then
		return nil
	end

	for _, gridContainerUi in ipairs(pane.gridContainerUis) do
		if gridContainerUi and gridContainerUi.inventory == inventory then
			return gridContainerUi
		end
	end

	return nil
end

local function clampYScroll(pane, targetScroll)
	if targetScroll > 0 then
		return 0
	end

	local scrollHeight = getPaneScrollHeight(pane)
	local contentHeight = getPaneContentHeight(pane)
	local maxScrollDistance = math.max(0, scrollHeight - contentHeight)
	local minScroll = -maxScrollDistance

	if targetScroll < minScroll then
		return minScroll
	end

	return targetScroll
end

function ScrollToContainerFix.scrollToContainerExact(pane, inventory, reason)
	if not pane or not inventory or not pane.gridContainerUis then
		return false
	end

	if pane.updateTetrisContentPanel then
		pane:updateTetrisContentPanel()
	end

	local containerUi = findContainerUiForInventory(pane, inventory)
	if not containerUi then
		debugLog("missing container ui", getInventoryName(inventory), tostring(reason))
		return false
	end

	local currentScroll = getPaneYScroll(pane)
	local currentY = containerUi:getY()

	-- Inventory Tetris stores actual UI Y as:
	-- layoutY + currentYScroll.
	-- So layoutY is the stable unscrolled position.
	local layoutY = currentY - currentScroll

	local targetScroll = -(layoutY - ScrollToContainerFix.TOP_PADDING)
	targetScroll = clampYScroll(pane, targetScroll)

	setPaneYScroll(pane, targetScroll)

	if pane.updateTetrisContentPanel then
		pane:updateTetrisContentPanel()
	end

	debugLog(
		"scrolled",
		getInventoryName(inventory),
		"reason=" .. tostring(reason),
		"layoutY=" .. tostring(layoutY),
		"targetScroll=" .. tostring(targetScroll)
	)

	return true
end

local function getSelectedInventory(page, fallbackButton)
	if page and page.selectedButton and page.selectedButton.inventory then
		return page.selectedButton.inventory
	end

	if fallbackButton and fallbackButton.inventory then
		return fallbackButton.inventory
	end

	if page and page.inventoryPane and page.inventoryPane.inventory then
		return page.inventoryPane.inventory
	end

	return nil
end

local function queuePendingScroll(page, inventory)
	if not page or not inventory then
		return
	end

	page._tetrisScrollFixPendingInventory = inventory
	page._tetrisScrollFixPendingTicks = ScrollToContainerFix.PENDING_SCROLL_TICKS
end

local function runPendingScroll(page, reason)
	if not page or not page.inventoryPane then
		return
	end

	local inventory = page._tetrisScrollFixPendingInventory
	local ticks = page._tetrisScrollFixPendingTicks or 0

	if not inventory or ticks <= 0 then
		return
	end

	ScrollToContainerFix.scrollToContainerExact(page.inventoryPane, inventory, reason)

	page._tetrisScrollFixPendingTicks = ticks - 1
	if page._tetrisScrollFixPendingTicks <= 0 then
		page._tetrisScrollFixPendingInventory = nil
	end
end

Events.OnGameBoot.Add(function()
	if ISInventoryPane._tetrisScrollToContainerFixPatched then
		return
	end

	local oldScrollToContainer = ISInventoryPane.scrollToContainer
	function ISInventoryPane:scrollToContainer(inventory)
		if ScrollToContainerFix.scrollToContainerExact(self, inventory, "scrollToContainer") then
			return true
		end

		if oldScrollToContainer then
			return oldScrollToContainer(self, inventory)
		end

		return false
	end

	local oldSelectContainer = ISInventoryPage.selectContainer
	function ISInventoryPage:selectContainer(button)
		local result = oldSelectContainer(self, button)

		local inventory = getSelectedInventory(self, button)
		if inventory and self.inventoryPane then
			ScrollToContainerFix.scrollToContainerExact(self.inventoryPane, inventory, "selectContainer")
			queuePendingScroll(self, inventory)
		end

		return result
	end

	local oldOnMouseWheel = ISInventoryPage.onMouseWheel
	function ISInventoryPage:onMouseWheel(del)
		local wasCycleContainer = false
		if self.isCycleContainerKeyDown then
			wasCycleContainer = self:isCycleContainerKeyDown() == true
		end

		local result = oldOnMouseWheel(self, del)

		-- Reorder Containers temporarily sorts backpack buttons while mouse-wheel
		-- cycling, then restores them after the original wheel handler returns.
		-- Run our final scroll after that wrapper has finished.
		if wasCycleContainer then
			local inventory = getSelectedInventory(self, nil)
			if inventory and self.inventoryPane then
				ScrollToContainerFix.scrollToContainerExact(self.inventoryPane, inventory, "mouseWheelCycle")
				queuePendingScroll(self, inventory)
			end
		end

		return result
	end

	local oldUpdate = ISInventoryPage.update
	function ISInventoryPage:update(...)
		local result = oldUpdate(self, ...)

		runPendingScroll(self, "pendingUpdate")

		return result
	end

	ISInventoryPane._tetrisScrollToContainerFixPatched = true
	print("[INVENTORY_TETRISP] ScrollToContainerFix patch active")
end)

return ScrollToContainerFix