-- Inventory Tetris / Drag and render size debug
-- Default: OFF. Set DEBUG_DRAG_RENDER_SIZE = true, restart the game, reproduce the issue, then send console.txt.

local DEBUG_DRAG_RENDER_SIZE = false

-- Hard-disabled means this file installs no hooks, registers no events,
-- and requires no Inventory Tetris files unless DEBUG_DRAG_RENDER_SIZE is true.
if not DEBUG_DRAG_RENDER_SIZE then
    return
end

-- Optional filters. Leave nil to trace all dragged/rendered items.
local TARGET_FULL_TYPE = nil              -- Example: "Moveables.Moveable.WhiteBath"
local TARGET_DISPLAY_CONTAINS = nil       -- Example: "White Bath"
local TRACE_DRAG_RENDERER = true
local TRACE_GRID_RENDERER = true
local TRACE_ONLY_SUSPICIOUS_GRID_RENDERS = false
local TRACE_EVERY_N_FRAMES_PER_ITEM = 30

local PREFIX = "[INVENTORY_TETRIS] [DragRenderSizeDebug]"
local installed = false
local renderCounters = {}

local function safe(fn, fallback)
    local ok, result = pcall(fn)
    if ok then return result end
    return fallback
end

local function say(...)
    local msg = PREFIX
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function method0(obj, name, fallback)
    if not obj then return fallback end
    local fn = obj[name]
    if not fn then return fallback end
    return safe(function() return fn(obj) end, fallback)
end

local function lowerContains(text, needle)
    if not text or not needle then return false end
    text = string.lower(tostring(text))
    needle = string.lower(tostring(needle))
    return string.find(text, needle, 1, true) ~= nil
end

local function itemId(item)
    if not item then return "nil" end
    return tostring(method0(item, "getID", tostring(item)))
end

local function itemText(item)
    if not item then return "item=nil" end
    return "item=" .. tostring(method0(item, "getFullType", tostring(item)))
        .. " id=" .. itemId(item)
        .. " display=" .. tostring(method0(item, "getDisplayName", method0(item, "getName", "?")))
        .. " cat=" .. tostring(method0(item, "getCategory", "?"))
end

local function isTargetItem(item)
    if not item then return false end
    local fType = method0(item, "getFullType", nil)
    local display = method0(item, "getDisplayName", method0(item, "getName", nil))

    if TARGET_FULL_TYPE and fType ~= TARGET_FULL_TYPE then
        return false
    end
    if TARGET_DISPLAY_CONTAINS and not lowerContains(display, TARGET_DISPLAY_CONTAINS) and not lowerContains(fType, TARGET_DISPLAY_CONTAINS) then
        return false
    end
    return true
end

local function shouldLog(key)
    renderCounters[key] = (renderCounters[key] or 0) + 1
    return renderCounters[key] == 1 or (TRACE_EVERY_N_FRAMES_PER_ITEM > 0 and renderCounters[key] % TRACE_EVERY_N_FRAMES_PER_ITEM == 0)
end

local function textureData(texture)
    if not texture then
        return nil
    end
    return {
        width = method0(texture, "getWidth", nil),
        height = method0(texture, "getHeight", nil),
        widthOrig = method0(texture, "getWidthOrig", nil),
        heightOrig = method0(texture, "getHeightOrig", nil),
        offsetX = method0(texture, "getOffsetX", nil),
        offsetY = method0(texture, "getOffsetY", nil),
        xStart = method0(texture, "getXStart", nil),
        yStart = method0(texture, "getYStart", nil),
        xEnd = method0(texture, "getXEnd", nil),
        yEnd = method0(texture, "getYEnd", nil)
    }
end

local function textureText(item)
    local texture = item and (method0(item, "getTex", nil) or method0(item, "getTexture", nil)) or nil
    local data = textureData(texture)
    if not data then return "texture=nil" end
    return "texture=" .. tostring(texture)
        .. " packed=" .. tostring(data.width) .. "x" .. tostring(data.height)
        .. " orig=" .. tostring(data.widthOrig) .. "x" .. tostring(data.heightOrig)
        .. " offset=" .. tostring(data.offsetX) .. "," .. tostring(data.offsetY)
        .. " uvStart=" .. tostring(data.xStart) .. "," .. tostring(data.yStart)
        .. " uvEnd=" .. tostring(data.xEnd) .. "," .. tostring(data.yEnd)
