--[[
* ChatLog - Main window
]]--

local config = require('config');
local data   = require('data');
local logui  = require('logui');

local M = {};

-- Shared channel definitions used by the right-click menu, filter dropdown, and settings window
M.CHANNELS = {
    { label = 'Say',              modes = { 9, 1 } },
    { label = 'Party',            modes = { 13, 5 } },
    { label = 'Linkshell',        modes = { 14, 6 } },
    { label = 'Linkshell 2',      modes = { 214, 213 } },
    { label = 'Unity',            modes = { 211, 212 } },
    { label = 'Tell',             modes = { 12, 4 } },
    { label = 'Shout',            modes = { 10 } },
    { label = 'Yell',             modes = { 11, 3 } },
    { label = 'Emotes',           modes = { 15, 7 } },
    { label = 'System',           modes = { 123 } },
    { label = 'Secondary System', modes = { 121 } }
};

local win = nil;
local filterMenu = nil;
local activeFilter = nil; -- nil = All, or a M.CHANNELS entry { label, modes }
local activeFilterModeSet = nil; -- { [mode] = true } for fast O(1) message filtering

local wrappedCache = {
    version = -1,
    fontKey = '',
    wrapWidth = -1,
    filterLabel = '',
    lines = {}
};

local function SetActiveFilter(channel)
    activeFilter = channel;
    if channel then
        activeFilterModeSet = {};
        for _, m in ipairs(channel.modes) do
            activeFilterModeSet[m] = true;
        end
    else
        activeFilterModeSet = nil;
    end
    wrappedCache.version = -1;
    if win then
        win:ResetScroll();
    end
end

function M.Initialize(settings)
    data.UpdateStatus(settings);
    if filterMenu then
        filterMenu:Destroy();
        filterMenu = nil;
    end
    if win then
        win:Destroy();
        win = nil;
    end
    win = logui.CreateWindow('ChatLog', 'ChatLog', {
        minWidth = 200,
        minHeight = 100,
        maxWidth = 1200,
        maxHeight = 1000,
        defaultScrollBottom = true
    });
    filterMenu = logui.CreateContextMenu('ChatLog_filter');
    wrappedCache.version = -1;
end

function M.Cleanup()
    require('settings_ui').Cleanup();
    if filterMenu then
        filterMenu:Destroy();
        filterMenu = nil;
    end
    if win then
        win:Destroy();
        win = nil;
    end
    activeFilter = nil;
    activeFilterModeSet = nil;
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
    if filterMenu and filterMenu:HandleMouse(e) then
        return;
    end
    if win then
        win:HandleMouse(e, settings, config.RequestSave);
        if win.contextMenu:IsOpen() and filterMenu and filterMenu:IsOpen() then
            filterMenu:Close();
        end
    end
end

function M.HandleKey(e)
    if require('settings_ui').HandleKey(e) then
        return;
    end
    if filterMenu and filterMenu:HandleKey(e) then
        return;
    end
    if win then
        win:HandleKey(e);
    end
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

local function DrawStatusRow(rowItems, startX, y, maxX, sysColor, style)
    if #rowItems == 0 then return false; end
    local curX = startX;
    for i, item in ipairs(rowItems) do
        if curX >= maxX - 8 then break; end
        if i > 1 then
            local sepW = logui.MeasureText(' | ', style.family, style.size, style.bold, style.italic);
            if curX + sepW >= maxX - 8 then break; end
            curX = curX + win:AddSegment(curX, y, ' | ', sysColor);
        end
        if item.label and #item.label > 0 then
            local avail = maxX - curX;
            if avail <= 8 then break; end
            local lbl = logui.TruncateText(item.label, avail, style.family, style.size, style.bold, style.italic);
            if #lbl > 0 then
                curX = curX + win:AddSegment(curX, y, lbl, item.labelColor or sysColor);
            end
        end
        if curX < maxX - 8 then
            local avail = maxX - curX;
            local txt = logui.TruncateText(item.text or '', avail, style.family, style.size, style.bold, style.italic);
            if #txt > 0 then
                curX = curX + win:AddSegment(curX, y, txt, item.color or sysColor);
            end
        end
    end
    return true;
