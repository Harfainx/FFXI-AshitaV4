--[[
* DamageLog - Main window
]]--

local config = require('config');
local data   = require('data');
local logui  = require('logui');

local M = {};

local win = nil;
local expanded = {}; -- Tracks expanded actors & subcategories by key

local COLOR_TOTAL = { 1.0, 1.0, 0.5, 1.0 };
local COLOR_DPS   = { 0.7, 0.9, 1.0, 1.0 };

function M.Initialize(_settings)
    if win then
        win:Destroy();
        win = nil;
    end
    win = logui.CreateWindow('DamageLog', 'DamageLog', {
        minWidth = 200,
        minHeight = 100,
        maxWidth = 1000,
        maxHeight = 1000,
        defaultScrollBottom = false
    });
end

function M.Cleanup()
    require('settings_ui').Cleanup();
    if win then
        win:Destroy();
        win = nil;
    end
    expanded = {};
end

function M.ResetLayout()
    -- Layout reads directly from settings.window each frame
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

-- Returns the entries of a { id = { name, total } } table sorted by total (highest first), then name
local function SortByTotal(entries)
    local list = {};
    for id, entry in pairs(entries) do
        table.insert(list, { id = id, entry = entry });
    end
    table.sort(list, function(a, b)
        if a.entry.total ~= b.entry.total then
            return a.entry.total > b.entry.total;
        end
        return (a.entry.name or '') < (b.entry.name or '');
    end);
    return list;
end

local function ToggleNode(key)
    expanded[key] = not expanded[key];
end

local function AppendActionList(lines, title, entries, actorId, sysCol)
    if not next(entries) then return; end
    local key = title .. '##' .. tostring(actorId);
    local isOpen = expanded[key] == true;
    local prefix = isOpen and '[-] ' or '[+] ';

    table.insert(lines, {
        text = prefix .. title,
        color = sysCol,
        indent = 14,
        truncate = true,
        onClick = function() ToggleNode(key); end
    });

    if isOpen then
        for _, item in ipairs(SortByTotal(entries)) do
            local action = item.entry;
            table.insert(lines, {
                text = string.format('%s: %d (Last: %d)', action.name or title, action.total, action.last),
                color = sysCol,
                indent = 28,
                truncate = true
            });
        end
    end
end

local function BuildStatLines(settings)
    local lines = {};
    local p = settings.parser;
    local sysCol = settings.window.systemTextColor;
    local now = os.time();

    for _, item in ipairs(SortByTotal(data.stats)) do
        local id = item.id;
        local info = item.entry;

        -- Only show actors with actual engagement
        if info.total > 0 or info.melee.misses > 0 then
            local lastTime = (info.lastTime > info.startTime) and info.lastTime or now;
            local duration = (info.startTime > 0) and math.max(1, lastTime - info.startTime) or 0;
            local dps = (duration > 0) and math.floor(info.total / duration) or 0;

            local actorKey = 'actor##' .. tostring(id);
            local actorOpen = expanded[actorKey] == true;
            local prefix = actorOpen and '[-] ' or '[+] ';

            table.insert(lines, {
                text = prefix .. (info.name or 'Unknown'),
                color = sysCol,
                indent = 0,
                truncate = true,
                onClick = function() ToggleNode(actorKey); end
            });

            if actorOpen then
                if p.showTotal then
                    table.insert(lines, {
                        indent = 14,
                        segments = {
                            { text = 'Total Damage: ' .. info.total .. ' ', color = COLOR_TOTAL },
                            { text = '[DPS: ' .. dps .. ']', color = COLOR_DPS }
                        }
                    });
                end

                if p.showNormal or p.showCrit or p.showMiss or p.showHPR then
                    local melee = info.melee;
                    local meleeKey = 'Melee##' .. tostring(id);
                    local meleeOpen = expanded[meleeKey] == true;
                    table.insert(lines, {
                        text = (meleeOpen and '[-] ' or '[+] ') .. 'Melee',
                        color = sysCol,
                        indent = 14,
                        truncate = true,
                        onClick = function() ToggleNode(meleeKey); end
                    });

                    if meleeOpen then
                        if p.showNormal then
                            table.insert(lines, {
                                text = string.format('Normal: %d (%d hits)', melee.dmg, melee.hits),
                                color = sysCol,
                                indent = 28,
                                truncate = true
                            });
                        end
                        if p.showCrit then
                            local critRate = (melee.hits > 0) and (melee.crits / melee.hits * 100) or 0;
                            table.insert(lines, {
                                text = string.format('Crits: %d (%.0f%%)', melee.crits, critRate),
                                color = sysCol,
                                indent = 28,
                                truncate = true
                            });
                        end
                        if p.showMiss then
                            local swings = melee.hits + melee.misses;
                            local missRate = (swings > 0) and (melee.misses / swings * 100) or 0;
                            table.insert(lines, {
                                text = string.format('Misses: %d (%.0f%%)', melee.misses, missRate),
                                color = sysCol,
                                indent = 28,
                                truncate = true
                            });
                        end
                        if p.showHPR then
                            local hpr = (melee.rounds > 0) and (melee.hits / melee.rounds) or 0;
                            table.insert(lines, {
                                text = string.format('HPR: %.2f', hpr),
                                color = sysCol,
                                indent = 28,
                                truncate = true
                            });
                        end
                    end
                end

                if p.showWS then AppendActionList(lines, 'Weaponskills', info.ws, id, sysCol); end
                if p.showAbilities then AppendActionList(lines, 'Abilities', info.ja, id, sysCol); end
                if p.showSpells then AppendActionList(lines, 'Spells', info.spells, id, sysCol); end
            end
        end
    end

    return lines;