end

local function sizeText(TetrisItemData, item, isRotated)
    local w, h = safe(function() return TetrisItemData.getItemSize(item, isRotated) end, nil)
    local nw, nh = safe(function() return TetrisItemData.getItemSize(item, false) end, nil)
    local rw, rh = safe(function() return TetrisItemData.getItemSize(item, true) end, nil)
    local uw, uh = safe(function()
        if TetrisItemData.getItemSizeUnsquished then
            return TetrisItemData.getItemSizeUnsquished(item)
        end
    end, nil)

    local text = "sizeCurrent=" .. tostring(w) .. "x" .. tostring(h)
        .. " sizeNormal=" .. tostring(nw) .. "x" .. tostring(nh)
        .. " sizeRotated=" .. tostring(rw) .. "x" .. tostring(rh)
        .. " rotated=" .. tostring(isRotated)
    if uw then
        text = text .. " unsquished=" .. tostring(uw) .. "x" .. tostring(uh)
    end
    return text
end

local function renderFormulaText(OPT, item, w, h, isRotated)
    local texture = item and (method0(item, "getTex", nil) or method0(item, "getTexture", nil)) or nil
    local data = textureData(texture)
    if not data then return "formula texture=nil" end

    local SCALE = OPT.SCALE
    local CELL_SIZE = OPT.CELL_SIZE
    local TEXTURE_SIZE = OPT.TEXTURE_SIZE
    local TEXTURE_PAD = OPT.TEXTURE_PAD

    local totalWidth = w * CELL_SIZE - w + 1
    local totalHeight = h * CELL_SIZE - h + 1
    local minDimension = math.min(w, h)
    local largestDimension = math.max(data.widthOrig or 0, data.heightOrig or 0)
    local correctiveScale = 1.0
    if largestDimension > 32 then
        correctiveScale = 32 / largestDimension
    end

    local targetScale = SCALE * minDimension
    local mainTexScale = correctiveScale * targetScale
    local drawW = (data.width or 0) * mainTexScale
    local drawH = (data.height or 0) * mainTexScale
    local xOffset = (data.offsetX or 0) * mainTexScale
    local yOffset = (data.offsetY or 0) * mainTexScale

    local projectedW = drawW
    local projectedH = drawH
    if isRotated then
        projectedW, projectedH = drawH, drawW
    end

    local exceeds = projectedW > totalWidth or projectedH > totalHeight
    local offsetExceeds = xOffset < 0 or yOffset < 0 or xOffset + projectedW > totalWidth or yOffset + projectedH > totalHeight

    return "OPT scale=" .. tostring(SCALE)
        .. " cell=" .. tostring(CELL_SIZE)
        .. " textureSize=" .. tostring(TEXTURE_SIZE)
        .. " pad=" .. tostring(TEXTURE_PAD)
        .. " boxPx=" .. tostring(totalWidth) .. "x" .. tostring(totalHeight)
        .. " minDim=" .. tostring(minDimension)
        .. " correctiveScale=" .. tostring(correctiveScale)
        .. " mainTexScale=" .. tostring(mainTexScale)
        .. " projectedDrawPx=" .. tostring(projectedW) .. "x" .. tostring(projectedH)
        .. " texOffsetPx=" .. tostring(xOffset) .. "," .. tostring(yOffset)
        .. " exceedsBox=" .. tostring(exceeds)
        .. " offsetExceedsBox=" .. tostring(offsetExceeds)
end

local function isSuspiciousRender(OPT, item, w, h, isRotated)
    local texture = item and (method0(item, "getTex", nil) or method0(item, "getTexture", nil)) or nil
    local data = textureData(texture)
    if not data then return false end

    local totalWidth = w * OPT.CELL_SIZE - w + 1
    local totalHeight = h * OPT.CELL_SIZE - h + 1
    local minDimension = math.min(w, h)
    local largestDimension = math.max(data.widthOrig or 0, data.heightOrig or 0)
    local correctiveScale = 1.0
    if largestDimension > 32 then correctiveScale = 32 / largestDimension end
    local mainTexScale = correctiveScale * OPT.SCALE * minDimension
    local drawW = (data.width or 0) * mainTexScale
    local drawH = (data.height or 0) * mainTexScale
    if isRotated then drawW, drawH = drawH, drawW end
    return drawW > totalWidth or drawH > totalHeight
