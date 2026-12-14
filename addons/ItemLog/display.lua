--[[
* ItemLog - Main window
]]--

local config = require('config');
local data   = require('data');
local logui  = require('logui');

local M = {};

local win = nil;
local wrappedCache = {
    version = -1,
    fontKey = '',
    wrapWidth = -1,
    lines = {}
};

function M.Initialize(settings)
    data.UpdateStatus(settings);
    if win then
        win:Destroy();
        win = nil;
    end
    win = logui.CreateWindow('ItemLog', 'ItemLog', {
        minWidth = 200,
        minHeight = 100,
        maxWidth = 1000,
        maxHeight = 1000,
        defaultScrollBottom = false
    });
    wrappedCache.version = -1;
end

function M.Cleanup()
    require('settings_ui').Cleanup();
    if win then
        win:Destroy();
        win = nil;
    end
    wrappedCache.version = -1;
    wrappedCache.lines = {};
end

function M.ResetLayout()
    wrappedCache.version = -1;
end

function M.HandleMouse(e, settings)
    if require('settings_ui').HandleMouse(e) then
        return;
    end
    if win then
        win:HandleMouse(e, settings, config.RequestSave);
    end
end

function M.HandleKey(e)
    if require('settings_ui').HandleKey(e) then
        return;
    end
    if win then
        win:HandleKey(e);
    end
end

-- Formats a number with thousands separators (1234567 -> 1,234,567)
local function FormatNumber(n)
    local s = tostring(math.floor(n or 0));
    local out = s:reverse():gsub('(%d%d%d)', '%1,'):reverse();
    return (out:gsub('^,', ''));
end

local function GetInventoryColor(winSettings, count, max)
    if not winSettings.showInvThresholds or max <= 0 then
        return winSettings.systemTextColor;
    end
    local pct = (count / max) * 100;
    if pct >= winSettings.invRedThreshold then return { 1.0, 0.1, 0.1, 1.0 }; end
    if pct >= winSettings.invYellowThreshold then return { 1.0, 1.0, 0.1, 1.0 }; end
    return { 0.1, 1.0, 0.1, 1.0 };
end

local function BuildContextMenuSpec(settings)
    local ws = settings.window;
    local refresh = function() data.UpdateStatus(settings); end;

    local function toggleItem(label, key, cb)
        return {
            type = 'checkbox',
            label = label,
            checked = ws[key] == true,
            onToggle = function(v)
                ws[key] = v;
                if cb then cb(v); end
                config.RequestSave();
            end
        };
    end

    return {
        actions = {
            { label = 'Settings...', onClick = function() require('settings_ui').Open(); end },
            { label = 'Clear Drops', onClick = function() data.Clear(); end }
        },
        columns = {
            {
                header = 'Display',
                items = {
                    toggleItem('Show Title Bar', 'showTitleBar'),
                    toggleItem('Show Inventory', 'showInventory', refresh),
                    toggleItem('Show Current Gil', 'showCurrentGil', refresh),
                    toggleItem('Show Treasure Pool', 'showPool', refresh),
                    toggleItem('Show Drops', 'showDrops')
                }
            }
        }
    };
end

