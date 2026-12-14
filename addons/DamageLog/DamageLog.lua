--[[
* DamageLog - Tracks damage dealt by the player and party with DPS calculations
* Addon for Ashita v4
]] --

addon.name    = 'DamageLog';
addon.author  = 'Harfainx';
addon.version = '1.3.0';
addon.desc    = 'Tracks damage dealt by the player and party with DPS calculations';
addon.link    = 'https://github.com/Harfainx/FFXI-AshitaV4';

require('common');
local chat         = require('chat');
local config       = require('config');
local data         = require('data');
local texthandlers = require('texthandlers');
local display      = require('display');

-- Module state
local M            = {
    initialized = false
};

local function PrintHelp()
    local header = chat.header(addon.name);
    print(header .. chat.message('Available commands (/damagelog or /dml):'));
    print(header .. chat.message('  /damagelog clear    - Clears damage data'));
    print(header .. chat.message('  /damagelog settings - Opens settings window'));
end

ashita.events.register('load', 'load_cb', function()
    config.Initialize();
    config.onSettingsUpdated = function()
        display.ResetLayout();
    end;
    data.Initialize();
    display.Initialize(config.GetSettings());
    M.initialized = true;
end);

ashita.events.register('unload', 'unload_cb', function()
    if not M.initialized then return; end
    config.SaveSettings();
    display.Cleanup();
    data.Cleanup();
end);

ashita.events.register('d3d_present', 'd3d_present_cb', function()
    if not M.initialized then return; end
    display.DrawWindow(config.GetSettings());
    config.Update();
end);

ashita.events.register('packet_in', 'packet_in_cb', function(e)
    if not M.initialized then return; end
    texthandlers.HandleIncomingPacket(e, config.GetSettings());
end);

ashita.events.register('mouse', 'mouse_cb', function(e)
    if not M.initialized then return; end
    display.HandleMouse(e, config.GetSettings());
end);

ashita.events.register('key', 'key_cb', function(e)
    if not M.initialized then return; end
    display.HandleKey(e);
end);

ashita.events.register('command', 'command_cb', function(e)
    if not M.initialized then return; end
    local args = e.command:args();
    if (#args == 0) then return; end
    local root = args[1]:lower();
    if (root ~= '/damagelog' and root ~= '/dml') then return; end

    e.blocked = true;
    local cmd = (args[2] or ''):lower();
    if (cmd == 'clear') then
        data.Clear();
        print(chat.header(addon.name) .. chat.message('Damage data cleared.'));
    elseif (cmd == 'settings') then
        require('settings_ui').Open();
    else
        PrintHelp();
    end
end);
