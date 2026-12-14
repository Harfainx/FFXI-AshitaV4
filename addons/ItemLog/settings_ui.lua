--[[
* ItemLog - Native Settings window
]]--

local config = require('config');
local data   = require('data');
local logui  = require('logui');

local M = {};

local sw = logui.CreateSettingsWindow('ItemLog', 'ItemLog Settings', function()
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
            local log = settings.log;
            local refresh = function() data.UpdateStatus(settings); end;

            ui:Header('Sections');
            Toggle(ui, 'Show Inventory', ws, 'showInventory', refresh);
            Toggle(ui, 'Show Current Gil', ws, 'showCurrentGil', refresh);
            Toggle(ui, 'Show Treasure Pool', ws, 'showPool', refresh);
            Toggle(ui, 'Show Drops', ws, 'showDrops');

            ui:Header('Drops');
            Toggle(ui, "Show Others' Drops", log, 'showOtherDrops');
            Toggle(ui, 'Show Gil Drops', log, 'showGil');
            ui:SliderInt('maxDrops', 'Max History', log.maxDrops or 20, 1, 50, '%d', function(v)
                log.maxDrops = v;
                data.SetMaxDrops(v);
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
        label = 'Log Blocking',
        build = function(ui, settings)
            local log = settings.log;
            ui:Note('Block item messages from the original game log window.');
            ui:Header('Items');
            Toggle(ui, 'Block Items Found (Treasure Pool)', log, 'blockMode121');
            Toggle(ui, 'Block Items Obtained', log, 'blockMode127');
            Toggle(ui, 'Block Gil Obtained', log, 'blockGil');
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
