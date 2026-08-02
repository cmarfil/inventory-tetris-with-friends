local DragAndDrop = require("InventoryTetris/System/DragAndDrop")
local ItemContainerGrid = require("InventoryTetris/Model/ItemContainerGrid")
local ItemGridUI = require("InventoryTetris/UI/Grid/ItemGridUI_rendering")

require("TimedActions/ISInventoryTransferAction")

local DEBUG_CONTAINER_BUTTON_DROP = false

local function debugDrop(...)
	if not DEBUG_CONTAINER_BUTTON_DROP then
		return
	end

	local msg = "[INVENTORY_TETRISP] DEBUG ContainerButtonDrop:"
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

local function getContainerName(container)
	if not container then
		return "nil"
	end

	local item = container:getContainingItem()
	if item then
		return tostring(item:getFullType()) .. " / " .. tostring(item:getName())
	end

	return tostring(container:getType())
end

local function getItemName(item)
	if not item then
		return "nil"
	end

	if item.getFullType then
		return tostring(item:getFullType())
	end

	return tostring(item)
end

local function isPageVisible(page)
	if not page then
		return false
	end

	if page.getIsVisible then
		return page:getIsVisible()
	end

	return page:isVisible()
end

local function isButtonVisible(button)
	if not button then
		return false
	end

	if button.getIsVisible then
		return button:getIsVisible()
	end

	if button.isVisible then
		return button:isVisible()
	end

	return true
end

local function isMouseOverButton(button, mx, my)
	if not button or not button.inventory then
		return false
	end

	if not isButtonVisible(button) then
		return false
	end

	local x = button:getAbsoluteX()
	local y = button:getAbsoluteY()
	local w = button:getWidth()
	local h = button:getHeight()

	return mx >= x and mx < x + w and my >= y and my < y + h
end

local function findButtonUnderMouseOnPage(page, mx, my)
	if not isPageVisible(page) or not page.backpacks then
		return nil
	end

	for _, button in ipairs(page.backpacks) do
		if isMouseOverButton(button, mx, my) then
			return button, page
		end
	end

	return nil
end

local function findContainerButtonUnderMouse(playerNum)
	local mx = getMouseX()
	local my = getMouseY()

	local playerInv = getPlayerInventory(playerNum)
	local button, page = findButtonUnderMouseOnPage(playerInv, mx, my)
	if button then
		return button, page
	end

	local lootInv = getPlayerLoot(playerNum)
	button, page = findButtonUnderMouseOnPage(lootInv, mx, my)
	if button then
		return button, page
	end

	return nil, nil
end

local function isTetrisDragging()
	if not DragAndDrop or not DragAndDrop.isDragging then
		return false
	end

	return safeCall(function()
		return DragAndDrop.isDragging() == true
	end, false)
end

local function endTetrisDrag()
	if DragAndDrop and DragAndDrop.endDrag then
		pcall(function()
			DragAndDrop.endDrag()
		end)
	end
end

local function getDraggedStacks()
	if not DragAndDrop or not DragAndDrop.getDraggedStacks then
		return nil
	end

	return safeCall(function()
		return DragAndDrop.getDraggedStacks()
	end, nil)
end

local function getContainedInventory(item)
	if not item or not item.IsInventoryContainer or not item:IsInventoryContainer() then
		return nil
	end

	if item.getInventory then
		local inv = safeCall(function()
			return item:getInventory()
		end, nil)

		if inv then
			return inv
		end
	end

	if item.getItemContainer then
		local inv = safeCall(function()
			return item:getItemContainer()
		end, nil)

		if inv then
			return inv
		end
	end

	return nil
end

local function isSelfContainerDrop(item, destInventory)
	local itemInventory = getContainedInventory(item)
	return itemInventory ~= nil and itemInventory == destInventory
end

local function forEachDraggedItem(callback)
	local stacks = getDraggedStacks()
	if not stacks then
		return 0
	end

	local seen = {}
	local count = 0

	local function visitVanillaStack(vanillaStack)
		if not vanillaStack or not vanillaStack.items then
			return
		end

		-- Vanilla/Inventory Tetris stack rows often store a duplicate/placeholder
		-- at index 1 and the real items from index 2 onward.
		local startIndex = 1
		if #vanillaStack.items >= 2 then
			startIndex = 2
		end

		for i = startIndex, #vanillaStack.items do
			local item = vanillaStack.items[i]
			if item then
				local key = item.getID and item:getID() or item
				if not seen[key] then
					seen[key] = true
					count = count + 1
					callback(item, vanillaStack)
				end
			end
		end
	end

	if stacks.items then
		visitVanillaStack(stacks)
	else
		for _, vanillaStack in ipairs(stacks) do
			visitVanillaStack(vanillaStack)
		end
	end

	return count
