--[[
* ChatLog - Incoming text handling
]]--

local config = require('config');
local data   = require('data');
local atData = require('at_data');
local kiData = require('ki_data');

local M = {};

local itemCache = {};
local kiCache = {};

-- Resolves an item id to its display name (cached)
local function GetItemName(id)
    local name = itemCache[id];
    if not name then
        local item = AshitaCore:GetResourceManager():GetItemById(id);
        if item then
            name = item.Name[1];
            if (not name or name == '' or name == '.') then
                name = item.LogNameSingular[1];
            end
            if (not name or name == '' or name == '.') then
                name = 'Item #' .. id;
            end
            itemCache[id] = name;
        end
    end
    return name;
end

-- Resolves a key item id to its display name (cached)
local function GetKeyItemName(id)
    local name = kiCache[id];
    if not name then
        name = AshitaCore:GetResourceManager():GetString('keyitems', id);
        if (not name or name == '') then
            name = kiData[id];
        end
        if name then
            kiCache[id] = name;
        end
    end
    return name;
end

-- Converts the game's raw chat text into plain text for display
local function CleanMessage(message)
    -- FFXI FD tokens (FD [type] [data] FD): 0x02 = auto-translate, 0x07/09/0A = item, 0x13/15/16 = key item
    local clean = message:gsub('\xFD(.)(.-)\xFD', function(t, d)
        local tokenType = string.byte(t);
        if tokenType == 0x02 then
            if #d >= 3 then
                local b1, b2, b3 = string.byte(d, 1, 3);
                local phrase = (atData[b2] and atData[b2][b3]);
                if phrase then
                    return ' {' .. phrase .. '} ';
                end
                return string.format(' {?%02X%02X%02X} ', b1, b2, b3);
            end
        elseif tokenType == 0x07 or tokenType == 0x09 or tokenType == 0x0A then
            local id = 0;
            if #d >= 5 then -- Full link
                local b1, b2, b3, b4 = string.byte(d, 2, 5);
                id = bit.bor(bit.lshift(b1, 24), bit.lshift(b2, 16), bit.lshift(b3, 8), b4);
            elseif #d >= 3 then -- Auto-translate item
                local b2, b3 = string.byte(d, 2, 3);
                if tokenType == 0x09 then b2 = 0; end
                if tokenType == 0x0A then b3 = 0; end
                id = (b2 * 256) + b3;
            end
            local name = (id > 0) and GetItemName(id);
            if name then
                return ' [' .. name .. '] ';
            end
        elseif tokenType == 0x13 or tokenType == 0x15 or tokenType == 0x16 then
            if #d >= 3 then
                local b2, b3 = string.byte(d, 2, 3);
                if tokenType == 0x15 then b2 = 0; end
                if tokenType == 0x16 then b3 = 0; end
                local name = GetKeyItemName((b2 * 256) + b3);
                if name then
                    return ' [' .. name .. '] ';
                end
            end
        end
        -- Other FD tokens or failed lookups are dropped
        return '';
    end);

    -- Older EF 27/28 auto-translate markers
    clean = clean:gsub('\xEF\x27(....)\xEF\x28', function(c)
        local b1, b2, b3, b4 = string.byte(c, 1, 4);
        local id = bit.bor(bit.lshift(b1, 24), bit.lshift(b2, 16), bit.lshift(b3, 8), b4);
        local phrase = AshitaCore:GetResourceManager():GetString('autotran', id);
        return ' {' .. (phrase or '???') .. '} ';
    end);

    clean = clean:gsub('\x1F[\x01-\xFF]', '');   -- Item link formatting
    clean = clean:gsub('\x1F', '');
    clean = clean:gsub('\x1E[\x01-\xFF]', '');   -- Color tags
    clean = clean:gsub('\xEF[\x01-\xFF]', '');   -- Special glyphs/control codes
    clean = clean:gsub('\x07', ' ');             -- Line break markers
    clean = clean:gsub('\x81[\x01-\xFF]', '');   -- Shift-JIS punctuation
    clean = clean:gsub('\x87[\x01-\xFF]', '');   -- Custom glyphs (e.g. 87 B2)
    clean = clean:gsub('\x7F[\x01-\xFF]', '');   -- ASCII block/terminator
    clean = clean:gsub('\x7F', '');
    clean = clean:gsub('[%z\r\n]+', ' ');        -- Strip NULs & stray newlines so no blank rows appear
    clean = clean:gsub('[ \t]+', ' ');           -- Collapse duplicate spaces (e.g. around auto-translates)
    clean = clean:gsub('^%s+', ''):gsub('%s+$', '');
    return clean;
end

function M.HandleIncomingText(e, settings)
    -- Ignore our own output; printing from here raises text_in again and would loop forever
    if e.injected then return; end
    if string.find(e.message, '%[ChatLog Debug%]') then return; end

    if config.debugMode then
        local hexMsg = e.message:gsub('[^%z\32-\126]', function(c)
            return string.format('<%02X>', string.byte(c));
        end);
        print(string.format('[ChatLog Debug] Mode: %d | Msg: %s', e.mode, hexMsg));
    end

    -- Basic FFXI channels are e.mode % 256; some modes have high bits set
    local baseMode = e.mode % 256;
    local chatSettings = settings.chat;

    if chatSettings.enabledModes[baseMode] then
        local msg = CleanMessage(e.message);
        if #msg > 0 then
            if chatSettings.showTimestamps then
                msg = string.format('[%s] %s', os.date('%H:%M:%S'), msg);
            end
            data.AddMessage(baseMode, msg, chatSettings.customColors[baseMode], chatSettings.maxMessages);
        end
    end

    -- Channel blocking (hides the message from the game's log window)
    if chatSettings.blockedModes and chatSettings.blockedModes[baseMode] then
        e.blocked = true;
    end

    -- Activity blocking and metric extraction
    if baseMode == 127 and chatSettings.blockRoE then
        e.blocked = true;
    elseif baseMode == 131 or baseMode == 121 then
        local msg = e.message:strip_colors():strip_translate(true):lower();
        local p = chatSettings.blockPatterns;

        -- Metrics
        local exp = msg:match('(%d+) experience points') or msg:match('(%d+) limit points');
        if exp then data.AddExp(tonumber(exp)); end

        local cp = msg:match('(%d+) capacity points?');
        if cp then data.AddCp(tonumber(cp)); end

        -- Blocking
        if p.exp and msg:contains('gains') and msg:contains('experience points') then e.blocked = true; end
        if p.lp and msg:contains('gains') and msg:contains('limit points') then e.blocked = true; end
        if p.cp and msg:contains('gains') and msg:contains('capacity point') then e.blocked = true; end
        if p.gil and msg:match('obtains? [%d,]+ gil') then e.blocked = true; end
        if p.merit and msg:contains('earns a merit point') then e.blocked = true; end
        if p.jp and msg:contains('earns a job point') then e.blocked = true; end
        if p.chains and msg:contains('chain #') then e.blocked = true; end
        if p.sparks and msg:contains('sparks of eminence') then e.blocked = true; end
    end
end

return M;