end

local function BuildContextMenuSpec(settings)
    local ws = settings.window;
    local enabled = settings.chat.enabledModes;
    local refresh = function() data.UpdateStatus(settings); end;

    local channelItems = {};
    for _, ch in ipairs(M.CHANNELS) do
        table.insert(channelItems, {
            type = 'checkbox',
            label = ch.label,
            checked = enabled[ch.modes[1]] == true,
            onToggle = function(v)
                for _, m in ipairs(ch.modes) do enabled[m] = v; end
                config.RequestSave();
            end
        });
    end

    local function dispItem(label, tbl, key, cb)
        return {
            type = 'checkbox',
            label = label,
            checked = tbl[key] == true,
            onToggle = function(v)
                tbl[key] = v;
                if cb then cb(v); end
                config.RequestSave();
            end
        };
    end

    local displayItems = {
        dispItem('Title Bar', ws, 'showTitleBar'),
        dispItem('Chat Filter', ws, 'showFilter', function(v)
            if not v then
                if filterMenu and filterMenu:IsOpen() then filterMenu:Close(); end
                SetActiveFilter(nil);
            end
        end),
        dispItem('Position', ws, 'showPosition', refresh),
        dispItem('Inventory', ws, 'showInventory', refresh),
        dispItem('EXP', ws, 'showEXP', refresh),
        dispItem('Job Points', ws, 'showJP', refresh),
        dispItem('Merit Points', ws, 'showMerits', refresh),
        dispItem('EXP/m', ws, 'showExpm'),
        dispItem('CP/m', ws, 'showCpm'),
        dispItem('Timestamps', settings.chat, 'showTimestamps')
    };

    return {
        actions = {
            { label = 'Settings...',   onClick = function() require('settings_ui').Open(); end },
            { label = 'Clear Chat',    onClick = function() data.Clear(); end },
            { label = 'Reset Metrics', onClick = function() data.ResetMetrics(); end }
        },
        columns = {
            { header = 'Channels', items = channelItems },
            { header = 'Display',  items = displayItems }
        }
    };
end

local function BuildFilterMenuSpec(settings)
    local colors = settings.chat and settings.chat.customColors or {};
    local actions = {
        {
            label = 'All (Clear Filter)',
            selected = (activeFilter == nil),
            onClick = function() SetActiveFilter(nil); end
        },
        { type = 'separator' }
    };

    for _, ch in ipairs(M.CHANNELS) do
        local isSel = (activeFilter ~= nil and activeFilter.label == ch.label);
        table.insert(actions, {
            label = ch.label,
            selected = isSel,
            color = colors[ch.modes[1]],
            onClick = function() SetActiveFilter(ch); end
        });
    end

    return { actions = actions };
end

