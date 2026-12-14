--[[
* ItemLog - Settings
]]--

local settings = require('settings');
local logui    = require('logui');

local M = {
    onSettingsUpdated = nil,
};

local SAVE_DELAY = 1.0; -- Seconds to wait after the last change before writing to disk

-- Default settings
local default_settings = {
    window = {
        x = 100,
        y = 100,
        width = 250,
        height = 300,
        fontScale = 1.0,
        showTitleBar = true,
        fontFamily = 'Segoe UI',
        fontSize = 14,
        fontBold = false,
        fontItalic = false,
        outlineEnabled = true,
        outlineColor = { 0.0, 0.0, 0.0, 1.0 },
        shadowEnabled = false,
        shadowOffsetX = 1,
        shadowOffsetY = 1,
        shadowColor = { 0.0, 0.0, 0.0, 0.75 },
        titleBarColor = { 0.1, 0.4, 0.7, 1.0 },
        accentColor = { 0.2, 0.6, 1.0, 1.0 },
        bgColor = { 0, 0, 0, 0.7 },
        innerBgColor = { 0, 0, 0, 0.5 },
        systemTextColor = { 1.0, 1.0, 1.0, 1.0 },
        showInventory = true,
        showCurrentGil = true,
        showPool = true,
        showDrops = true,
        showInvThresholds = true,
        invYellowThreshold = 80,
        invRedThreshold = 95
    },
    log = {
        maxDrops = 20,
        showOtherDrops = false,
        showGil = true,
        blockMode121 = false, -- Items found (treasure pool)
        blockMode127 = false, -- Items obtained
        blockGil = false      -- Gil obtained
    }
};

local current_settings = nil;
local pendingSaveAt = nil;

-- Copies any keys missing from target out of defaults (recursively), so older settings files gain new options
local function FillDefaults(target, defaults)
    for k, v in pairs(defaults) do
        if type(v) == 'table' then
            if type(target[k]) ~= 'table' then target[k] = {}; end
            FillDefaults(target[k], v);
        elseif target[k] == nil then
            target[k] = v;
        end
    end
end

function M.Normalize(cfg)
    if not cfg then return; end
    cfg.window = cfg.window or {};
    cfg.log = cfg.log or {};
    local w = cfg.window;

    -- Migrate legacy color keys to bgColor/innerBgColor
    if w.windowColor then w.bgColor = w.windowColor; end
    if w.innerColor then w.innerBgColor = w.innerColor; end

    -- Remove keys that are no longer used
    w.windowColor, w.innerColor, w.collapsed = nil, nil, nil;
    w.inventoryColor, w.invTextColor = nil, nil;
    cfg.saveRequired, cfg.showSettings = nil, nil;

    FillDefaults(cfg, default_settings);
    logui.NormalizeTypography(cfg.window);
end

function M.Initialize()
    current_settings = settings.load(default_settings);
    M.Normalize(current_settings);
end

-- Raised by the settings library when settings are (re)loaded, including on character switch
settings.register('settings', 'settings_update', function(s)
    if s ~= nil then
        current_settings = s;
        M.Normalize(current_settings);
        if M.onSettingsUpdated then
            M.onSettingsUpdated(current_settings);
        end
    end
end);

function M.GetSettings()
    return current_settings;
end

-- Marks settings as changed; they are written once no further changes happen for SAVE_DELAY seconds
function M.RequestSave()
    pendingSaveAt = os.clock() + SAVE_DELAY;
end

-- Call once per frame to write any pending changes
function M.Update()
    if pendingSaveAt and os.clock() >= pendingSaveAt then
        M.SaveSettings();
    end
end

function M.SaveSettings()
    pendingSaveAt = nil;
    if current_settings then
        settings.save();
    end
end

return M;
