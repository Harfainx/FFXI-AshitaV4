--[[
* ChatLog - Secondary chat window for important channels
* Addon for Ashita v4
]] --

addon.name    = 'ChatLog';
addon.author  = 'Harfainx';
addon.version = '2.5.0';
addon.desc    = 'Secondary chat window for important channels';
addon.link    = 'https://github.com/Harfainx/FFXI-AshitaV4';

require('common');
local chat            = require('chat');
local config          = require('config');
local data            = require('data');
local texthandlers    = require('texthandlers');
local display         = require('display');

-- Module state
local M               = {
    initialized = false,
    lastUpdate = 0
};

local UPDATE_INTERVAL = 0.5; -- Seconds between memory reads

local function PrintHelp()
    local header = chat.header(addon.name);
    print(header .. chat.message('Available commands (/chatlog or /cl):'));
    print(header .. chat.message('  /chatlog clear    - Clears current chat history'));
    print(header .. chat.message('  /chatlog settings - Opens settings window'));
    print(header .. chat.message('  /chatlog debug    - Toggles debug mode to show chat modes'));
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
    local s = config.GetSettings();

    -- Throttled updates for memory reads
    local now = os.clock();
    if (now - M.lastUpdate) > UPDATE_INTERVAL then
        data.UpdateStatus(s);
        M.lastUpdate = now;
    end

    display.DrawWindow(s);
    config.Update();
end);

ashita.events.register('text_in', 'text_in_cb', function(e)
    if not M.initialized then return; end
    texthandlers.HandleIncomingText(e, config.GetSettings());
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
    if (root ~= '/chatlog' and root ~= '/cl') then return; end

    e.blocked = true;
    local cmd = (args[2] or ''):lower();
    if (cmd == 'clear') then
        data.Clear();
        print(chat.header(addon.name) .. chat.message('Chat history cleared.'));
    elseif (cmd == 'settings') then
        require('settings_ui').Open();
    elseif (cmd == 'debug') then
        config.debugMode = not config.debugMode;
        print(chat.header(addon.name) .. chat.message('Debug mode: ' .. tostring(config.debugMode)));
    else
        PrintHelp();
    end
end);
