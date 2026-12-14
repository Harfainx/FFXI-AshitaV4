--[[
* DamageLog - Native Settings window
]]--

local config = require('config');
local logui  = require('logui');

local M = {};

local sw = logui.CreateSettingsWindow('DamageLog', 'DamageLog Settings', function()
    config.SaveSettings();
end);

local function Toggle(ui, label, tbl, key)
    ui:Checkbox(label, tbl[key] == true, function(v)
        tbl[key] = v;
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
            local p = settings.parser;
            ui:Header('Damage Stats');
            Toggle(ui, 'Track Party Damage', p, 'showPartyDamage');
            ui:Separator();
            Toggle(ui, 'Show Total Damage', p, 'showTotal');
            Toggle(ui, 'Show Normal Melee', p, 'showNormal');
            Toggle(ui, 'Show Critical Hits', p, 'showCrit');
            Toggle(ui, 'Show Misses', p, 'showMiss');
            Toggle(ui, 'Show Hits Per Round', p, 'showHPR');
            ui:Separator();
            Toggle(ui, 'Show Weaponskills', p, 'showWS');
            Toggle(ui, 'Show Job Abilities', p, 'showAbilities');
            Toggle(ui, 'Show Spells', p, 'showSpells');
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