function M.DrawWindow(settings)
    if not win then
        M.Initialize(settings);
    end

    local winSettings = settings.window;
    local messages = data.GetMessages();

    if win:BeginFrame(settings) then
        local style = win:GetStyle();
        local lineH = win:GetLineHeight();
        local padX  = 8;
        local curY  = winSettings.y + win:GetTitleHeight() + 4;
        local rightEdge = winSettings.x + winSettings.width - 8;

        -- Conditional Status Bar Rows (only drawn & spaced when enabled)
        local st = data.status;
        local row1 = {};
        local row2 = {};

        if winSettings.showPosition and st.hasPos then
            table.insert(row1, { color = winSettings.systemTextColor, text = st.posText });
        end
        if winSettings.showInventory then
            local ic = GetInventoryColor(winSettings, st.invCount, st.invMax);
            table.insert(row1, { labelColor = winSettings.systemTextColor, label = 'Inv: ', color = ic, text = string.format('%d/%d', st.invCount, st.invMax) });
        end

        if winSettings.showEXP then
            table.insert(row2, { color = winSettings.systemTextColor, text = string.format('EXP: %d/%d', st.expCur, st.expTotal) });
        end
        if winSettings.showJP then
            table.insert(row2, { color = winSettings.systemTextColor, text = string.format('JP: %d', st.jp) });
        end
        if winSettings.showMerits then
            table.insert(row2, { color = winSettings.systemTextColor, text = string.format('Merits: %d', st.merits) });
        end

        local row3 = {};
        local hasRow3 = (winSettings.showExpm or winSettings.showCpm);
        if hasRow3 then
            local now = os.time();
            if winSettings.showExpm then
                local dur = (data.metrics.exp.start > 0) and (now - data.metrics.exp.start) / 60 or 0;
                local rate = (dur > 0) and math.floor(data.metrics.exp.total / dur) or 0;
                table.insert(row3, { color = winSettings.systemTextColor, text = string.format('EXP/m: %d', rate) });
            end
            if winSettings.showCpm then
                local dur = (data.metrics.cp.start > 0) and (now - data.metrics.cp.start) / 60 or 0;
                local rate = (dur > 0) and math.floor(data.metrics.cp.total / dur) or 0;
                table.insert(row3, { color = winSettings.systemTextColor, text = string.format('CP/m: %d', rate) });
            end
        end

        -- Determine where the optional Chat Filter dropdown button attaches:
        -- Top-right of the first visible status row, or its own compact top row if none are enabled.
        local showFilter = (winSettings.showFilter == true);
        local filterRow = 0; -- 1 = row1, 2 = row2, 3 = row3, 4 = standalone top row
        if showFilter then
            if #row1 > 0 then filterRow = 1;
            elseif #row2 > 0 then filterRow = 2;
            elseif hasRow3 then filterRow = 3;
            else filterRow = 4; end
        end

        local filterLabel = activeFilter and ('Filter: ' .. activeFilter.label .. ' v') or 'Filter: All v';
        local maxFilterW = math.max(70, math.floor((winSettings.width - 16) * 0.48));
        if filterRow == 4 then maxFilterW = winSettings.width - 16; end
        local filterText = logui.TruncateText(filterLabel, maxFilterW - 12, style.family, style.size, style.bold, style.italic);
        local filterBtnW = math.min(maxFilterW, logui.MeasureText(filterText, style.family, style.size, style.bold, style.italic) + 12);
        local filterBtnH = math.max(18, lineH);
        local filterBtnX = rightEdge - filterBtnW;

        local function DrawFilterButton(btnY)
            local bgOverride = activeFilter and winSettings.accentColor or nil;
            win:AddButton(filterBtnX, btnY, filterBtnW, filterBtnH, filterText, function()
                if filterMenu:IsOpen() then
                    filterMenu:Close();
                else
                    if win.contextMenu:IsOpen() then win.contextMenu:Close(); end
                    filterMenu:Open(filterBtnX, btnY + filterBtnH + 2);
                end
            end, bgOverride);
        end

        -- Row 1
        if #row1 > 0 then
            local rowMaxX = (filterRow == 1) and (filterBtnX - 6) or rightEdge;
            DrawStatusRow(row1, winSettings.x + padX, curY, rowMaxX, winSettings.systemTextColor, style);
            if filterRow == 1 then DrawFilterButton(curY); end
            curY = curY + math.max(lineH, (filterRow == 1) and filterBtnH or 0) + 2;
            win:AddSeparator(curY);
            curY = curY + 4;
        end

        -- Row 2
        if #row2 > 0 then
            local rowMaxX = (filterRow == 2) and (filterBtnX - 6) or rightEdge;
            DrawStatusRow(row2, winSettings.x + padX, curY, rowMaxX, winSettings.systemTextColor, style);
            if filterRow == 2 then DrawFilterButton(curY); end
            curY = curY + math.max(lineH, (filterRow == 2) and filterBtnH or 0) + 2;
            win:AddSeparator(curY);
            curY = curY + 4;
        end

        -- Row 3
        if hasRow3 then
            local btnSize = math.max(18, lineH);
            local rowMaxX = (filterRow == 3) and (filterBtnX - 6) or rightEdge;
            win:AddButton(winSettings.x + padX, curY, btnSize, btnSize, 'C', function()
                data.ResetMetrics();
            end);
            DrawStatusRow(row3, winSettings.x + padX + btnSize + 6, curY + math.floor((btnSize - lineH) / 2), rowMaxX, winSettings.systemTextColor, style);
            if filterRow == 3 then DrawFilterButton(curY); end
            curY = curY + math.max(btnSize, (filterRow == 3) and filterBtnH or 0) + 2;
            win:AddSeparator(curY);
            curY = curY + 4;
        end

        -- Standalone filter row if no status bar rows are enabled
        if filterRow == 4 then
            DrawFilterButton(curY);
            curY = curY + filterBtnH + 2;
            win:AddSeparator(curY);
            curY = curY + 4;
        end

        -- Scrollable Chat Messages Inner Region
        local innerX = winSettings.x + 6;
        local innerW = math.max(20, winSettings.width - 12);
        local innerH = math.max(20, (winSettings.y + winSettings.height - 6) - curY);
        win:SetInnerRect(innerX, curY, innerW, innerH, true);

        -- Rebuild wrapped chat lines only when messages, filter, font, or wrap width change
        local wrapWidth = math.max(40, innerW - 24);
        local fontKey = string.format('%s|%d|%d|%d', style.family, style.size, style.bold and 1 or 0, style.italic and 1 or 0);
        local filterKey = activeFilter and activeFilter.label or '';
        if wrappedCache.version ~= data.version or wrappedCache.fontKey ~= fontKey
            or wrappedCache.filterLabel ~= filterKey or math.abs(wrappedCache.wrapWidth - wrapWidth) >= 4 then
            local lines = {};
            for _, msg in ipairs(messages) do
                if not activeFilterModeSet or activeFilterModeSet[msg.mode] then
                    local col = msg.color or { 1.0, 1.0, 1.0, 1.0 };
                    local wrapped = logui.WrapText(msg.text or '', wrapWidth, style.family, style.size, style.bold, style.italic);
                    for _, lineStr in ipairs(wrapped) do
                        table.insert(lines, { text = lineStr, mode = msg.mode, fallbackColor = col, color = col });
                    end
                end
            end
            wrappedCache.version = data.version;
            wrappedCache.fontKey = fontKey;
            wrappedCache.wrapWidth = wrapWidth;
            wrappedCache.filterLabel = filterKey;
            wrappedCache.lines = lines;
        end

        -- Keep line colors synced with live channel color edits in Settings
        local customColors = settings.chat and settings.chat.customColors;
        if customColors then
            for _, entry in ipairs(wrappedCache.lines) do
                entry.color = customColors[entry.mode] or entry.fallbackColor;
            end
        end

        if data.cleared then
            win:ResetScroll();
            data.cleared = false;
        end
        if data.newMessage then
            win:NotifyNewContent();
            data.newMessage = false;
        end

        win:RenderBodyLines(wrappedCache.lines, 8);
        win:EndFrame();
    end

    -- Native On-Top Chat Filter Dropdown
    if filterMenu and filterMenu:IsOpen() then
        filterMenu:Draw(winSettings, BuildFilterMenuSpec(settings));
    end

    -- Native On-Top Right-Click Context Menu
    if win.contextMenu:IsOpen() then
        win:DrawContextMenu(settings, BuildContextMenuSpec(settings));
    end

    -- Native On-Top Settings Window
    require('settings_ui').Draw(settings);
end

return M;
