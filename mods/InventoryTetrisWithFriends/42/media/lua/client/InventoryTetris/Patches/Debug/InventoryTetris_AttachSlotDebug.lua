-- Inventory Tetris / Hotbar attach-slot debug overlay
-- Default: OFF. Set DEBUG_ATTACH_SLOTS = true, restart the game, reproduce the issue, then send console.txt.

local DEBUG_ATTACH_SLOTS = false

-- Hard-disabled means this file installs no hooks, registers no events,
-- and requires no hotbar/timed-action files unless DEBUG_ATTACH_SLOTS is true.
if not DEBUG_ATTACH_SLOTS then
    return
end

-- Optional filters. Leave nil to trace all attach-capable items.
local TARGET_FULL_TYPE = nil        -- Example: "Base.Shotgun"
local TARGET_ATTACHMENT_TYPE = nil  -- Example: "Rifle", "BigBlade", "Holster", "Hammer"

local TRACE_CONTEXT_MENU = true
local TRACE_HOTBAR_ATTACH = true
local TRACE_HOTBAR_CAN_ATTACH = true
local TRACE_HOTBAR_RELOAD = true
local TRACE_HOTBAR_REFRESH = false  -- noisy; enable if Back/Belt slots disappear from the hotbar
local TRACE_QUEUE = true
local TRACE_TIMED_ACTIONS = true
local TRACE_TRANSFERS = true
local TRACE_DELAYED_CHECKS = true

pcall(require, "ISUI/ISInventoryPaneContextMenu")
pcall(require, "TimedActions/ISTimedActionQueue")
pcall(require, "TimedActions/ISInventoryTransferAction")
pcall(require, "TimedActions/ISAttachItemHotbar")
pcall(require, "TimedActions/ISDetachItemHotbar")
pcall(require, "Hotbar/ISHotbar")

local PREFIX = "[INVENTORY_TETRISP] [AttachSlotDebug]"
local installed = false

local function say(...)
    local msg = PREFIX
    for i = 1, select("#", ...) do
        msg = msg .. " " .. tostring(select(i, ...))
    end
    print(msg)
end

local function safe(fn, fallback)
    local ok, result = pcall(fn)
    if ok then
        return result
    end
    return fallback
end

local function method0(obj, name, fallback)
    if not obj then return fallback end
    local fn = obj[name]
    if not fn then return fallback end
    return safe(function() return fn(obj) end, fallback)
end

local function boolString(value)
    if value == nil then return "nil" end
    return tostring(value)
end

local function containerText(container)
    if not container then
        return "container=nil"
    end

    local typ = method0(container, "getType", "?")
    local parent = method0(container, "getParent", nil)
    local parentText = parent and tostring(parent) or "nil"

    local containingItem = method0(container, "getContainingItem", nil)
    if containingItem then
        local itemType = method0(containingItem, "getFullType", "?")
        local itemName = method0(containingItem, "getDisplayName", method0(containingItem, "getName", "?"))
        return "container=" .. tostring(typ) .. " containing=" .. tostring(itemType) .. "/" .. tostring(itemName)
    end

    return "container=" .. tostring(typ) .. " parent=" .. parentText
end

local function itemText(item)
    if not item then
        return "item=nil"
    end

    local fType = method0(item, "getFullType", tostring(item))
    local display = method0(item, "getDisplayName", method0(item, "getName", "?"))
    local attType = method0(item, "getAttachmentType", nil)
    local attachedSlot = method0(item, "getAttachedSlot", nil)
    local attachedSlotType = method0(item, "getAttachedSlotType", nil)
    local attachedModel = method0(item, "getAttachedToModel", nil)
    local bodyLoc = method0(item, "getBodyLocation", nil)
    local category = method0(item, "getCategory", nil)
    local equipped = method0(item, "isEquipped", nil)
    local broken = method0(item, "isBroken", nil)
    local favorite = method0(item, "isFavorite", nil)
    local container = method0(item, "getContainer", nil)

    return "item=" .. tostring(fType)
        .. " display=" .. tostring(display)
        .. " cat=" .. tostring(category)
        .. " bodyLoc=" .. tostring(bodyLoc)
        .. " attachmentType=" .. tostring(attType)
        .. " attachedSlot=" .. tostring(attachedSlot)
        .. " attachedSlotType=" .. tostring(attachedSlotType)
        .. " attachedToModel=" .. tostring(attachedModel)
        .. " equipped=" .. boolString(equipped)
        .. " broken=" .. boolString(broken)
        .. " favorite=" .. boolString(favorite)
        .. " " .. containerText(container)