function M.DrawWindow(settings)
    if not win then
        M.Initialize(settings);
    end

    local winSettings = settings.window;

    if win:BeginFrame(settings) then
        local style = win:GetStyle();
        local lineH = win:GetLineHeight();
        local padX  = 8;
        local curY  = winSettings.y + win:GetTitleHeight() + 4;
        local bottomY = winSettings.y + winSettings.height - 6;
        local sysCol = winSettings.systemTextColor;

        -- 1. Conditional Status Bar (Inventory / Current Gil)
        if winSettings.showInventory or winSettings.showCurrentGil then
            local curX = winSettings.x + padX;
            if winSettings.showInventory then
                curX = curX + win:AddSegment(curX, curY, 'Inv: ', sysCol);
                local ic = GetInventoryColor(winSettings, data.invCount, data.invMax);
                curX = curX + win:AddSegment(curX, curY, string.format('%d/%d', data.invCount, data.invMax), ic);
            end
            if winSettings.showCurrentGil then
                if winSettings.showInventory then
                    curX = curX + win:AddSegment(curX, curY, ' | ', sysCol);
                end
                win:AddSegment(curX, curY, 'Gil: ' .. FormatNumber(data.gil), sysCol);
            end
            curY = curY + lineH + 2;
            win:AddSeparator(curY);
            curY = curY + 4;
        end

        -- 2. Conditional Treasure Pool (only appears when items are in pool)
        local poolItems = data.GetPoolItems();
        if winSettings.showPool and #poolItems > 0 and (curY + lineH * 2) < bottomY then
            win:AddSegment(winSettings.x + padX, curY, 'Treasure Pool', sysCol);
            curY = curY + lineH + 2;
            win:AddSeparator(curY);
            curY = curY + 4;

            local boxX = winSettings.x + 6;
            local boxW = math.max(20, winSettings.width - 12);
            local maxPoolH = math.max(lineH + 8, bottomY - curY);
            local desiredH = (#poolItems * lineH) + 8;
            local boxH = math.min(desiredH, maxPoolH);

            win:AddBox(boxX, curY, boxW, boxH, winSettings.innerBgColor);

            local maxTextW = math.max(20, boxW - 12);
            local visiblePoolRows = math.max(1, math.floor((boxH - 8) / lineH));
            for i = 1, math.min(#poolItems, visiblePoolRows) do
                local item = poolItems[i];
                local bidder = (item.bidder ~= '') and item.bidder or '(None)';
                local lineText = string.format('%s | %s - %d', item.name, bidder, item.bid);
                lineText = logui.TruncateText(lineText, maxTextW, style.family, style.size, style.bold, style.italic);
                win:AddSegment(boxX + 6, curY + 4 + ((i - 1) * lineH), lineText, sysCol);
            end

            curY = curY + boxH + 6;
        end

        -- 3. Conditional Drops Section (scrollable & word-wrapped)
        local drops = data.GetDrops();
        if winSettings.showDrops and #drops > 0 and (curY + lineH * 2) < bottomY then
            win:AddSegment(winSettings.x + padX, curY, 'Drops', sysCol);
            curY = curY + lineH + 2;
            win:AddSeparator(curY);
            curY = curY + 4;

            local innerX = winSettings.x + 6;
            local innerW = math.max(20, winSettings.width - 12);
            local innerH = math.max(lineH + 8, bottomY - curY);
            win:SetInnerRect(innerX, curY, innerW, innerH, true);

            local wrapWidth = math.max(40, innerW - 24);
            local fontKey = string.format('%s|%d|%d|%d', style.family, style.size, style.bold and 1 or 0, style.italic and 1 or 0);
            if wrappedCache.version ~= data.version or wrappedCache.fontKey ~= fontKey or math.abs(wrappedCache.wrapWidth - wrapWidth) >= 4 then
                local lines = {};
                for _, text in ipairs(drops) do
                    local wrapped = logui.WrapText(text or '', wrapWidth, style.family, style.size, style.bold, style.italic);
                    for _, lineStr in ipairs(wrapped) do
                        table.insert(lines, { text = lineStr, color = sysCol });
                    end
                end
                wrappedCache.version = data.version;
                wrappedCache.fontKey = fontKey;
                wrappedCache.wrapWidth = wrapWidth;
                wrappedCache.lines = lines;
            end

            if data.cleared then
                win:ResetScroll();
                data.cleared = false;
            end

            win:RenderBodyLines(wrappedCache.lines, 8);
        else
            win:SetInnerRect(0, 0, 0, 0, false);
            win:RenderBodyLines({}, 8);
        end

        win:EndFrame();
    end

    -- Native On-Top Right-Click Context Menu
    if win.contextMenu:IsOpen() then
        win:DrawContextMenu(settings, BuildContextMenuSpec(settings));
    end

    -- Native On-Top Settings Window
    require('settings_ui').Draw(settings);
end

return M;