end

local function BuildContextMenuSpec(settings)
    local ws = settings.window;
    local p = settings.parser;

    local function toggleItem(label, tbl, key)
        return {
            type = 'checkbox',
            label = label,
            checked = tbl[key] == true,
            onToggle = function(v)
                tbl[key] = v;
                config.RequestSave();
            end
        };
    end

    return {
        actions = {
            { label = 'Settings...', onClick = function() require('settings_ui').Open(); end },
            { label = 'Clear Data',  onClick = function()
                data.Clear();
                expanded = {};
                if win then win:ResetScroll(); end
            end }
        },
        columns = {
            {
                header = 'Display',
                items = {
                    toggleItem('Show Title Bar', ws, 'showTitleBar'),
                    toggleItem('Track Party Damage', p, 'showPartyDamage'),
                    { type = 'separator' },
                    toggleItem('Show Total Damage', p, 'showTotal'),
                    toggleItem('Show Normal Melee', p, 'showNormal'),
                    toggleItem('Show Critical Hits', p, 'showCrit'),
                    toggleItem('Show Misses', p, 'showMiss'),
                    toggleItem('Show Hits Per Round', p, 'showHPR'),
                    { type = 'separator' },
                    toggleItem('Show Weaponskills', p, 'showWS'),
                    toggleItem('Show Job Abilities', p, 'showAbilities'),
                    toggleItem('Show Spells', p, 'showSpells')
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
        local curY  = winSettings.y + win:GetTitleHeight() + 5;

        -- Clear button row
        local clearW = math.max(54, logui.MeasureText('Clear', style.family, style.size, style.bold, style.italic) + 16);
        local clearH = math.max(20, lineH + 2);
        win:AddButton(winSettings.x + padX, curY, clearW, clearH, 'Clear', function()
            data.Clear();
            expanded = {};
            win:ResetScroll();
        end);

        curY = curY + clearH + 4;
        win:AddSeparator(curY);
        curY = curY + 5;

        -- Scrollable stats inner region
        local innerX = winSettings.x + 6;
        local innerW = math.max(20, winSettings.width - 12);
        local innerH = math.max(20, (winSettings.y + winSettings.height - 6) - curY);
        win:SetInnerRect(innerX, curY, innerW, innerH, true);

        local lines = BuildStatLines(settings);
        win:RenderBodyLines(lines, 8);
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