end

local function slotDefText(slotDef)
    if not slotDef then
        return "slotDef=nil"
    end

    local attachments = ""
    if slotDef.attachments then
        local first = true
        for k, v in pairs(slotDef.attachments) do
            if not first then attachments = attachments .. "," end
            attachments = attachments .. tostring(k) .. "=" .. tostring(v)
            first = false
        end
    end

    return "slotDef.name=" .. tostring(slotDef.name)
        .. " type=" .. tostring(slotDef.type)
        .. " animset=" .. tostring(slotDef.animset)
        .. " attachments={" .. attachments .. "}"
end

local function slotEntryText(slotIndex, slotEntry)
    if not slotEntry then
        return "slot[" .. tostring(slotIndex) .. "]=nil"
    end

    return "slot[" .. tostring(slotIndex) .. "]"
        .. " name=" .. tostring(slotEntry.name)
        .. " slotType=" .. tostring(slotEntry.slotType)
        .. " " .. slotDefText(slotEntry.def)
end

local function isItemTarget(item)
    if not item then return false end

    local fType = method0(item, "getFullType", nil)
    if TARGET_FULL_TYPE and fType ~= TARGET_FULL_TYPE then
        return false
    end

    local attType = method0(item, "getAttachmentType", nil)
    if TARGET_ATTACHMENT_TYPE and attType ~= TARGET_ATTACHMENT_TYPE then
        return false
    end

    if TARGET_FULL_TYPE or TARGET_ATTACHMENT_TYPE then
        return true
    end

    if attType and attType ~= "" then return true end

    local attachedSlot = method0(item, "getAttachedSlot", -1)
    if attachedSlot and attachedSlot > -1 then return true end

    local isWeapon = safe(function() return item:IsWeapon() end, false)
    if isWeapon then return true end

    return false
end

local function actionItem(action)
    if not action then return nil end
    return action.item or action.itemToAttach or action.itemToDetach or action.clothing or nil
end

local function actionType(action)
    if not action then return "nil" end
    return tostring(action.Type or action.type or action.class or action)
end

local function isActionTarget(action)
    if not action then return false end
    local item = actionItem(action)
    if isItemTarget(item) then return true end

    local t = actionType(action)
    return string.find(t, "Hotbar") ~= nil
        or string.find(t, "Attach") ~= nil
        or string.find(t, "Detach") ~= nil
        or string.find(t, "Equip") ~= nil
        or string.find(t, "Wear") ~= nil
end

local function actionText(action)
    if not action then return "action=nil" end
    local item = actionItem(action)
    local src = action.srcContainer or action.sourceContainer or nil
    local dest = action.destContainer or action.destinationContainer or nil
    return "action=" .. actionType(action)
        .. " maxTime=" .. tostring(action.maxTime)
        .. " stopOnWalk=" .. tostring(action.stopOnWalk)
        .. " stopOnRun=" .. tostring(action.stopOnRun)
        .. " enforceTetrisRules=" .. tostring(action.enforceTetrisRules)
        .. " slot=" .. tostring(action.slot)
        .. " slotIndex=" .. tostring(action.slotIndex)
        .. " slotDef={" .. slotDefText(action.slotDef) .. "}"
        .. " " .. itemText(item)
        .. " src={" .. containerText(src) .. "}"
        .. " dest={" .. containerText(dest) .. "}"
end

local function dumpAttachedItems(hotbar, label, slot, slotIndex, item)
    if not hotbar then return end

    say(label, "hotbar=" .. tostring(hotbar), "slot=" .. tostring(slot), "slotIndex=" .. tostring(slotIndex), itemText(item))

    if hotbar.attachedItems then
        local exact = slotIndex and hotbar.attachedItems[slotIndex] or nil
        if slotIndex then
            say(label, "hotbar.attachedItems[" .. tostring(slotIndex) .. "]", itemText(exact))
        end

        for idx, attached in pairs(hotbar.attachedItems) do
            say(label, "hotbar.attachedItems scan[" .. tostring(idx) .. "]", itemText(attached))
        end
    else
        say(label, "hotbar.attachedItems=nil")
    end

    local chr = hotbar.chr or hotbar.character
    if chr and slot and chr.getAttachedItem then
        local chrItem = safe(function() return chr:getAttachedItem(slot) end, nil)
        say(label, "chr:getAttachedItem(" .. tostring(slot) .. ")", itemText(chrItem))
    end