end

local function getCanAddDiagnostic(destInventory, playerNum, item)
	if not ItemContainerGrid or not ItemContainerGrid.GetOrCreate then
		return "no ItemContainerGrid"
	end

	local okGrid, containerGrid = pcall(function()
		return ItemContainerGrid.GetOrCreate(destInventory, playerNum)
	end)

	if not okGrid or not containerGrid then
		return "GetOrCreate failed"
	end

	if not containerGrid.canAddItem then
		return "no canAddItem"
	end

	local okCanAdd, canAdd = pcall(function()
		return containerGrid:canAddItem(item)
	end)

	if not okCanAdd then
		return "canAddItem error"
	end

	return "canAddItem=" .. tostring(canAdd)
end

local function canQueueTransfer(playerObj, playerNum, item, destInventory)
	if not playerObj then
		return false, "no player"
	end

	if not item then
		return false, "no item"
	end

	if not destInventory then
		return false, "no destination"
	end

	local srcInventory = item:getContainer()
	if not srcInventory then
		return false, "no source"
	end

	if srcInventory == destInventory then
		return false, "same source/destination"
	end

	if isSelfContainerDrop(item, destInventory) then
		return false, "cannot put container inside itself"
	end

	if item:isFavorite() and not destInventory:isInCharacterInventory(playerObj) then
		return false, "favorite item cannot move out of character inventory"
	end

	if destInventory.isItemAllowed and not destInventory:isItemAllowed(item) then
		return false, "destination rejects item"
	end

	return true, "ok"
end

local function queueDraggedItemsToButton(playerNum, button)
	if not button or not button.inventory then
		return false
	end

	local playerObj = getSpecificPlayer(playerNum)
	if not playerObj or playerObj:isDead() then
		return false
	end

	local destInventory = button.inventory
	local queued = 0
	local checked = 0

	debugDrop("button hit", "target=" .. getContainerName(destInventory))

	forEachDraggedItem(function(item)
		checked = checked + 1

		local canQueue, reason = canQueueTransfer(playerObj, playerNum, item, destInventory)
		local gridDiag = getCanAddDiagnostic(destInventory, playerNum, item)

		debugDrop(
			"checking",
			"item=" .. getItemName(item),
			"target=" .. getContainerName(destInventory),
			"reason=" .. tostring(reason),
			gridDiag
		)

		if canQueue then
			if item:isEquipped()
				and not playerObj:isPrimaryHandItem(item)
				and not playerObj:isSecondaryHandItem(item)
			then
				ISInventoryPaneContextMenu.unequipItem(item, playerNum)
			end

			local action = ISInventoryTransferAction:new(playerObj, item, item:getContainer(), destInventory)

			-- Do not set enforceTetrisRules here.
			-- This is a container-button drop, not a precise grid-position drop.
			-- InventoryTetris_InventoryTransferAction will auto-position after
			-- the vanilla transfer succeeds.
			ISTimedActionQueue.add(action)

			queued = queued + 1
			debugDrop("queued", "item=" .. getItemName(item), "target=" .. getContainerName(destInventory))
		else
			debugDrop("blocked", "item=" .. getItemName(item), "reason=" .. tostring(reason))
		end
	end)

	if queued > 0 then
		endTetrisDrag()
		debugDrop("finished", "queued=" .. tostring(queued), "checked=" .. tostring(checked))
		return true
	end

	debugDrop("nothing queued", "checked=" .. tostring(checked), "target=" .. getContainerName(destInventory))
	return false
end

Events.OnGameBoot.Add(function()
	if ItemGridUI._containerButtonDropTargetPatched then
		return
	end

	local oldOnMouseUpOutside = ItemGridUI.onMouseUpOutside

	ItemGridUI.onMouseUpOutside = function(self, x, y)
		if self and isTetrisDragging() then
			local playerNum = self.playerNum or 0
			local button = findContainerButtonUnderMouse(playerNum)

			if button then
				debugDrop("mouse released over container button")
				if queueDraggedItemsToButton(playerNum, button) then
					if self.clearSelectedStacks then
						self:clearSelectedStacks()
					end
					return true
				end
			else
				debugDrop("mouse up outside grid, no container button under mouse")
			end
		end

		return oldOnMouseUpOutside(self, x, y)
	end

	ItemGridUI._containerButtonDropTargetPatched = true
	print("[INVENTORY_TETRISP] ContainerButtonDropTarget patch active")
end)