end

local function install()
    if installed then return end
    installed = true

    local TetrisItemData = require("InventoryTetris/Data/TetrisItemData")
    local OPT = require("InventoryTetris/Settings")
    local DragAndDrop = require("InventoryTetris/System/DragAndDrop")
    local ItemGridUI = require("InventoryTetris/UI/Grid/ItemGridUI")
    local DragItemRenderer = nil
    pcall(function() DragItemRenderer = require("InventoryTetris/UI/TetrisDragItemRenderer") end)

    say("installing", "TARGET_FULL_TYPE=" .. tostring(TARGET_FULL_TYPE), "TARGET_DISPLAY_CONTAINS=" .. tostring(TARGET_DISPLAY_CONTAINS))

    if TRACE_DRAG_RENDERER and DragItemRenderer and DragItemRenderer.render and not DragItemRenderer.DragRenderSizeDebugWrapped_render then
        local oldRender = DragItemRenderer.render
        function DragItemRenderer:render(...)
            local item = DragAndDrop.getDraggedItem and DragAndDrop.getDraggedItem() or nil
            if isTargetItem(item) then
                local isRotated = DragAndDrop.isDraggedItemRotated and DragAndDrop.isDraggedItemRotated() or false
                local force1x1 = false
                if self.equipmentUiPanel and self.equipmentUiPanel.isMouseOver then
                    force1x1 = safe(function() return self.equipmentUiPanel:isMouseOver() end, false)
                end

                local key = "drag:" .. itemId(item)
                if shouldLog(key) then
                    local w, h = safe(function() return TetrisItemData.getItemSize(item, isRotated) end, 1, 1)
                    if type(w) ~= "number" then w, h = 1, 1 end
                    say("drag render", itemText(item), sizeText(TetrisItemData, item, isRotated), textureText(item),
                        "equipmentMouseOver=" .. tostring(force1x1),
                        "mouse=" .. tostring(self:getMouseX()) .. "," .. tostring(self:getMouseY()),
                        renderFormulaText(OPT, item, w, h, isRotated))
                end
            end
            return oldRender(self, ...)
        end
        DragItemRenderer.DragRenderSizeDebugWrapped_render = true
    end

    if TRACE_GRID_RENDERER and ItemGridUI and ItemGridUI._bulkRenderGridStacks and not ItemGridUI.DragRenderSizeDebugWrapped_bulkRender then
        local oldBulk = ItemGridUI._bulkRenderGridStacks
        function ItemGridUI._bulkRenderGridStacks(drawingContext, renderInstructions, instructionCount, playerObj, itemBgTex, ...)
            if renderInstructions and instructionCount then
                for i = 1, instructionCount do
                    local instruction = renderInstructions[i]
                    local stack = instruction and instruction[1]
                    local item = instruction and instruction[2]
                    if isTargetItem(item) then
                        local w = instruction[5]
                        local h = instruction[6]
                        local isRotated = instruction[8]
                        local hidden = instruction[9]
                        local doBorder = instruction[10]
                        local key = "grid:" .. itemId(item) .. ":" .. tostring(w) .. "x" .. tostring(h) .. ":" .. tostring(isRotated)
                        local suspicious = isSuspiciousRender(OPT, item, w, h, isRotated)
                        if (not TRACE_ONLY_SUSPICIOUS_GRID_RENDERS or suspicious) and shouldLog(key) then
                            local actualW, actualH = safe(function() return TetrisItemData.getItemSize(item, isRotated) end, nil)
                            say("grid render", itemText(item),
                                "instructionSize=" .. tostring(w) .. "x" .. tostring(h),
                                "actualSize=" .. tostring(actualW) .. "x" .. tostring(actualH),
                                "stackType=" .. tostring(stack and stack.itemType),
                                "hidden=" .. tostring(hidden),
                                "border=" .. tostring(doBorder),
                                "suspicious=" .. tostring(suspicious),
                                sizeText(TetrisItemData, item, isRotated),
                                textureText(item),
                                renderFormulaText(OPT, item, w, h, isRotated))
                        end
                    end
                end
            end
            return oldBulk(drawingContext, renderInstructions, instructionCount, playerObj, itemBgTex, ...)
        end
        ItemGridUI.DragRenderSizeDebugWrapped_bulkRender = true
    end

    say("installed")
end

Events.OnGameStart.Add(install)