end

local function dumpAvailableSlots(hotbar, label, item)
    if not hotbar or not hotbar.availableSlot then
        say(label, "availableSlot=nil")
        return
    end

    for idx, slotEntry in pairs(hotbar.availableSlot) do
        local canAttach = nil
        if hotbar.canBeAttached then
            canAttach = safe(function() return hotbar:canBeAttached(slotEntry, item) end, "ERR")
        end

        local replacement = nil
        local attType = method0(item, "getAttachmentType", nil)
        if slotEntry and slotEntry.def and slotEntry.def.name == "Back" and hotbar.replacements and attType then
            replacement = hotbar.replacements[attType]
        end

        say(label, slotEntryText(idx, slotEntry), "canBeAttached=" .. tostring(canAttach), "replacement=" .. tostring(replacement))
    end
end

local function delayedHotbarCheck(hotbar, label, slot, slotIndex, item, frames)
    if not TRACE_DELAYED_CHECKS or not Events or not Events.OnTick then return end
    local left = frames
    local fn
    fn = function()
        left = left - 1
        if left > 0 then return end
        Events.OnTick.Remove(fn)
        dumpAttachedItems(hotbar, label .. "/+" .. tostring(frames) .. "ticks", slot, slotIndex, item)
    end
    Events.OnTick.Add(fn)
end

local function getActualItems(items)
    if ISInventoryPane and ISInventoryPane.getActualItems then
        return safe(function() return ISInventoryPane.getActualItems(items) end, {}) or {}
    end
    return items or {}
end

local function dumpContextOptions(context)
    if not context or not context.options then
        say("context options unavailable")
        return
    end

    local i = 0
    for _, option in pairs(context.options) do
        i = i + 1
        if option then
            local name = option.name or option.text or option.label or option.title
            say("context option[" .. tostring(i) .. "]", "name=" .. tostring(name), "notAvailable=" .. tostring(option.notAvailable))
            if option.subOption and option.subOption.options then
                local j = 0
                for _, sub in pairs(option.subOption.options) do
                    j = j + 1
                    local subName = sub and (sub.name or sub.text or sub.label or sub.title) or nil
                    say("context subOption[" .. tostring(i) .. ":" .. tostring(j) .. "]", "name=" .. tostring(subName), "notAvailable=" .. tostring(sub and sub.notAvailable))
                end
            end
        end
    end
end

local function onFillInventoryContextMenu(playerNum, context, items)
    if not TRACE_CONTEXT_MENU then return end

    local actualItems = getActualItems(items)
    local foundTarget = false
    for _, item in ipairs(actualItems) do
        if isItemTarget(item) then
            foundTarget = true
            say("context item", "player=" .. tostring(playerNum), itemText(item))
        end
    end

    if foundTarget then
        local hotbar = getPlayerHotbar and getPlayerHotbar(playerNum) or nil
        if hotbar then
            for _, item in ipairs(actualItems) do
                if isItemTarget(item) then
                    dumpAvailableSlots(hotbar, "context available slots", item)
                end
            end
        else
            say("context", "getPlayerHotbar returned nil")
        end
        dumpContextOptions(context)
    end
end

local function wrapContextFunction(name)
    if not ISInventoryPaneContextMenu then return end
    local old = ISInventoryPaneContextMenu[name]
    if type(old) ~= "function" then return end
    if ISInventoryPaneContextMenu["AttachDebugWrapped_" .. name] then return end

    ISInventoryPaneContextMenu[name] = function(...)
        local shouldLog = false
        for i = 1, select("#", ...) do
            local arg = select(i, ...)
            if isItemTarget(arg) then shouldLog = true end
            if type(arg) == "table" then
                local actual = getActualItems(arg)
                for _, item in ipairs(actual) do
                    if isItemTarget(item) then shouldLog = true end
                end
            end
        end

        if shouldLog or name == "transferIfNeeded" then
            say("CALL ISInventoryPaneContextMenu." .. name)
            for i = 1, math.min(select("#", ...), 6) do
                local arg = select(i, ...)
                if isItemTarget(arg) then
                    say("  arg[" .. tostring(i) .. "]", itemText(arg))
                elseif type(arg) == "table" then
                    local actual = getActualItems(arg)
                    for _, item in ipairs(actual) do
                        if isItemTarget(item) then
                            say("  arg[" .. tostring(i) .. "] tableItem", itemText(item))
                        end
                    end
                else
                    say("  arg[" .. tostring(i) .. "]", tostring(arg))
                end
            end
        end

        return old(...)
    end

    ISInventoryPaneContextMenu["AttachDebugWrapped_" .. name] = true
