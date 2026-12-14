--[[
* ItemLog - Incoming text handling
]]--

local data = require('data');

local M = {};

function M.HandleIncomingText(e, settings)
    if e.injected then return; end

    local baseMode = e.mode % 256;
    local log = settings.log;

    -- Mode 121: "You find a [item] on the [enemy]." (item added to the treasure pool)
    if baseMode == 121 then
        if log.blockMode121 then
            local msg = e.message:strip_colors():strip_translate(true);
            if msg:contains('You find a') then
                e.blocked = true;
            end
        end
        return;
    end

    -- Modes 127/131: "[Name] obtain(s) a [item]." / "[Name] obtain(s) [amount] gil."
    if baseMode ~= 127 and baseMode ~= 131 then return; end

    local msg = e.message:strip_colors():strip_translate(true):gsub('^%s*(.-)%s*$', '%1');
    local name, rawItem = msg:match('^(.-) obtains? (.-)[%.!]?$');
    if not name or not rawItem then return; end

    local party = AshitaCore:GetMemoryManager():GetParty();
    if not party then return; end
    local isSelf = (name == 'You' or name == party:GetMemberName(0));

    local item = rawItem:gsub('^an? ', '');
    local isGil = item:lower():match('^[%d,]+ gil$') ~= nil;

    -- Add to the drop history
    local show = isSelf or log.showOtherDrops;
    if isGil then show = show and log.showGil; end
    if show and settings.window.showDrops then
        local entry = data.FormatTitleCase(item);
        if not isSelf then
            entry = string.format('%s - %s', entry, name);
        end
        data.AddDrop(entry, log.maxDrops);
    end

    -- Hide the original message from the game's log window
    if (isGil and log.blockGil) or (not isGil and log.blockMode127) then
        e.blocked = true;
    end
end

return M;
