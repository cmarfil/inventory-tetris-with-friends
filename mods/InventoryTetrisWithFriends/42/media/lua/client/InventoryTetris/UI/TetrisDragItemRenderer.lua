require("ISUI/ISUIElement")
local TetrisItemData = require("InventoryTetris/Data/TetrisItemData")
local ItemStack = require("InventoryTetris/Model/ItemStack")
local OPT = require("InventoryTetris/Settings")
local DragAndDrop = require("InventoryTetris/System/DragAndDrop")
local ItemGridUI = require("InventoryTetris/UI/Grid/ItemGridUI")

---@class DragItemRenderer : ISUIElement
---@field equipmentUiPanel ISUIElement
---@field playerNum integer
local DragItemRenderer = ISUIElement:derive("DragItemRenderer")

---@param equipmentUiPanel ISUIElement
---@param playerNum integer
---@return DragItemRenderer
function DragItemRenderer:new(equipmentUiPanel, playerNum)
    ---@type DragItemRenderer
    local o = ISUIElement:new(0, 0, 0, 0)
    setmetatable(o, self)
    self.__index = self

    o.equipmentUiPanel = equipmentUiPanel
    o.playerNum = playerNum
    return o
end

function DragItemRenderer:prerender()
    self:bringToTop()
end

local function isMouseActuallyInsideElement(element)
    if not element then
        return false
    end

    if element.isVisible then
        local okVisible, visible = pcall(function()
            return element:isVisible()
        end)

        if okVisible and visible == false then
            return false
        end
    end

    if not element.getAbsoluteX or not element.getAbsoluteY or not element.getWidth or not element.getHeight then
        return false
    end

    local ok, x, y, w, h = pcall(function()
        return element:getAbsoluteX(), element:getAbsoluteY(), element:getWidth(), element:getHeight()
    end)

    if not ok or not x or not y or not w or not h then
        return false
    end

    local mx = getMouseX()
    local my = getMouseY()

    return mx >= x and mx <= x + w and my >= y and my <= y + h
end

function DragItemRenderer:render()
    local stacks = DragAndDrop.getDraggedStacks()
    local item = DragAndDrop.getDraggedItem()
    if not item then
        return
    end

    local x = self:getMouseX()
    local y = self:getMouseY()

    local isRotated = DragAndDrop.isDraggedItemRotated() == true

    local itemW, itemH = 1, 1

    -- Narrow fix:
    -- The old check used equipmentUiPanel:isMouseOver(), which can apparently
    -- get stale until the inventory UI is closed/reopened. When it gets stuck
    -- true, the dragged icon is forced to 1x1 and rotation appears broken.
    --
    -- Keep the intended 1x1 behavior only when the mouse is actually inside
    -- the equipment panel's current screen bounds.
    local force1x1 = isMouseActuallyInsideElement(self.equipmentUiPanel)

    if not force1x1 then
        itemW, itemH = TetrisItemData.getItemSize(item, isRotated)
    end

    local xPos = x - itemW * OPT.CELL_SIZE / 2
    local yPos = y - itemH * OPT.CELL_SIZE / 2

    local playerObj = getSpecificPlayer(self.playerNum)
    if playerObj:isDead() then
        DragAndDrop.endDrag()
        return
    end

    local stack = ItemStack.createTempStack(item)
    local vanillaStack = DragAndDrop.getDraggedStack()

    -- Keep the temporary dragged-icon stack synced with the live drag rotation.
    -- This is visual-only and does not change saved grid placement.
    if type(stack) == "table" then
        stack.isRotated = isRotated
    end

    stack.count = vanillaStack and vanillaStack.count or 2
    stack.count = stack.count - 1

    self:suspendStencil()

    local shadowOffset = math.floor(OPT.SCALE + 0.5)

    local instructions = {
        {
            stack,
            item,
            xPos,
            yPos,
            itemW,
            itemH,
            1,
            isRotated,
            false,
            true
        }
    }

    ItemGridUI._bulkRenderGridStacks(self, instructions, 1, playerObj)

    if stacks and #stacks > 1 then
        local text = "+" .. tostring(#stacks - 1)
        self:drawText(text, xPos + itemW * OPT.CELL_SIZE + shadowOffset, yPos + shadowOffset, 0, 0, 0, 1, UIFont.Small)
        self:drawText(text, xPos + itemW * OPT.CELL_SIZE, yPos, 1, 1, 1, 1, UIFont.Small)
    end

    self:resumeStencil()
end

return DragItemRenderer