end

local function wrapHotbar()
    if not ISHotbar then
        say("ISHotbar not found; hotbar debug not installed")
        return
    end

    if TRACE_HOTBAR_CAN_ATTACH and ISHotbar.canBeAttached and not ISHotbar.AttachSlotDebugWrapped_canBeAttached then
        local oldCanBeAttached = ISHotbar.canBeAttached
        function ISHotbar:canBeAttached(slotEntry, item, ...)
            local result = oldCanBeAttached(self, slotEntry, item, ...)
            if isItemTarget(item) then
                say("ISHotbar.canBeAttached", "result=" .. tostring(result), slotEntryText("?", slotEntry), itemText(item))
            end
            return result
        end
        ISHotbar.AttachSlotDebugWrapped_canBeAttached = true
    end

    if TRACE_HOTBAR_ATTACH and ISHotbar.attachItem and not ISHotbar.AttachSlotDebugWrapped_attachItem then
        local oldAttachItem = ISHotbar.attachItem
        function ISHotbar:attachItem(item, slot, slotIndex, slotDef, doAnim)
            if isItemTarget(item) then
                say("ISHotbar.attachItem ENTER", "slot=" .. tostring(slot), "slotIndex=" .. tostring(slotIndex), "doAnim=" .. tostring(doAnim), itemText(item), slotDefText(slotDef))
                dumpAvailableSlots(self, "attachItem before available", item)
                dumpAttachedItems(self, "attachItem before", slot, slotIndex, item)
            end

            local result = oldAttachItem(self, item, slot, slotIndex, slotDef, doAnim)

            if isItemTarget(item) then
                dumpAttachedItems(self, "attachItem after", slot, slotIndex, item)
                delayedHotbarCheck(self, "attachItem after", slot, slotIndex, item, 1)
                delayedHotbarCheck(self, "attachItem after", slot, slotIndex, item, 5)
                delayedHotbarCheck(self, "attachItem after", slot, slotIndex, item, 30)
            end

            return result
        end
        ISHotbar.AttachSlotDebugWrapped_attachItem = true
    end

    if ISHotbar.removeItem and not ISHotbar.AttachSlotDebugWrapped_removeItem then
        local oldRemoveItem = ISHotbar.removeItem
        function ISHotbar:removeItem(item, doAnim)
            if isItemTarget(item) then
                say("ISHotbar.removeItem ENTER", "doAnim=" .. tostring(doAnim), itemText(item))
                dumpAttachedItems(self, "removeItem before", method0(item, "getAttachedToModel", nil), method0(item, "getAttachedSlot", nil), item)
            end

            local result = oldRemoveItem(self, item, doAnim)

            if isItemTarget(item) then
                dumpAttachedItems(self, "removeItem after", method0(item, "getAttachedToModel", nil), method0(item, "getAttachedSlot", nil), item)
            end

            return result
        end
        ISHotbar.AttachSlotDebugWrapped_removeItem = true
    end

    if TRACE_HOTBAR_RELOAD and ISHotbar.reloadIcons and not ISHotbar.AttachSlotDebugWrapped_reloadIcons then
        local oldReloadIcons = ISHotbar.reloadIcons
        function ISHotbar:reloadIcons(...)
            local result = oldReloadIcons(self, ...)
            if self.attachedItems then
                for idx, item in pairs(self.attachedItems) do
                    if isItemTarget(item) then
                        say("ISHotbar.reloadIcons after", "index=" .. tostring(idx), itemText(item))
                    end
                end
            end
            return result
        end
        ISHotbar.AttachSlotDebugWrapped_reloadIcons = true
    end

    if TRACE_HOTBAR_REFRESH and ISHotbar.refresh and not ISHotbar.AttachSlotDebugWrapped_refresh then
        local oldRefresh = ISHotbar.refresh
        function ISHotbar:refresh(...)
            say("ISHotbar.refresh ENTER")
            local result = oldRefresh(self, ...)
            say("ISHotbar.refresh EXIT", "availableSlots=" .. tostring(self.availableSlot and #self.availableSlot or nil))
            if self.availableSlot then
                for idx, slotEntry in pairs(self.availableSlot) do
                    say("refresh slot", slotEntryText(idx, slotEntry))
                end
            end
            return result
        end
        ISHotbar.AttachSlotDebugWrapped_refresh = true
    end
end

local function wrapTimedActionQueue()
    if not TRACE_QUEUE or not ISTimedActionQueue or not ISTimedActionQueue.add then return end
    if ISTimedActionQueue.AttachSlotDebugWrapped_add then return end

    local oldAdd = ISTimedActionQueue.add
    function ISTimedActionQueue.add(action)
        if isActionTarget(action) then
            say("ISTimedActionQueue.add", actionText(action))
        end
        return oldAdd(action)
    end

    ISTimedActionQueue.AttachSlotDebugWrapped_add = true
end

local function wrapActionClass(className)
    if not TRACE_TIMED_ACTIONS then return end

    local cls = _G[className]
    if not cls then return end

    local function wrapMethod(methodName)
        local old = cls[methodName]
        if type(old) ~= "function" then return end
        local flag = "AttachSlotDebugWrapped_" .. methodName
        if cls[flag] then return end

        cls[methodName] = function(self, ...)
            if isActionTarget(self) then
                say(className .. ":" .. methodName .. " ENTER", actionText(self))
            end
            local result = old(self, ...)
            if isActionTarget(self) then
                say(className .. ":" .. methodName .. " EXIT", "result=" .. tostring(result), actionText(self))
            end
            return result
        end

        cls[flag] = true
    end

    wrapMethod("isValid")
    wrapMethod("start")
    wrapMethod("perform")
    wrapMethod("stop")
end

local function wrapTransferAction()
    if not TRACE_TRANSFERS or not ISInventoryTransferAction then return end

    if ISInventoryTransferAction.isValid and not ISInventoryTransferAction.AttachSlotDebugWrapped_isValid then
        local oldIsValid = ISInventoryTransferAction.isValid
        function ISInventoryTransferAction:isValid(...)
            local shouldLog = isItemTarget(self.item)
            if shouldLog then say("ISInventoryTransferAction:isValid ENTER", actionText(self)) end
            local result = oldIsValid(self, ...)
            if shouldLog then say("ISInventoryTransferAction:isValid EXIT", "result=" .. tostring(result), actionText(self)) end
            return result
        end
        ISInventoryTransferAction.AttachSlotDebugWrapped_isValid = true
    end

    if ISInventoryTransferAction.transferItem and not ISInventoryTransferAction.AttachSlotDebugWrapped_transferItem then
        local oldTransferItem = ISInventoryTransferAction.transferItem
        function ISInventoryTransferAction:transferItem(item, ...)
            local target = item or self.item
            if isItemTarget(target) then
                say("ISInventoryTransferAction:transferItem ENTER", actionText(self), itemText(target))
            end
            local result = oldTransferItem(self, item, ...)
            if isItemTarget(target) then
                say("ISInventoryTransferAction:transferItem EXIT", actionText(self), itemText(target))
            end
            return result
        end
        ISInventoryTransferAction.AttachSlotDebugWrapped_transferItem = true
    end
end

local function install()
    if installed then return end
    installed = true

    say("installing", "TARGET_FULL_TYPE=" .. tostring(TARGET_FULL_TYPE), "TARGET_ATTACHMENT_TYPE=" .. tostring(TARGET_ATTACHMENT_TYPE))

    if Events and Events.OnFillInventoryObjectContextMenu then
        Events.OnFillInventoryObjectContextMenu.Add(onFillInventoryContextMenu)
    end

    wrapContextFunction("transferIfNeeded")
    wrapContextFunction("equipWeapon")
    wrapContextFunction("OnPrimaryWeapon")
    wrapContextFunction("OnSecondaryWeapon")
    wrapContextFunction("onWearItems")
    wrapContextFunction("wearItem")
    wrapContextFunction("unequipItem")
    wrapContextFunction("doWearClothingMenu")
    wrapContextFunction("doClothingItemExtraMenu")
    wrapContextFunction("onAttachItem")
    wrapContextFunction("onAttachWeapon")
    wrapContextFunction("doAttachMenu")
    wrapContextFunction("onDetachItem")

    wrapHotbar()
    wrapTimedActionQueue()
    wrapTransferAction()
    wrapActionClass("ISAttachItemHotbar")
    wrapActionClass("ISDetachItemHotbar")
    wrapActionClass("ISEquipWeaponAction")
    wrapActionClass("ISWearClothing")

    say("installed")
end

Events.OnGameStart.Add(install)
