--[[
* ChatLog - Settings
]]--

local settings = require('settings');
local logui    = require('logui');

local M = {
    debugMode = false,
    onSettingsUpdated = nil,
};

local SAVE_DELAY = 1.0; -- Seconds to wait after the last change before writing to disk

-- Default settings
local default_settings = {
    window = {
        x = 200,
        y = 200,
        width = 400,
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
        titleBarColor = { 0.7, 0.1, 0.1, 1.0 },
        accentColor = { 1.0, 0.5, 0.0, 1.0 },
        bgColor = { 0, 0, 0, 0.7 },
        innerBgColor = { 0, 0, 0, 0.5 },
        systemTextColor = { 1.0, 1.0, 1.0, 1.0 },
        showPosition = true,
        showInventory = true,
        showEXP = true,
        showJP = true,
        showMerits = true,
        showExpm = true,
        showCpm = true,
        showFilter = true,
        showInvThresholds = true,
        invYellowThreshold = 80,
        invRedThreshold = 95
    },
    chat = {
        maxMessages = 100,
        showTimestamps = true,
        -- Chat modes (incoming / outgoing pairs where the game uses two)
        enabledModes = {
            [9] = true,   [1] = true,   -- Say
            [13] = true,  [5] = true,   -- Party
            [14] = true,  [6] = true,   -- Linkshell
            [214] = true, [213] = true, -- Linkshell 2
            [211] = true, [212] = true, -- Unity
            [12] = true,  [4] = true,   -- Tell
            [10] = true,                -- Shout
            [11] = true,  [3] = true,   -- Yell
            [15] = true,  [7] = true,   -- Emotes
            [123] = true,               -- System
            [121] = true                -- Secondary System
        },
        customColors = {
            [9] = { 1.0, 1.0, 1.0, 1.0 },     [1] = { 1.0, 1.0, 1.0, 1.0 },
            [13] = { 0.67, 0.84, 0.9, 1.0 },  [5] = { 0.67, 0.84, 0.9, 1.0 },
            [14] = { 0.1, 0.8, 0.1, 1.0 },    [6] = { 0.1, 0.8, 0.1, 1.0 },
            [214] = { 0.1, 0.6, 0.4, 1.0 },   [213] = { 0.1, 0.6, 0.4, 1.0 },
            [211] = { 0.85, 0.55, 0.3, 1.0 }, [212] = { 0.85, 0.55, 0.3, 1.0 },
            [12] = { 0.9, 0.5, 0.9, 1.0 },    [4] = { 0.9, 0.5, 0.9, 1.0 },
            [10] = { 1.0, 0.5, 0.0, 1.0 },
            [11] = { 1.0, 0.7, 0.0, 1.0 },    [3] = { 1.0, 0.7, 0.0, 1.0 },
            [15] = { 0.7, 0.5, 0.7, 1.0 },    [7] = { 0.7, 0.5, 0.7, 1.0 },
            [123] = { 0.7, 0.7, 0.7, 1.0 },
            [121] = { 0.7, 0.7, 0.7, 1.0 }
        },
        blockedModes = {
            [9] = false,   [1] = false,
            [13] = false,  [5] = false,
            [14] = false,  [6] = false,
            [214] = false, [213] = false,
            [211] = false, [212] = false,
            [12] = false,  [4] = false,
            [10] = false,
            [11] = false,  [3] = false,
            [15] = false,  [7] = false,
            [123] = false,
            [121] = false
        },
        blockRoE = false,
        blockPatterns = {
            lp = false, exp = false, cp = false, gil = false,
            merit = false, jp = false, chains = false, sparks = false
        }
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

-- Settings files can store numeric table keys as strings; convert them back to numbers
local function NormalizeKeys(tbl)
    if not tbl then return; end
    local updates = {};
    for k, v in pairs(tbl) do
        local numK = tonumber(k);
        if numK and type(k) == 'string' then
            updates[numK] = v;
            tbl[k] = nil;
        end
    end
    for k, v in pairs(updates) do
        tbl[k] = v;
    end
end

function M.Normalize(cfg)
    if not cfg then return; end
    cfg.window = cfg.window or {};
    cfg.chat = cfg.chat or {};
    local w = cfg.window;

    -- Migrate legacy color keys to bgColor/innerBgColor
    if w.windowColor then w.bgColor = w.windowColor; end
    if w.innerColor then w.innerBgColor = w.innerColor; end

    -- Remove keys that are no longer used
    w.windowColor, w.innerColor, w.collapsed = nil, nil, nil;
    cfg.saveRequired, cfg.showSettings = nil, nil;

    NormalizeKeys(cfg.chat.enabledModes);
    NormalizeKeys(cfg.chat.customColors);
    NormalizeKeys(cfg.chat.blockedModes);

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
