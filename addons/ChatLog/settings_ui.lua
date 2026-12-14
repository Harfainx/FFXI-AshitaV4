--[[
* ChatLog - Native Settings window
]]--

local config  = require('config');
local data    = require('data');
local display = require('display');
local logui   = require('logui');

local M = {};

local sw = logui.CreateSettingsWindow('ChatLog', 'ChatLog Settings', function()
    config.SaveSettings();
end);

local function Toggle(ui, label, tbl, key, onChange)
    ui:Checkbox(label, tbl[key] == true, function(v)
        tbl[key] = v;
        if onChange then onChange(v); end
        config.RequestSave();
    end);
end

local TABS = {
    {
        label = 'Appearance',
        build = function(ui, settings)
            ui:BuildAppearanceTab(settings.window, config.RequestSave);
        end
    },
    {
        label = 'Display',
        build = function(ui, settings)
            local ws = settings.window;
            local refresh = function() data.UpdateStatus(settings); end;

            ui:Header('Status Bar');
            Toggle(ui, 'Show Position', ws, 'showPosition', refresh);
            Toggle(ui, 'Show Inventory', ws, 'showInventory', refresh);
            Toggle(ui, 'Show EXP', ws, 'showEXP', refresh);
            Toggle(ui, 'Show Job Points', ws, 'showJP', refresh);
            Toggle(ui, 'Show Merit Points', ws, 'showMerits', refresh);
            Toggle(ui, 'Show EXP per Minute', ws, 'showExpm');
            Toggle(ui, 'Show CP per Minute', ws, 'showCpm');

            ui:Header('Chat');
            Toggle(ui, 'Show Chat Filter', ws, 'showFilter');
            Toggle(ui, 'Show Timestamps', settings.chat, 'showTimestamps');
            ui:SliderInt('maxMessages', 'Max History', settings.chat.maxMessages or 100, 10, 500, '%d', function(v)
                settings.chat.maxMessages = v;
                data.SetMaxMessages(v);
                config.RequestSave();
            end);

            ui:Header('Inventory Alerts');
            Toggle(ui, 'Use Alert Colors', ws, 'showInvThresholds');
            ui:SliderInt('invYellow', 'Yellow %', ws.invYellowThreshold, 1, 99, '%d%%', function(v)
                ws.invYellowThreshold = v;
                if ws.invRedThreshold <= v then ws.invRedThreshold = math.min(100, v + 1); end
                config.RequestSave();
            end);
            ui:SliderInt('invRed', 'Red %', ws.invRedThreshold, 2, 100, '%d%%', function(v)
                ws.invRedThreshold = v;
                if ws.invYellowThreshold >= v then ws.invYellowThreshold = math.max(1, v - 1); end
                config.RequestSave();
            end);
        end
    },
    {
        label = 'Channels',
        build = function(ui, settings)
            ui:Note('Check a channel to show it in ChatLog. Click its swatch to change color.');
            local enabled = settings.chat.enabledModes;
            local colors = settings.chat.customColors;

            for _, ch in ipairs(display.CHANNELS) do
                local primary = ch.modes[1];
                colors[primary] = colors[primary] or { 1.0, 1.0, 1.0, 1.0 };
                ui:ChannelColorRow(
                    ch.label,
                    enabled[primary] == true,
                    function(v)
                        for _, m in ipairs(ch.modes) do enabled[m] = v; end
                        config.RequestSave();
                    end,
                    colors[primary],
                    function(c)
                        for i = 2, #ch.modes do
                            colors[ch.modes[i]] = { c[1], c[2], c[3], c[4] };
                        end
                        config.RequestSave();
                    end
                );
            end
        end
    },
    {
        label = 'Log Blocking',
        build = function(ui, settings)
            local cs = settings.chat;
            local patterns = cs.blockPatterns;

            ui:Note('Block messages from the original game log window.');

            ui:Header('Channels');
            for _, ch in ipairs(display.CHANNELS) do
                local primary = ch.modes[1];
                ui:Checkbox('Block ' .. ch.label, cs.blockedModes[primary] == true, function(v)
                    for _, m in ipairs(ch.modes) do cs.blockedModes[m] = v; end
                    config.RequestSave();
                end);
            end

            ui:Header('Activity');
            Toggle(ui, 'Block LP Gains', patterns, 'lp');
            Toggle(ui, 'Block EXP Gains', patterns, 'exp');
            Toggle(ui, 'Block CP Gains', patterns, 'cp');
            Toggle(ui, 'Block Gil Obtained', patterns, 'gil');
            Toggle(ui, 'Block Merit Point Gains', patterns, 'merit');
            Toggle(ui, 'Block Job Point Gains', patterns, 'jp');
            Toggle(ui, 'Block EXP/CP/LP Chains', patterns, 'chains');

            ui:Header('System');
            Toggle(ui, 'Block All RoE Messages', cs, 'blockRoE');
            Toggle(ui, 'Block Sparks of Eminence Messages', patterns, 'sparks');
        end
    }
};

function M.Open()
    sw:Open();
end

function M.Cleanup()
    sw:Destroy();
end

function M.HandleMouse(e)
    return sw:HandleMouse(e);
end

function M.HandleKey(e)
    return sw:HandleKey(e);
end

function M.Draw(settings)
    sw:Draw(settings, TABS);
end

return M;
