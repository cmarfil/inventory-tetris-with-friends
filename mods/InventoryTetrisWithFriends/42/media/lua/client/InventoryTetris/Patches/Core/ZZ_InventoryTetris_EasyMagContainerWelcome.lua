require("ISUI/ISModalDialog")

local Welcome = {}

-- Set this to true while testing if you want the popup to show again even
-- after the normal one-time marker has already been written.
Welcome.TEST_SHOW_EVERY_LOAD = false

Welcome.FILE_NAME = "InventoryTetris_EasyMagContainerWelcomeSeen.txt"
Welcome.MESSAGE = table.concat({
    "Royadin here with Inventory Tetris!",
    "",
    "Awesome new feature in the mod options called \"Enable Easy Mag Container\".",
    "Read the tooltip there for how to mark a container for mag and ammo priority.",
    "",
    "No more dragging ammo around your inventory!",
    "",
    "Hope you enjoy! -Royadin",
}, "\n")

local function safeCall(fn, fallback)
    local ok, result = pcall(fn)
    if ok then
        return result
    end
    return fallback
end

local function hasSeenWelcome()
    if Welcome.TEST_SHOW_EVERY_LOAD then
        return false
    end

    if getFileReader then
        local reader = safeCall(function()
            return getFileReader(Welcome.FILE_NAME, false)
        end, nil)

        if reader then
            local line = safeCall(function()
                return reader:readLine()
            end, nil)
            safeCall(function() reader:close() end, nil)
            if line == "seen" then
                return true
            end
        end
    end

    return false
end

local function markWelcomeSeen()
    if Welcome.TEST_SHOW_EVERY_LOAD then
        return true
    end

    if getFileWriter then
        local writer = safeCall(function()
            return getFileWriter(Welcome.FILE_NAME, true, false)
        end, nil)

        if writer then
            safeCall(function() writer:write("seen\n") end, nil)
            safeCall(function() writer:close() end, nil)
            return true
        end
    end

    return false
end

local function showWelcomeOnce()
    if Welcome._shownThisSession and not Welcome.TEST_SHOW_EVERY_LOAD then
        return
    end
    Welcome._shownThisSession = true

    if hasSeenWelcome() then
        return
    end

    markWelcomeSeen()

    local width = 760
    local height = 300
    local x = (getCore():getScreenWidth() - width) / 2
    local y = (getCore():getScreenHeight() - height) / 2

    local modal = ISModalDialog:new(x, y, width, height, Welcome.MESSAGE, false, nil, nil, 0)
    modal:initialise()
    modal:addToUIManager()

    if modal.setAlwaysOnTop then
        modal:setAlwaysOnTop(true)
    end

    if modal.setCapture then
        modal:setCapture(true)
    end
end

Events.OnGameStart.Add(showWelcomeOnce)

return Welcome
