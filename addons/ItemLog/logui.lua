--[[
* Shared self-contained HUD, Menu, Settings & Windows Font Framework for Ashita v4
* Zero external libraries and zero ImGui dependency.
* Uses built-in Ashita PrimitiveManager + FontManager for HUD windows,
* lazy-pooled PrimitiveManager + FontManager overlay surfaces for instant Context Menus,
* Settings Windows, Searchable Font Dropdown, and HSVA + Color Grid Picker,
* and LuaJIT FFI (gdi32) for Windows font discovery & DPI-accurate measurement.
]]--

local ffi = require('ffi');

local M = {
    -- Module-level mouse button ownership so every consumed press also consumes its release
    _leftOwned = false,
    _rightOwned = false,
    -- Active overlay rects for this addon so underlying text never bleeds through popups
    _occluders = {}
};

-- ============================================================================
-- Win32 GDI32 / User32 FFI (Windows font enumeration, measurement, screen size)
-- ============================================================================
local gdiOk = false;
local gdi32 = nil;
local user32 = nil;

do
    local ok = pcall(function()
        ffi.cdef([[
            typedef struct {
                int32_t cx;
                int32_t cy;
            } logui_SIZE;

            typedef struct {
                int32_t lfHeight;
                int32_t lfWidth;
                int32_t lfEscapement;
                int32_t lfOrientation;
                int32_t lfWeight;
                uint8_t lfItalic;
                uint8_t lfUnderline;
                uint8_t lfStrikeOut;
                uint8_t lfCharSet;
                uint8_t lfOutPrecision;
                uint8_t lfClipPrecision;
                uint8_t lfQuality;
                uint8_t lfPitchAndFamily;
                char    lfFaceName[32];
            } logui_LOGFONTA;

            typedef int (__stdcall *logui_FONTENUMPROCA)(const logui_LOGFONTA*, const void*, uint32_t, intptr_t);

            void* CreateCompatibleDC(void* hdc);
            int   DeleteDC(void* hdc);
            void* CreateFontA(
                int nHeight, int nWidth, int nEscapement, int nOrientation,
                int fnWeight, uint32_t fdwItalic, uint32_t fdwUnderline, uint32_t fdwStrikeOut,
                uint32_t fdwCharSet, uint32_t fdwOutputPrecision, uint32_t fdwClipPrecision,
                uint32_t fdwQuality, uint32_t fdwPitchAndFamily, const char* lpszFace
            );
            void* SelectObject(void* hdc, void* hgdiobj);
            int   DeleteObject(void* hObject);
            int   GetDeviceCaps(void* hdc, int index);
            int   GetTextExtentPoint32A(void* hdc, const char* lpString, int c, logui_SIZE* psizl);
            int   EnumFontFamiliesExA(void* hdc, logui_LOGFONTA* lpLogfont, logui_FONTENUMPROCA lpProc, intptr_t lParam, uint32_t dwFlags);
            int   GetSystemMetrics(int nIndex);
        ]]);
        gdi32 = ffi.load('gdi32');
        pcall(function() user32 = ffi.load('user32'); end);
        gdiOk = true;
    end);
    if not ok then
        gdiOk = false;
        gdi32 = nil;
    end
end

local FALLBACK_FONTS = {
    'Arial', 'Bahnschrift', 'Calibri', 'Cambria', 'Candara', 'Consolas',
    'Courier New', 'Georgia', 'Impact', 'Lucida Console', 'Meiryo',
    'Segoe UI', 'Tahoma', 'Times New Roman', 'Trebuchet MS', 'Verdana', 'Yu Gothic UI'
};

local installedFontsCache = nil;
local measureDC = nil;
local measureFont = nil;
local measureOldFont = nil;
local measureFontKey = nil;
local measureSizeBuf = gdiOk and ffi.new('logui_SIZE[1]') or nil;

local function GetScreenBounds()
    if user32 then
        local ok, w, h = pcall(function()
            return tonumber(user32.GetSystemMetrics(0)), tonumber(user32.GetSystemMetrics(1));
        end);
        if ok and w and h and w >= 640 and h >= 480 then
            return w, h;
        end
    end
    return 1920, 1080;
end

function M.GetInstalledFonts()
    if installedFontsCache then
        return installedFontsCache;
    end

    local list = {};
    local seen = {};

    if gdiOk and gdi32 then
        local ok = pcall(function()
            local dc = gdi32.CreateCompatibleDC(nil);
            if dc == nil then return; end

            local lf = ffi.new('logui_LOGFONTA[1]');
            lf[0].lfCharSet = 1; -- DEFAULT_CHARSET

            local cb = ffi.cast('logui_FONTENUMPROCA', function(lpelfe, _lpntme, fontType, _lParam)
                if bit.band(tonumber(fontType) or 0, 4) ~= 0 and lpelfe.lfCharSet ~= 2 then
                    local name = ffi.string(lpelfe.lfFaceName);
                    if #name > 0 and string.byte(name, 1) ~= 64 then
                        local lower = name:lower();
                        if not seen[lower] then
                            seen[lower] = true;
                            table.insert(list, name);
                        end
                    end
                end
                return 1;
            end);

            gdi32.EnumFontFamiliesExA(dc, lf, cb, 0, 0);
            cb:free();
            gdi32.DeleteDC(dc);
        end);

        if not ok then
            list = {};
        end
    end

    if #list == 0 then
        for _, f in ipairs(FALLBACK_FONTS) do
            table.insert(list, f);
        end
    else
        table.sort(list, function(a, b) return a:lower() < b:lower(); end);
    end

    installedFontsCache = list;
    return installedFontsCache;
end

local function EnsureMeasureFont(family, size, bold, italic)
    if not (gdiOk and gdi32) then return false; end

    local fName = (family and #family > 0) and family or 'Segoe UI';
    local fSize = math.max(6, math.floor(size or 14));
    local fBold = bold and true or false;
    local fItalic = italic and true or false;
    local key = fName .. '|' .. fSize .. '|' .. (fBold and '1' or '0') .. '|' .. (fItalic and '1' or '0');

    if measureDC == nil then
        measureDC = gdi32.CreateCompatibleDC(nil);
        if measureDC == nil then return false; end
    end

    if measureFontKey ~= key then
        if measureFont ~= nil then
            if measureOldFont ~= nil then
                gdi32.SelectObject(measureDC, measureOldFont);
                measureOldFont = nil;
            end
            gdi32.DeleteObject(measureFont);
            measureFont = nil;
        end
        local dpiY = gdi32.GetDeviceCaps(measureDC, 90); -- LOGPIXELSY
        if not dpiY or dpiY <= 0 then dpiY = 96; end
        local pxHeight = math.max(6, math.floor((fSize * dpiY) / 72 + 0.5));
        local weight = fBold and 700 or 400;
        measureFont = gdi32.CreateFontA(
            -pxHeight, 0, 0, 0,
            weight, fItalic and 1 or 0, 0, 0,
            1, 0, 0, 4, 0, fName
        );
        if measureFont ~= nil then
            measureOldFont = gdi32.SelectObject(measureDC, measureFont);
            measureFontKey = key;
        else
            measureFontKey = nil;
            return false;
        end
    end

    return true;
end

function M.MeasureText(text, family, size, bold, italic)
    local s = text or '';
    local fSize = math.max(6, math.floor(size or 14));
    local approxPx = math.floor((fSize * 96) / 72 + 0.5);
    if #s == 0 then
        return 0, approxPx + 4;
    end

    if EnsureMeasureFont(family, fSize, bold, italic) and measureSizeBuf ~= nil then
        if gdi32.GetTextExtentPoint32A(measureDC, s, #s, measureSizeBuf) ~= 0 then
            local w = math.ceil(tonumber(measureSizeBuf[0].cx) * 1.04) + 2;
            local h = tonumber(measureSizeBuf[0].cy);
            if h < approxPx then h = approxPx; end
            return w, h;
        end
    end

    local avgChar = approxPx * (bold and 0.62 or 0.56);
    return math.ceil(#s * avgChar) + 2, approxPx + 4;
end

function M.GetLineHeight(family, size, bold, italic)
    local fSize = math.max(6, math.floor(size or 14));
    local approxPx = math.floor((fSize * 96) / 72 + 0.5);
    local _, h = M.MeasureText('Ag', family, fSize, bold, italic);
    return math.max(approxPx + 4, h + 3);
end

function M.TruncateText(text, maxWidth, family, size, bold, italic)
    local s = text or '';
    if maxWidth <= 8 or #s == 0 then return ''; end
    local w = M.MeasureText(s, family, size, bold, italic);
    if w <= maxWidth then return s; end

    local lo, hi = 1, #s;
    local best = '';
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2);
        local sub = s:sub(1, mid) .. '...';
        if M.MeasureText(sub, family, size, bold, italic) <= maxWidth then
            best = sub;
            lo = mid + 1;
        else
            hi = mid - 1;
        end
    end
    return best;
end

function M.WrapText(text, maxWidth, family, size, bold, italic)
    local s = (text or ''):gsub('\r\n', '\n'):gsub('\r', '\n'):gsub('\n+$', '');
    local lines = {};
    if maxWidth <= 20 then
        table.insert(lines, s);
        return lines;
    end

    for rawLine in (s .. '\n'):gmatch('(.-)\n') do
        if #rawLine == 0 then
            table.insert(lines, '');
        else
            local fullW = M.MeasureText(rawLine, family, size, bold, italic);
            if fullW <= maxWidth then
                table.insert(lines, rawLine);
            else
                local current = '';
                for word in rawLine:gmatch('%S+') do
                    local candidate = (current == '') and word or (current .. ' ' .. word);
                    if M.MeasureText(candidate, family, size, bold, italic) <= maxWidth then
                        current = candidate;
                    else
                        if current ~= '' then
                            table.insert(lines, current);
                            current = '';
                        end
                        if M.MeasureText(word, family, size, bold, italic) <= maxWidth then
                            current = word;
                        else
                            local pos = 1;
                            local wordLen = #word;
                            while pos <= wordLen do
                                local lo, hi = pos, wordLen;
                                local fit = pos;
                                while lo <= hi do
                                    local mid = math.floor((lo + hi) / 2);
                                    if M.MeasureText(word:sub(pos, mid), family, size, bold, italic) <= maxWidth then
                                        fit = mid;
                                        lo = mid + 1;
                                    else
                                        hi = mid - 1;
                                    end
                                end
                                local chunk = word:sub(pos, fit);
                                if fit == wordLen then
                                    current = chunk;
                                else
                                    table.insert(lines, chunk);
                                end
                                pos = fit + 1;
                            end
                        end
                    end
                end
                if current ~= '' then
                    table.insert(lines, current);
                end
            end
        end
    end

    if #lines == 0 then
        table.insert(lines, '');
    end
    return lines;
end

function M.ReleaseGdiResources()
    if gdiOk and gdi32 and measureDC ~= nil then
        if measureFont ~= nil then
            if measureOldFont ~= nil then
                gdi32.SelectObject(measureDC, measureOldFont);
                measureOldFont = nil;
            end
            gdi32.DeleteObject(measureFont);
            measureFont = nil;
        end
        gdi32.DeleteDC(measureDC);
        measureDC = nil;
        measureFontKey = nil;
    end
end

-- ============================================================================
-- Color & HSV Math Helpers
-- ============================================================================
function M.ColorToARGB(col, fallback)
    local c = col or fallback or { 1.0, 1.0, 1.0, 1.0 };
    local a = math.max(0, math.min(255, math.floor((c[4] or 1.0) * 255 + 0.5)));
    local r = math.max(0, math.min(255, math.floor((c[1] or 1.0) * 255 + 0.5)));
    local g = math.max(0, math.min(255, math.floor((c[2] or 1.0) * 255 + 0.5)));
    local b = math.max(0, math.min(255, math.floor((c[3] or 1.0) * 255 + 0.5)));
    return a * 16777216 + r * 65536 + g * 256 + b;
end

function M.ColorToHex(col)
    local c = col or { 1, 1, 1, 1 };
    local r = math.max(0, math.min(255, math.floor((c[1] or 0) * 255 + 0.5)));
    local g = math.max(0, math.min(255, math.floor((c[2] or 0) * 255 + 0.5)));
    local b = math.max(0, math.min(255, math.floor((c[3] or 0) * 255 + 0.5)));
    return string.format('#%02X%02X%02X', r, g, b);
end

function M.BrightenColor(col, mult)
    local c = col or { 1.0, 1.0, 1.0, 1.0 };
    local m = mult or 1.25;
    return {
        math.min(1.0, (c[1] or 0) * m),
        math.min(1.0, (c[2] or 0) * m),
        math.min(1.0, (c[3] or 0) * m),
        c[4] or 1.0
    };
end

function M.RgbToHsv(r, g, b, prevHue)
    local maxC = math.max(r, g, b);
    local minC = math.min(r, g, b);
    local delta = maxC - minC;
    local h = prevHue or 0;
    local s = (maxC > 0) and (delta / maxC) or 0;
    local v = maxC;

    if delta > 0.00001 then
        if maxC == r then
            h = 60 * (((g - b) / delta) % 6);
        elseif maxC == g then
            h = 60 * (((b - r) / delta) + 2);
        else
            h = 60 * (((r - g) / delta) + 4);
        end
        if h < 0 then h = h + 360; end
    end
    return h, s, v;
end

function M.HsvToRgb(h, s, v)
    h = (h % 360 + 360) % 360;
    s = math.max(0, math.min(1, s));
    v = math.max(0, math.min(1, v));

    local c = v * s;
    local x = c * (1 - math.abs(((h / 60) % 2) - 1));
    local m = v - c;
    local r, g, b = 0, 0, 0;

    if h < 60 then       r, g, b = c, x, 0;
    elseif h < 120 then  r, g, b = x, c, 0;
    elseif h < 180 then  r, g, b = 0, c, x;
    elseif h < 240 then  r, g, b = 0, x, c;
    elseif h < 300 then  r, g, b = x, 0, c;
    else                 r, g, b = c, 0, x;
    end

    return r + m, g + m, b + m;
end

function M.NormalizeTypography(winSettings)
    if not winSettings then return; end
    if winSettings.showTitleBar == nil then winSettings.showTitleBar = true; end
    if type(winSettings.fontFamily) ~= 'string' or #winSettings.fontFamily == 0 then
        winSettings.fontFamily = 'Segoe UI';
    end
    if type(winSettings.fontSize) ~= 'number' then
        local scale = tonumber(winSettings.fontScale) or 1.0;
        winSettings.fontSize = math.max(8, math.min(36, math.floor(14 * scale + 0.5)));
    else
        winSettings.fontSize = math.max(8, math.min(36, math.floor(winSettings.fontSize + 0.5)));
    end
    if winSettings.fontBold == nil then winSettings.fontBold = false; end
    if winSettings.fontItalic == nil then winSettings.fontItalic = false; end
    if winSettings.outlineEnabled == nil then winSettings.outlineEnabled = true; end
    if type(winSettings.outlineColor) ~= 'table' then
        winSettings.outlineColor = { 0.0, 0.0, 0.0, 1.0 };
    end
    if winSettings.shadowEnabled == nil then winSettings.shadowEnabled = false; end
    if type(winSettings.shadowOffsetX) ~= 'number' then winSettings.shadowOffsetX = 1; end
    if type(winSettings.shadowOffsetY) ~= 'number' then winSettings.shadowOffsetY = 1; end
    if type(winSettings.shadowColor) ~= 'table' then
        winSettings.shadowColor = { 0.0, 0.0, 0.0, 0.75 };
    end
end

-- ============================================================================
-- Occlusion & Geometry Helpers
-- ============================================================================
local WM_MOUSEMOVE     = 512;
local WM_LBUTTONDOWN   = 513;
local WM_LBUTTONUP     = 514;
local WM_LBUTTONDBLCLK = 515;
local WM_RBUTTONDOWN   = 516;
local WM_RBUTTONUP     = 517;
local WM_RBUTTONDBLCLK = 518;
local WM_MOUSEWHEEL    = 522;
local VK_ESCAPE        = 0x1B;
local VK_BACK          = 0x08;

local function PointInRect(px, py, rx, ry, rw, rh)
    return px >= rx and px <= (rx + rw) and py >= ry and py <= (ry + rh);
end

local function RectsOverlap(ax, ay, aw, ah, bx, by, bw, bh)
    return ax < (bx + bw) and (ax + aw) > bx and ay < (by + bh) and (ay + ah) > by;
end

local function SetOccluder(key, x, y, w, h)
    if x == nil then
        M._occluders[key] = nil;
    else
        M._occluders[key] = { x = x, y = y, w = w, h = h };
    end
end

local function IsOccludedBy(x, y, w, h, skipKey)
    for k, r in pairs(M._occluders) do
        if k ~= skipKey and RectsOverlap(x, y, w, h, r.x, r.y, r.w, r.h) then
            return true;
        end
    end
    return false;
end

-- ============================================================================
-- Low-level Primitive, SimpleText & StyledText Wrappers (Dirty-Checked)
-- ============================================================================
local function SetObjVisible(obj, visible)
    if not obj then return; end
    if obj.SetVisible then
        obj:SetVisible(visible);
    elseif obj.SetVisibility then
        obj:SetVisibility(visible);
    end
end

local function IsManagerVisible(mgr)
    if not mgr then return false; end
    if mgr.GetVisible then return mgr:GetVisible(); end
    if mgr.GetVisibility then return mgr:GetVisibility(); end
    return true;
end

local function CreatePrim(owner, suffix)
    local pm = AshitaCore:GetPrimitiveManager();
    if not pm then return nil; end
    local name = owner.id .. '_p_' .. suffix;
    pm:Delete(name);
    local obj = pm:Create(name);
    if not obj then return nil; end
    if obj.SetLocked then obj:SetLocked(true); end
    if obj.SetCanFocus then obj:SetCanFocus(false); end
    SetObjVisible(obj, false);
    table.insert(owner._primNames, name);
    return {
        obj = obj,
        x = nil, y = nil, w = nil, h = nil,
        color = nil, visible = false
    };
end

local function SetPrim(p, visible, x, y, w, h, color)
    if not p or not p.obj then return; end
    if not visible then
        if p.visible then
            SetObjVisible(p.obj, false);
            p.visible = false;
        end
        return;
    end

    local ix = math.floor(x + 0.5);
    local iy = math.floor(y + 0.5);
    local iw = math.max(0, math.floor(w + 0.5));
    local ih = math.max(0, math.floor(h + 0.5));
    if iw == 0 or ih == 0 then
        if p.visible then
            SetObjVisible(p.obj, false);
            p.visible = false;
        end
        return;
    end

    if p.x ~= ix then p.obj:SetPositionX(ix); p.x = ix; end
    if p.y ~= iy then p.obj:SetPositionY(iy); p.y = iy; end
    if p.w ~= iw then p.obj:SetWidth(iw); p.w = iw; end
    if p.h ~= ih then p.obj:SetHeight(ih); p.h = ih; end
    if p.color ~= color then p.obj:SetColor(color); p.color = color; end
    if not p.visible then SetObjVisible(p.obj, true); p.visible = true; end
end

local function CreateRawFont(owner, suffix)
    local fm = AshitaCore:GetFontManager();
    if not fm then return nil; end
    local name = owner.id .. '_f_' .. suffix;
    fm:Delete(name);
    local obj = fm:Create(name);
    if not obj then return nil; end
    if obj.SetLocked then obj:SetLocked(true); end
    if obj.SetCanFocus then obj:SetCanFocus(false); end
    if obj.SetAutoResize then obj:SetAutoResize(true); end
    local bg = obj.GetBackground and obj:GetBackground() or nil;
    if bg then SetObjVisible(bg, false); end
    SetObjVisible(obj, false);
    table.insert(owner._fontNames, name);
    return obj;
end

local function ApplyFontStyle(obj, family, size, bold, italic)
    if not obj then return; end
    if obj.SetFontFamily then obj:SetFontFamily(family); end
    if obj.SetFontHeight then obj:SetFontHeight(size); end
    if obj.SetBold then obj:SetBold(bold); end
    if obj.SetItalic then obj:SetItalic(italic); end
end

-- Fast 1-object text wrapper used inside opaque menus/settings (instant creation, crisp text)
local function CreateSimpleText(owner, suffix)
    return {
        obj = CreateRawFont(owner, suffix),
        visible = false,
        text = nil, x = nil, y = nil, color = nil,
        family = nil, size = nil, bold = nil, italic = nil
    };
end

local function SetSimpleText(st, visible, text, x, y, colorARGB, style)
    if not st or not st.obj then return; end
    if not visible or not text or #text == 0 then
        if st.visible then
            SetObjVisible(st.obj, false);
            st.visible = false;
        end
        return;
    end

    local ix = math.floor(x + 0.5);
    local iy = math.floor(y + 0.5);
    local family, size, bold, italic = style.family, style.size, style.bold, style.italic;

    if st.family ~= family or st.size ~= size or st.bold ~= bold or st.italic ~= italic then
        ApplyFontStyle(st.obj, family, size, bold, italic);
        st.family, st.size, st.bold, st.italic = family, size, bold, italic;
    end
    if st.text ~= text then st.obj:SetText(text); st.text = text; end
    if st.x ~= ix then st.obj:SetPositionX(ix); st.x = ix; end
    if st.y ~= iy then st.obj:SetPositionY(iy); st.y = iy; end
    if st.color ~= colorARGB then st.obj:SetColor(colorARGB); st.color = colorARGB; end
    if not st.visible then SetObjVisible(st.obj, true); st.visible = true; end
end

local OUTLINE_OFFSETS = {
    { -1,  0 },
    {  1,  0 },
    {  0, -1 },
    {  0,  1 }
};

-- StyledText (HUD windows): guarantees shadow -> 4 outlines -> main Z-order
local function CreateStyledText(owner, suffix)
    local shadow = CreateRawFont(owner, suffix .. '_sh');
    local outlines = {
        CreateRawFont(owner, suffix .. '_o1'),
        CreateRawFont(owner, suffix .. '_o2'),
        CreateRawFont(owner, suffix .. '_o3'),
        CreateRawFont(owner, suffix .. '_o4')
    };
    local main = CreateRawFont(owner, suffix .. '_m');

    return {
        shadow = shadow,
        outlines = outlines,
        main = main,
        visible = false,
        shadowVisible = false,
        outlineVisible = false,
        text = nil,
        x = nil, y = nil,
        color = nil,
        family = nil, size = nil, bold = nil, italic = nil,
        outlineColor = nil,
        shadowColor = nil, shadowX = nil, shadowY = nil
    };
end

local function SetStyledText(st, visible, text, x, y, colorARGB, style)
    if not st or not st.main then return; end

    if not visible or not text or #text == 0 then
        if st.visible then SetObjVisible(st.main, false); st.visible = false; end
        if st.shadowVisible and st.shadow then SetObjVisible(st.shadow, false); st.shadowVisible = false; end
        if st.outlineVisible then
            for i = 1, 4 do if st.outlines[i] then SetObjVisible(st.outlines[i], false); end end
            st.outlineVisible = false;
        end
        return;
    end

    local ix = math.floor(x + 0.5);
    local iy = math.floor(y + 0.5);
    local family, size, bold, italic = style.family, style.size, style.bold, style.italic;
    local useOutline = style.outlineEnabled;
    local outlineCol = style.outlineColorARGB;
    local useShadow = style.shadowEnabled;
    local shadowCol = style.shadowColorARGB;
    local sx, sy = style.shadowOffsetX, style.shadowOffsetY;

    local fontChanged = (st.family ~= family or st.size ~= size or st.bold ~= bold or st.italic ~= italic);
    local textChanged = (st.text ~= text);
    local posChanged  = (st.x ~= ix or st.y ~= iy);

    if fontChanged then
        ApplyFontStyle(st.main, family, size, bold, italic);
        if st.shadow then ApplyFontStyle(st.shadow, family, size, bold, italic); end
        for i = 1, 4 do if st.outlines[i] then ApplyFontStyle(st.outlines[i], family, size, bold, italic); end end
        st.family, st.size, st.bold, st.italic = family, size, bold, italic;
    end

    if useShadow and st.shadow then
        local shPosChanged = posChanged or (st.shadowX ~= sx) or (st.shadowY ~= sy) or not st.shadowVisible;
        if textChanged or not st.shadowVisible then st.shadow:SetText(text); end
        if shPosChanged then
            st.shadow:SetPositionX(ix + sx);
            st.shadow:SetPositionY(iy + sy);
            st.shadowX, st.shadowY = sx, sy;
        end
        if st.shadowColor ~= shadowCol or not st.shadowVisible then
            st.shadow:SetColor(shadowCol);
            st.shadowColor = shadowCol;
        end
        if not st.shadowVisible then SetObjVisible(st.shadow, true); st.shadowVisible = true; end
    elseif st.shadowVisible and st.shadow then
        SetObjVisible(st.shadow, false);
        st.shadowVisible = false;
    end

    if useOutline then
        local olPosChanged = posChanged or not st.outlineVisible;
        local olColChanged = (st.outlineColor ~= outlineCol) or not st.outlineVisible;
        for i = 1, 4 do
            local o = st.outlines[i];
            if o then
                if textChanged or not st.outlineVisible then o:SetText(text); end
                if olPosChanged then
                    o:SetPositionX(ix + OUTLINE_OFFSETS[i][1]);
                    o:SetPositionY(iy + OUTLINE_OFFSETS[i][2]);
                end
                if olColChanged then o:SetColor(outlineCol); end
                if not st.outlineVisible then SetObjVisible(o, true); end
            end
        end
        st.outlineColor = outlineCol;
        st.outlineVisible = true;
    elseif st.outlineVisible then
        for i = 1, 4 do if st.outlines[i] then SetObjVisible(st.outlines[i], false); end end
        st.outlineVisible = false;
    end

    if textChanged then st.main:SetText(text); st.text = text; end
    if posChanged then st.main:SetPositionX(ix); st.main:SetPositionY(iy); st.x, st.y = ix, iy; end
    if st.color ~= colorARGB then st.main:SetColor(colorARGB); st.color = colorARGB; end
    if not st.visible then SetObjVisible(st.main, true); st.visible = true; end
end

-- ============================================================================
-- OverlaySurface (Lazy-allocated PrimitiveManager Rects + SimpleText Pool)
-- Reused across opens/closes for instant zero-hitch menus & settings!
-- ============================================================================
local OverlayMT = {};
OverlayMT.__index = OverlayMT;

local function CreateOverlay(id)
    return setmetatable({
        id = id,
        _primNames = {},
        _fontNames = {},
        rects = {},
        texts = {},
        _rectIdx = 0,
        _textIdx = 0,
        _style = nil,
        _clipCheck = nil,
        _destroyed = false
    }, OverlayMT);
end

function OverlayMT:Begin(style, clipCheck)
    self._rectIdx = 0;
    self._textIdx = 0;
    self._style = style;
    self._clipCheck = clipCheck;
end

function OverlayMT:Rect(x, y, w, h, colorARGB)
    self._rectIdx = self._rectIdx + 1;
    local p = self.rects[self._rectIdx];
    if not p then
        p = CreatePrim(self, tostring(self._rectIdx));
        self.rects[self._rectIdx] = p;
    end
    SetPrim(p, true, x, y, w, h, colorARGB);
end

function OverlayMT:Border(x, y, w, h, colorARGB)
    self:Rect(x, y, w, 1, colorARGB);
    self:Rect(x, y + h - 1, w, 1, colorARGB);
    self:Rect(x, y, 1, h, colorARGB);
    self:Rect(x + w - 1, y, 1, h, colorARGB);
end

function OverlayMT:Text(x, y, text, colorARGB, customStyle)
    if not text or #text == 0 then return; end
    local style = customStyle or self._style;
    if self._clipCheck then
        local tw = M.MeasureText(text, style.family, style.size, style.bold, style.italic);
        if self._clipCheck(x, y, tw, style.lineHeight) then
            return;
        end
    end
    self._textIdx = self._textIdx + 1;
    local st = self.texts[self._textIdx];
    if not st then
        st = CreateSimpleText(self, tostring(self._textIdx));
        self.texts[self._textIdx] = st;
    end
    SetSimpleText(st, true, text, x, y, colorARGB, style);
end

function OverlayMT:End()
    for i = self._rectIdx + 1, #self.rects do SetPrim(self.rects[i], false); end
    for i = self._textIdx + 1, #self.texts do SetSimpleText(self.texts[i], false); end
end

function OverlayMT:BringPrimsToFront()
    local pm = AshitaCore:GetPrimitiveManager();
    if pm then
        for _, name in ipairs(self._primNames) do pm:Delete(name); end
    end
    self._primNames = {};
    self.rects = {};
    self._rectIdx = 0;
end

function OverlayMT:HideAll()
    for i = 1, #self.rects do SetPrim(self.rects[i], false); end
    for i = 1, #self.texts do SetSimpleText(self.texts[i], false); end
end

function OverlayMT:Destroy()
    if self._destroyed then return; end
    self._destroyed = true;
    local pm = AshitaCore:GetPrimitiveManager();
    if pm then
        for _, name in ipairs(self._primNames) do pm:Delete(name); end
    end
    local fm = AshitaCore:GetFontManager();
    if fm then
        for _, name in ipairs(self._fontNames) do fm:Delete(name); end
    end
    self._primNames = {};
    self._fontNames = {};
    self.rects = {};
    self.texts = {};
end

-- ============================================================================
-- Shared Menu Theme Helper
-- ============================================================================
local function MakeMenuTheme(winSettings)
    M.NormalizeTypography(winSettings);
    local family = winSettings.fontFamily or 'Segoe UI';
    local size = math.max(9, math.min(12, winSettings.fontSize or 11));
    local lineH = M.GetLineHeight(family, size, false, false);

    local bgCol     = winSettings.bgColor or { 0, 0, 0, 0.7 };
    local innerCol  = winSettings.innerBgColor or { 0, 0, 0, 0.5 };
    local titleCol  = winSettings.titleBarColor or { 0.1, 0.4, 0.7, 1.0 };
    local accentCol = winSettings.accentColor or { 0.2, 0.6, 1.0, 1.0 };
    local textCol   = winSettings.systemTextColor or { 1.0, 1.0, 1.0, 1.0 };

    local style = {
        family = family, size = size, bold = false, italic = false, lineHeight = lineH
    };
    local boldStyle = {
        family = family, size = size, bold = true, italic = false, lineHeight = lineH
    };

    local textAlpha = textCol[4] or 1.0;
    local bgAlpha = bgCol[4] or 0.7;

    return {
        style = style,
        boldStyle = boldStyle,
        lineH = lineH,
        panelBgARGB = M.ColorToARGB(bgCol),
        innerBgARGB = M.ColorToARGB(innerCol),
        titleBgARGB = M.ColorToARGB(titleCol),
        titleHoverARGB = M.ColorToARGB(M.BrightenColor(titleCol, 1.25)),
        accentARGB = M.ColorToARGB(accentCol),
        accentHoverARGB = M.ColorToARGB(M.BrightenColor(accentCol, 1.25)),
        accentDimARGB = M.ColorToARGB({ accentCol[1], accentCol[2], accentCol[3], math.max(0.18, (accentCol[4] or 1.0) * 0.32) }),
        textARGB = M.ColorToARGB(textCol),
        mutedTextARGB = M.ColorToARGB({ textCol[1] * 0.75, textCol[2] * 0.75, textCol[3] * 0.75, textAlpha }),
        borderARGB = M.ColorToARGB({ 0.45, 0.45, 0.48, math.max(0.35, bgAlpha) }),
        sepARGB = M.ColorToARGB({ 0.45, 0.45, 0.48, math.max(0.25, bgAlpha * 0.65) }),
        fieldBgARGB = M.ColorToARGB({ 0.14, 0.14, 0.16, math.max(0.35, innerCol[4] or 0.5) }),
        fieldHoverARGB = M.ColorToARGB({ 0.22, 0.22, 0.25, math.max(0.45, innerCol[4] or 0.6) }),
        trackBgARGB = M.ColorToARGB({ 0.18, 0.18, 0.21, math.max(0.35, innerCol[4] or 0.5) })
    };
end

-- Helper to consume button presses + releases cleanly so nothing clicks through to FFXI
local function ConsumeLeftDown(e)
    M._leftOwned = true;
    e.blocked = true;
end

local function ConsumeRightDown(e)
    M._rightOwned = true;
    e.blocked = true;
end

function M.ConsumeOwnedButtonRelease(e)
    if e.message == WM_LBUTTONUP and M._leftOwned then
        M._leftOwned = false;
        e.blocked = true;
        return true;
    end
    if e.message == WM_RBUTTONUP and M._rightOwned then
        M._rightOwned = false;
        e.blocked = true;
        return true;
    end
    return false;
end

-- ============================================================================
-- Native Right-Click Context Menu
-- ============================================================================
local ContextMenuMT = {};
ContextMenuMT.__index = ContextMenuMT;

function M.CreateContextMenu(id)
    return setmetatable({
        id = id .. '_ctx',
        open = false,
        x = 0, y = 0, w = 180, h = 100,
        _drawX = 0, _drawY = 0,
        surf = CreateOverlay(id .. '_ctx'),
        mouseX = -1, mouseY = -1,
        hitItems = {}
    }, ContextMenuMT);
end

function ContextMenuMT:IsOpen() return self.open; end

function ContextMenuMT:Open(x, y)
    self.x = math.floor(x or 100);
    self.y = math.floor(y or 100);
    self.open = true;
    self.hitItems = {};
    if self.surf then self.surf:BringPrimsToFront(); end
end

function ContextMenuMT:Close()
    self.open = false;
    self.hitItems = {};
    SetOccluder(self.id, nil);
    if self.surf then self.surf:HideAll(); end
end

function ContextMenuMT:Destroy()
    self.open = false;
    self.hitItems = {};
    SetOccluder(self.id, nil);
    if self.surf then
        self.surf:Destroy();
        self.surf = nil;
    end
end

function ContextMenuMT:Draw(winSettings, spec)
    if not self.open or not self.surf then return; end

    local fm = AshitaCore:GetFontManager();
    if not IsManagerVisible(fm) then
        self.surf:HideAll();
        SetOccluder(self.id, nil);
        return;
    end

    local theme = MakeMenuTheme(winSettings);
    local st = theme.style;
    local rowH = math.max(20, theme.lineH + 4);
    local pad = 8;

    local actions = spec.actions or {};
    local columns = spec.columns or {};
    local colWidths = {};
    local totalColW = 0;

    for cIdx, col in ipairs(columns) do
        local maxW = col.header and (M.MeasureText(col.header, st.family, st.size, true, false) + 16) or 110;
        for _, item in ipairs(col.items or {}) do
            if item.type ~= 'separator' then
                local extra = (item.type == 'checkbox') and 28 or 12;
                local w = M.MeasureText(item.label or '', st.family, st.size, false, false) + extra;
                if w > maxW then maxW = w; end
            end
        end
        colWidths[cIdx] = math.max(125, maxW);
        totalColW = totalColW + colWidths[cIdx];
    end
    if #columns > 1 then totalColW = totalColW + ((#columns - 1) * 12); end

    local actionMinW = 145;
    for _, act in ipairs(actions) do
        if act.type ~= 'separator' then
            local w = M.MeasureText(act.label or '', st.family, st.size, act.selected == true, false) + 20;
            if w > actionMinW then actionMinW = w; end
        end
    end

    local totalW = math.max(actionMinW, totalColW) + (pad * 2);

    local actionsH = 0;
    for _, act in ipairs(actions) do
        actionsH = actionsH + ((act.type == 'separator') and 7 or rowH);
    end
    if #actions > 0 and #columns > 0 then actionsH = actionsH + 7; end

    local maxColH = 0;
    for _, col in ipairs(columns) do
        local ch = 0;
        if col.header then ch = ch + rowH + 3; end
        for _, item in ipairs(col.items or {}) do
            ch = ch + ((item.type == 'separator') and 7 or rowH);
        end
        if ch > maxColH then maxColH = ch; end
    end

    local totalH = (pad * 2) + actionsH + maxColH;

    local sw, sh = GetScreenBounds();
    local px = math.max(4, math.min(self.x, sw - totalW - 4));
    local py = math.max(4, math.min(self.y, sh - totalH - 4));
    self.w, self.h = totalW, totalH;
    self._drawX, self._drawY = px, py;
    SetOccluder(self.id, px, py, totalW, totalH);

    self.hitItems = {};
    self.surf:Begin(st);

    self.surf:Rect(px, py, totalW, totalH, theme.panelBgARGB);
    self.surf:Border(px, py, totalW, totalH, theme.borderARGB);

    local curY = py + pad;

    for _, act in ipairs(actions) do
        if act.type == 'separator' then
            self.surf:Rect(px + pad, curY + 3, totalW - (pad * 2), 1, theme.sepARGB);
            curY = curY + 7;
        else
            local rx, ry, rw, rh = px + 4, curY, totalW - 8, rowH;
            local hovered = PointInRect(self.mouseX, self.mouseY, rx, ry, rw, rh);
            if act.selected then
                self.surf:Rect(rx, ry, rw, rh, hovered and theme.titleHoverARGB or theme.titleBgARGB);
            elseif hovered then
                self.surf:Rect(rx, ry, rw, rh, theme.accentDimARGB);
            end
            local colARGB = act.color and M.ColorToARGB(act.color) or theme.textARGB;
            local txtStyle = act.selected and theme.boldStyle or st;
            self.surf:Text(px + pad + 2, ry + math.floor((rh - theme.lineH) / 2), act.label or '', colARGB, txtStyle);
            table.insert(self.hitItems, { x = rx, y = ry, w = rw, h = rh, closeOnClick = true, onClick = act.onClick });
            curY = curY + rowH;
        end
    end

    if #actions > 0 and #columns > 0 then
        self.surf:Rect(px + pad, curY + 3, totalW - (pad * 2), 1, theme.sepARGB);
        curY = curY + 7;
    end

    local colX = px + pad;
    for cIdx, col in ipairs(columns) do
        local cw = (#columns == 1) and (totalW - (pad * 2)) or colWidths[cIdx];
        local cy = curY;

        if col.header then
            self.surf:Text(colX + 2, cy + math.floor((rowH - theme.lineH) / 2), col.header, theme.textARGB, theme.boldStyle);
            cy = cy + rowH;
            self.surf:Rect(colX, cy + 1, cw, 1, theme.sepARGB);
            cy = cy + 3;
        end

        for _, item in ipairs(col.items or {}) do
            if item.type == 'separator' then
                self.surf:Rect(colX, cy + 3, cw, 1, theme.sepARGB);
                cy = cy + 7;
            elseif item.type == 'checkbox' then
                local rx, ry, rw, rh = colX - 2, cy, cw + 4, rowH;
                if PointInRect(self.mouseX, self.mouseY, rx, ry, rw, rh) then
                    self.surf:Rect(rx, ry, rw, rh, theme.accentDimARGB);
                end

                local bs = 12;
                local bx = colX + 2;
                local by = ry + math.floor((rh - bs) / 2);
                self.surf:Rect(bx, by, bs, bs, theme.fieldBgARGB);
                self.surf:Border(bx, by, bs, bs, theme.borderARGB);
                if item.checked then
                    self.surf:Rect(bx + 2, by + 2, bs - 4, bs - 4, theme.accentARGB);
                end

                self.surf:Text(bx + bs + 6, ry + math.floor((rh - theme.lineH) / 2), item.label or '', theme.textARGB);
                table.insert(self.hitItems, {
                    x = rx, y = ry, w = rw, h = rh, closeOnClick = false,
                    onClick = function() if item.onToggle then item.onToggle(not item.checked); end end
                });
                cy = cy + rowH;
            end
        end

        colX = colX + cw + 12;
    end

    self.surf:End();
end

function ContextMenuMT:HandleMouse(e)
    if not self.open then return false; end

    local mx, my = e.x or 0, e.y or 0;
    self.mouseX, self.mouseY = mx, my;

    local dx = self._drawX or self.x;
    local dy = self._drawY or self.y;
    local inside = PointInRect(mx, my, dx, dy, self.w, self.h);

    if e.message == WM_MOUSEMOVE then
        return inside;
    end

    if e.message == WM_LBUTTONDOWN or e.message == WM_LBUTTONDBLCLK then
        if inside then
            ConsumeLeftDown(e);
            for _, hit in ipairs(self.hitItems) do
                if PointInRect(mx, my, hit.x, hit.y, hit.w, hit.h) then
                    local cb = hit.onClick;
                    if hit.closeOnClick then self:Close(); end
                    if cb then cb(); end
                    return true;
                end
            end
            return true;
        else
            -- Clicking outside dismisses the menu and absorbs the dismiss click cleanly
            self:Close();
            ConsumeLeftDown(e);
            return true;
        end
    elseif e.message == WM_RBUTTONDOWN or e.message == WM_RBUTTONDBLCLK then
        if inside then
            ConsumeRightDown(e);
            return true;
        else
            self:Close();
            return false;
        end
    elseif e.message == WM_MOUSEWHEEL then
        if inside then
            e.blocked = true;
            return true;
        end
    end

    return false;
end

function ContextMenuMT:HandleKey(e)
    if not self.open then return false; end
    local isKeyUp = bit.band(e.lparam or 0, 0x80000000) ~= 0;
    if e.wparam == VK_ESCAPE then
        if not isKeyUp then self:Close(); end
        e.blocked = true;
        return true;
    end
    return false;
end

-- ============================================================================
-- Native Color Picker Sub-Popup (10x5 Color Grid + HSVA Sliders)
-- ============================================================================
local COLOR_GRID = nil;

local function GetColorGrid()
    if COLOR_GRID then return COLOR_GRID; end
    COLOR_GRID = {};

    local grays = {};
    for col = 0, 9 do
        local v = 1.0 - (col / 9.0);
        table.insert(grays, { v, v, v });
    end
    table.insert(COLOR_GRID, grays);

    local hues = { 0, 28, 50, 95, 140, 175, 200, 225, 275, 320 };
    local tiers = {
        { s = 0.45, v = 1.00 },
        { s = 0.90, v = 1.00 },
        { s = 0.90, v = 0.72 },
        { s = 0.85, v = 0.42 }
    };
    for _, tier in ipairs(tiers) do
        local row = {};
        for _, h in ipairs(hues) do
            local r, g, b = M.HsvToRgb(h, tier.s, tier.v);
            table.insert(row, { r, g, b });
        end
        table.insert(COLOR_GRID, row);
    end
    return COLOR_GRID;
end

local ColorPickerMT = {};
ColorPickerMT.__index = ColorPickerMT;

local function CreateColorPicker(id)
    return setmetatable({
        id = id .. '_cp',
        open = false,
        x = 300, y = 180, w = 276, h = 336,
        title = 'Color Picker',
        targetColor = nil,
        origColor = { 1, 1, 1, 1 },
        onChange = nil,
        hue = 0, sat = 0, val = 1, alpha = 1,
        surf = CreateOverlay(id .. '_cp'),
        mouseX = -1, mouseY = -1,
        dragging = false, dragOffsetX = 0, dragOffsetY = 0,
        activeSlider = nil,
        hits = {}
    }, ColorPickerMT);
end

function ColorPickerMT:Open(label, colorTable, x, y, onChange)
    self.title = 'Color: ' .. (label or 'Select');
    self.targetColor = colorTable;
    self.origColor = {
        colorTable[1] or 1, colorTable[2] or 1, colorTable[3] or 1, colorTable[4] or 1
    };
    self.onChange = onChange;
    self.hue, self.sat, self.val = M.RgbToHsv(self.origColor[1], self.origColor[2], self.origColor[3], 0);
    self.alpha = self.origColor[4];

    local sw, sh = GetScreenBounds();
    self.x = math.max(8, math.min(math.floor(x or 300), sw - self.w - 8));
    self.y = math.max(8, math.min(math.floor(y or 180), sh - self.h - 8));
    self.open = true;
    self.dragging = false;
    self.activeSlider = nil;
    if self.surf then self.surf:BringPrimsToFront(); end
end

function ColorPickerMT:Close()
    self.open = false;
    self.dragging = false;
    self.activeSlider = nil;
    self.hits = {};
    SetOccluder(self.id, nil);
    if self.surf then self.surf:HideAll(); end
end

function ColorPickerMT:Destroy()
    self:Close();
    if self.surf then
        self.surf:Destroy();
        self.surf = nil;
    end
end

function ColorPickerMT:ApplyHsva()
    if not self.targetColor then return; end
    local r, g, b = M.HsvToRgb(self.hue, self.sat, self.val);
    self.targetColor[1] = r;
    self.targetColor[2] = g;
    self.targetColor[3] = b;
    self.targetColor[4] = self.alpha;
    if self.onChange then self.onChange(self.targetColor); end
end

function ColorPickerMT:Draw(winSettings)
    if not self.open or not self.surf then return; end
    local fm = AshitaCore:GetFontManager();
    if not IsManagerVisible(fm) then
        self.surf:HideAll();
        SetOccluder(self.id, nil);
        return;
    end

    local theme = MakeMenuTheme(winSettings);
    local st = theme.style;
    local titleH = math.max(22, theme.lineH + 6);
    local pad = 10;

    local x, y, w, h = self.x, self.y, self.w, self.h;
    SetOccluder(self.id, x, y, w, h);

    self.hits = { sliders = {}, tiles = {}, closeBtn = nil, doneBtn = nil, origBtn = nil, titleBar = nil };
    self.surf:Begin(st);

    self.surf:Rect(x, y, w, h, theme.panelBgARGB);
    self.surf:Rect(x, y, w, titleH, theme.titleBgARGB);
    self.surf:Border(x, y, w, h, theme.borderARGB);

    local titleText = M.TruncateText(self.title, w - 34, st.family, st.size, true, false);
    self.surf:Text(x + 8, y + math.floor((titleH - theme.lineH) / 2), titleText, theme.textARGB, theme.boldStyle);
    self.hits.titleBar = { x = x, y = y, w = w - 24, h = titleH };

    local cx, cy, cw, ch = x + w - 22, y + 3, 18, titleH - 6;
    local closeHover = PointInRect(self.mouseX, self.mouseY, cx, cy, cw, ch);
    self.surf:Rect(cx, cy, cw, ch, closeHover and theme.accentARGB or theme.fieldBgARGB);
    local xw = M.MeasureText('X', st.family, st.size, true, false);
    self.surf:Text(cx + math.floor((cw - xw) / 2), cy + math.floor((ch - theme.lineH) / 2), 'X', theme.textARGB, theme.boldStyle);
    self.hits.closeBtn = { x = cx, y = cy, w = cw, h = ch };

    -- 1. 10x5 Color Grid
    local curY = y + titleH + pad;
    local grid = GetColorGrid();
    local tileW, tileH, gap = 23, 18, 3;
    local gridX = x + math.floor((w - (10 * tileW + 9 * gap)) / 2);

    for rIdx, row in ipairs(grid) do
        for cIdx, rgb in ipairs(row) do
            local tx = gridX + ((cIdx - 1) * (tileW + gap));
            local ty = curY + ((rIdx - 1) * (tileH + gap));
            if PointInRect(self.mouseX, self.mouseY, tx, ty, tileW, tileH) then
                self.surf:Rect(tx - 1, ty - 1, tileW + 2, tileH + 2, 0xFFFFFFFF);
            end
            self.surf:Rect(tx, ty, tileW, tileH, M.ColorToARGB({ rgb[1], rgb[2], rgb[3], 1.0 }));
            table.insert(self.hits.tiles, { x = tx, y = ty, w = tileW, h = tileH, rgb = rgb });
        end
    end

    curY = curY + (5 * (tileH + gap)) + 8;

    -- 2. HSVA Sliders
    local hr, hg, hb = M.HsvToRgb(self.hue, 1.0, 1.0);
    local cr, cg, cb = M.HsvToRgb(self.hue, self.sat, self.val);
    local sliderSpecs = {
        { key = 'hue',   label = 'H', ratio = self.hue / 360.0, text = string.format('%d', math.floor(self.hue + 0.5)),          fill = M.ColorToARGB({ hr, hg, hb, 1.0 }) },
        { key = 'sat',   label = 'S', ratio = self.sat,         text = string.format('%d%%', math.floor(self.sat * 100 + 0.5)),  fill = M.ColorToARGB({ cr, cg, cb, 1.0 }) },
        { key = 'val',   label = 'V', ratio = self.val,         text = string.format('%d%%', math.floor(self.val * 100 + 0.5)),  fill = M.ColorToARGB({ self.val, self.val, self.val, 1.0 }) },
        { key = 'alpha', label = 'A', ratio = self.alpha,       text = string.format('%d%%', math.floor(self.alpha * 100 + 0.5)), fill = M.ColorToARGB({ cr, cg, cb, math.max(0.25, self.alpha) }) }
    };

    local sRowH = 24;
    local trackX = x + pad + 20;
    local trackW = w - (pad * 2) - 66;
    local trackH = 14;

    for _, sp in ipairs(sliderSpecs) do
        local ty = curY + math.floor((sRowH - theme.lineH) / 2);
        self.surf:Text(x + pad, ty, sp.label, theme.textARGB, theme.boldStyle);

        local trackY = curY + math.floor((sRowH - trackH) / 2);
        self.surf:Rect(trackX, trackY, trackW, trackH, theme.trackBgARGB);
        local fillW = math.floor(trackW * math.max(0, math.min(1, sp.ratio)) + 0.5);
        if fillW > 0 then self.surf:Rect(trackX, trackY, fillW, trackH, sp.fill); end
        local thumbX = trackX + math.max(0, math.min(trackW - 6, fillW - 3));
        self.surf:Rect(thumbX, trackY - 2, 6, trackH + 4, 0xFFFFFFFF);

        self.surf:Text(trackX + trackW + 6, ty, sp.text, theme.textARGB);
        table.insert(self.hits.sliders, { key = sp.key, x = trackX, y = curY, w = trackW, h = sRowH });
        curY = curY + sRowH;
    end

    curY = curY + 8;

    -- 3. Preview (Original vs New), Hex Readout & Done Button
    local prevH, swW = 26, 34;
    self.surf:Rect(x + pad, curY, swW, prevH, M.ColorToARGB(self.origColor));
    self.surf:Border(x + pad, curY, swW, prevH, theme.borderARGB);
    self.hits.origBtn = { x = x + pad, y = curY, w = swW, h = prevH };

    local newX = x + pad + swW + 4;
    self.surf:Rect(newX, curY, swW, prevH, M.ColorToARGB({ cr, cg, cb, self.alpha }));
    self.surf:Border(newX, curY, swW, prevH, 0xFFFFFFFF);

    self.surf:Text(newX + swW + 8, curY + math.floor((prevH - theme.lineH) / 2), M.ColorToHex({ cr, cg, cb, self.alpha }), theme.textARGB);

    local doneW = 58;
    local doneX = x + w - pad - doneW;
    local doneHover = PointInRect(self.mouseX, self.mouseY, doneX, curY, doneW, prevH);
    self.surf:Rect(doneX, curY, doneW, prevH, doneHover and theme.titleHoverARGB or theme.titleBgARGB);
    local dw = M.MeasureText('Done', st.family, st.size, false, false);
    self.surf:Text(doneX + math.floor((doneW - dw) / 2), curY + math.floor((prevH - theme.lineH) / 2), 'Done', theme.textARGB);
    self.hits.doneBtn = { x = doneX, y = curY, w = doneW, h = prevH };

    self.surf:Text(x + pad, curY + prevH + 4, 'Click left swatch to revert', theme.mutedTextARGB);
    self.surf:End();
end

function ColorPickerMT:UpdateSliderFromX(key, mx)
    for _, sl in ipairs(self.hits.sliders) do
        if sl.key == key then
            local ratio = math.max(0, math.min(1, (mx - sl.x) / math.max(1, sl.w)));
            if key == 'hue' then self.hue = ratio * 360.0;
            elseif key == 'sat' then self.sat = ratio;
            elseif key == 'val' then self.val = ratio;
            elseif key == 'alpha' then self.alpha = ratio; end
            self:ApplyHsva();
            return;
        end
    end
end

function ColorPickerMT:HandleMouse(e)
    if not self.open then return false; end
    local mx, my = e.x or 0, e.y or 0;
    self.mouseX, self.mouseY = mx, my;

    if e.message == WM_LBUTTONUP then
        if self.dragging or self.activeSlider then
            self.dragging = false;
            self.activeSlider = nil;
            M._leftOwned = false;
            e.blocked = true;
            return true;
        end
        return false;
    end

    if e.message == WM_MOUSEMOVE then
        if self.dragging then
            local sw, sh = GetScreenBounds();
            self.x = math.max(0, math.min(sw - self.w, mx - self.dragOffsetX));
            self.y = math.max(0, math.min(sh - self.h, my - self.dragOffsetY));
            e.blocked = true;
            return true;
        elseif self.activeSlider then
            self:UpdateSliderFromX(self.activeSlider, mx);
            e.blocked = true;
            return true;
        end
        return PointInRect(mx, my, self.x, self.y, self.w, self.h);
    end

    local inside = PointInRect(mx, my, self.x, self.y, self.w, self.h);

    if e.message == WM_LBUTTONDOWN or e.message == WM_LBUTTONDBLCLK then
        if not inside then
            self:Close();
            return false;
        end
        ConsumeLeftDown(e);

        local h = self.hits;
        if h.closeBtn and PointInRect(mx, my, h.closeBtn.x, h.closeBtn.y, h.closeBtn.w, h.closeBtn.h) then
            self:Close();
            return true;
        end
        if h.doneBtn and PointInRect(mx, my, h.doneBtn.x, h.doneBtn.y, h.doneBtn.w, h.doneBtn.h) then
            self:Close();
            return true;
        end
        if h.origBtn and PointInRect(mx, my, h.origBtn.x, h.origBtn.y, h.origBtn.w, h.origBtn.h) then
            self.hue, self.sat, self.val = M.RgbToHsv(self.origColor[1], self.origColor[2], self.origColor[3], self.hue);
            self.alpha = self.origColor[4];
            self:ApplyHsva();
            return true;
        end
        if h.titleBar and PointInRect(mx, my, h.titleBar.x, h.titleBar.y, h.titleBar.w, h.titleBar.h) then
            self.dragging = true;
            self.dragOffsetX = mx - self.x;
            self.dragOffsetY = my - self.y;
            return true;
        end
        for _, tile in ipairs(h.tiles or {}) do
            if PointInRect(mx, my, tile.x, tile.y, tile.w, tile.h) then
                self.hue, self.sat, self.val = M.RgbToHsv(tile.rgb[1], tile.rgb[2], tile.rgb[3], self.hue);
                self:ApplyHsva();
                return true;
            end
        end
        for _, sl in ipairs(h.sliders or {}) do
            if PointInRect(mx, my, sl.x - 4, sl.y, sl.w + 8, sl.h) then
                self.activeSlider = sl.key;
                self:UpdateSliderFromX(sl.key, mx);
                return true;
            end
        end
        return true;
    elseif e.message == WM_RBUTTONDOWN or e.message == WM_RBUTTONDBLCLK then
        if inside then
            ConsumeRightDown(e);
            return true;
        end
    elseif e.message == WM_MOUSEWHEEL then
        if inside then
            e.blocked = true;
            return true;
        end
    end

    return false;
end

function ColorPickerMT:HandleKey(e)
    if not self.open then return false; end
    local isKeyUp = bit.band(e.lparam or 0, 0x80000000) ~= 0;
    if e.wparam == VK_ESCAPE then
        if not isKeyUp then self:Close(); end
        e.blocked = true;
        return true;
    end
    return false;
end

-- ============================================================================
-- Native Searchable Windows Font Dropdown Sub-Popup
-- ============================================================================
local FontDropdownMT = {};
FontDropdownMT.__index = FontDropdownMT;

local function CreateFontDropdown(id)
    return setmetatable({
        id = id .. '_fd',
        open = false,
        x = 200, y = 200, w = 240, h = 236,
        currentFont = 'Segoe UI',
        filter = '',
        onSelect = nil,
        scrollOffset = 0, maxScroll = 0, scrolling = false,
        surf = CreateOverlay(id .. '_fd'),
        mouseX = -1, mouseY = -1,
        hits = {}, trackRect = nil
    }, FontDropdownMT);
end

function FontDropdownMT:Open(currentFont, x, y, w, onSelect)
    self.currentFont = currentFont or 'Segoe UI';
    self.filter = '';
    self.onSelect = onSelect;
    self.scrollOffset = 0;
    self.maxScroll = 0;
    self.scrolling = false;

    local sw, sh = GetScreenBounds();
    self.w = math.max(200, math.floor(w or 240));
    self.h = 236;
    self.x = math.max(8, math.min(math.floor(x or 200), sw - self.w - 8));
    self.y = math.max(8, math.min(math.floor(y or 200), sh - self.h - 8));
    self.open = true;
    if self.surf then self.surf:BringPrimsToFront(); end
end

function FontDropdownMT:Close()
    self.open = false;
    self.scrolling = false;
    self.hits = {};
    SetOccluder(self.id, nil);
    if self.surf then self.surf:HideAll(); end
end

function FontDropdownMT:Destroy()
    self:Close();
    if self.surf then
        self.surf:Destroy();
        self.surf = nil;
    end
end

function FontDropdownMT:Draw(winSettings)
    if not self.open or not self.surf then return; end
    local fm = AshitaCore:GetFontManager();
    if not IsManagerVisible(fm) then
        self.surf:HideAll();
        SetOccluder(self.id, nil);
        return;
    end

    local theme = MakeMenuTheme(winSettings);
    local st = theme.style;
    local x, y, w, h = self.x, self.y, self.w, self.h;
    SetOccluder(self.id, x, y, w, h);

    local pad = 6;
    local filterH = math.max(22, theme.lineH + 4);
    local rowH = math.max(20, theme.lineH + 3);

    local allFonts = M.GetInstalledFonts();
    local filterLower = self.filter:lower();
    local filtered = {};
    for _, fName in ipairs(allFonts) do
        if filterLower == '' or fName:lower():find(filterLower, 1, true) then
            table.insert(filtered, fName);
        end
    end

    local listY = y + pad + filterH + 6;
    local listH = (y + h - pad) - listY;
    local visCount = math.max(1, math.floor(listH / rowH));
    self.maxScroll = math.max(0, #filtered - visCount);
    if self.scrollOffset > self.maxScroll then self.scrollOffset = self.maxScroll; end
    if self.scrollOffset < 0 then self.scrollOffset = 0; end

    self.hits = {};
    self.trackRect = nil;
    self.surf:Begin(st);

    self.surf:Rect(x, y, w, h, theme.panelBgARGB);
    self.surf:Border(x, y, w, h, theme.borderARGB);

    self.surf:Rect(x + pad, y + pad, w - (pad * 2), filterH, theme.fieldBgARGB);
    self.surf:Border(x + pad, y + pad, w - (pad * 2), filterH, theme.accentARGB);
    local fText = (#self.filter > 0) and ('Filter: ' .. self.filter .. '_') or 'Type to filter...';
    local fCol = (#self.filter > 0) and theme.textARGB or theme.mutedTextARGB;
    fText = M.TruncateText(fText, w - (pad * 2) - 10, st.family, st.size, false, false);
    self.surf:Text(x + pad + 5, y + pad + math.floor((filterH - theme.lineH) / 2), fText, fCol);

    local showScroll = self.maxScroll > 0;
    local sbW = 8;
    local itemW = w - (pad * 2) - (showScroll and (sbW + 4) or 0);

    local startIdx = self.scrollOffset + 1;
    local endIdx = math.min(#filtered, self.scrollOffset + visCount);
    for i = startIdx, endIdx do
        local fName = filtered[i];
        local ry = listY + ((i - startIdx) * rowH);
        local isSelected = (fName:lower() == self.currentFont:lower());
        local hovered = PointInRect(self.mouseX, self.mouseY, x + pad, ry, itemW, rowH);

        if isSelected then
            self.surf:Rect(x + pad, ry, itemW, rowH, theme.titleBgARGB);
        elseif hovered then
            self.surf:Rect(x + pad, ry, itemW, rowH, theme.accentDimARGB);
        end

        local disp = M.TruncateText(fName, itemW - 10, st.family, st.size, isSelected, false);
        self.surf:Text(x + pad + 5, ry + math.floor((rowH - theme.lineH) / 2), disp, theme.textARGB, isSelected and theme.boldStyle or st);
        table.insert(self.hits, { x = x + pad, y = ry, w = itemW, h = rowH, font = fName });
    end

    if #filtered == 0 then
        self.surf:Text(x + pad + 5, listY + 4, 'No matching fonts', theme.mutedTextARGB);
    end

    if showScroll then
        local tx = x + w - pad - sbW;
        local thumbH = math.max(18, math.floor(listH * (visCount / math.max(1, #filtered))));
        local ratio = (self.maxScroll > 0) and (self.scrollOffset / self.maxScroll) or 0;
        local ty = listY + math.floor((listH - thumbH) * ratio);
        self.trackRect = { x = tx, y = listY, w = sbW, h = listH };
        self.surf:Rect(tx, listY, sbW, listH, theme.trackBgARGB);
        self.surf:Rect(tx, ty, sbW, thumbH, theme.accentARGB);
    end

    self.surf:End();
end

function FontDropdownMT:HandleMouse(e)
    if not self.open then return false; end
    local mx, my = e.x or 0, e.y or 0;
    self.mouseX, self.mouseY = mx, my;

    if e.message == WM_LBUTTONUP then
        if self.scrolling then
            self.scrolling = false;
            M._leftOwned = false;
            e.blocked = true;
            return true;
        end
        return false;
    end

    if e.message == WM_MOUSEMOVE then
        if self.scrolling and self.trackRect and self.maxScroll > 0 then
            local ratio = math.max(0, math.min(1, (my - self.trackRect.y) / math.max(1, self.trackRect.h)));
            self.scrollOffset = math.floor(ratio * self.maxScroll + 0.5);
            e.blocked = true;
            return true;
        end
        return PointInRect(mx, my, self.x, self.y, self.w, self.h);
    end

    local inside = PointInRect(mx, my, self.x, self.y, self.w, self.h);

    if e.message == WM_MOUSEWHEEL then
        if inside and self.maxScroll > 0 then
            local delta = e.delta or 0;
            if delta > 0 then self.scrollOffset = math.max(0, self.scrollOffset - 3);
            elseif delta < 0 then self.scrollOffset = math.min(self.maxScroll, self.scrollOffset + 3); end
            e.blocked = true;
            return true;
        end
        return inside;
    end

    if e.message == WM_LBUTTONDOWN or e.message == WM_LBUTTONDBLCLK then
        if not inside then
            self:Close();
            return false;
        end
        ConsumeLeftDown(e);

        if self.trackRect and self.maxScroll > 0 and PointInRect(mx, my, self.trackRect.x - 2, self.trackRect.y, self.trackRect.w + 4, self.trackRect.h) then
            self.scrolling = true;
            local ratio = math.max(0, math.min(1, (my - self.trackRect.y) / math.max(1, self.trackRect.h)));
            self.scrollOffset = math.floor(ratio * self.maxScroll + 0.5);
            return true;
        end
        for _, hit in ipairs(self.hits) do
            if PointInRect(mx, my, hit.x, hit.y, hit.w, hit.h) then
                local cb = self.onSelect;
                local chosen = hit.font;
                self:Close();
                if cb then cb(chosen); end
                return true;
            end
        end
        return true;
    elseif e.message == WM_RBUTTONDOWN or e.message == WM_RBUTTONDBLCLK then
        if inside then
            ConsumeRightDown(e);
            return true;
        else
            self:Close();
            return false;
        end
    end

    return false;
end

function FontDropdownMT:HandleKey(e)
    if not self.open then return false; end
    local vk = e.wparam or 0;
    local isKeyUp = bit.band(e.lparam or 0, 0x80000000) ~= 0;

    if vk == VK_ESCAPE then
        if not isKeyUp then self:Close(); end
        e.blocked = true;
        return true;
    elseif vk == VK_BACK then
        if not isKeyUp and #self.filter > 0 then
            self.filter = self.filter:sub(1, #self.filter - 1);
            self.scrollOffset = 0;
        end
        e.blocked = true;
        return true;
    elseif (vk >= 0x41 and vk <= 0x5A) or (vk >= 0x30 and vk <= 0x39) or vk == 0x20 or vk == 0xBD then
        if not isKeyUp and #self.filter < 24 then
            local ch = (vk == 0xBD) and '-' or string.char(vk):lower();
            self.filter = self.filter .. ch;
            self.scrollOffset = 0;
        end
        e.blocked = true;
        return true;
    end

    return false;
end

-- ============================================================================
-- Native Settings Window (Tabs, Scrollable Widgets, Save Footer, Sub-Popups)
-- ============================================================================
local SettingsWinMT = {};
SettingsWinMT.__index = SettingsWinMT;

function M.CreateSettingsWindow(id, title, onSaveNow)
    local sw, sh = GetScreenBounds();
    local w, h = 430, 490;
    return setmetatable({
        id = id .. '_cfg',
        title = title,
        onSaveNow = onSaveNow,
        open = false,
        x = math.max(20, math.floor((sw - w) / 2)),
        y = math.max(20, math.floor((sh - h) / 2)),
        w = w, h = h,
        minW = 340, minH = 260,
        maxW = 900, maxH = 900,
        activeTab = 1,
        scrollOffset = 0, maxScroll = 0,
        surf = CreateOverlay(id .. '_cfg'),
        colorPicker = CreateColorPicker(id),
        fontDropdown = CreateFontDropdown(id),
        mouseX = -1, mouseY = -1,
        dragging = false, dragOffsetX = 0, dragOffsetY = 0,
        resizing = false, resizeStartX = 0, resizeStartY = 0, resizeStartW = w, resizeStartH = h,
        scrolling = false,
        activeSlider = nil,
        hits = {}
    }, SettingsWinMT);
end

function SettingsWinMT:IsOpen() return self.open; end

function SettingsWinMT:Open()
    self.open = true;
    self.scrollOffset = 0;
    self.dragging = false;
    self.resizing = false;
    self.scrolling = false;
    self.activeSlider = nil;
    if self.surf then self.surf:BringPrimsToFront(); end
end

function SettingsWinMT:Close()
    self.open = false;
    self.dragging = false;
    self.resizing = false;
    self.scrolling = false;
    self.activeSlider = nil;
    self.colorPicker:Close();
    self.fontDropdown:Close();
    SetOccluder(self.id, nil);
    if self.surf then self.surf:HideAll(); end
end

function SettingsWinMT:Destroy()
    self:Close();
    self.colorPicker:Destroy();
    self.fontDropdown:Destroy();
    if self.surf then
        self.surf:Destroy();
        self.surf = nil;
    end
end

local BuilderMT = {};
BuilderMT.__index = BuilderMT;

local function CreateBuilder()
    return setmetatable({ items = {} }, BuilderMT);
end

function BuilderMT:Header(text) table.insert(self.items, { type = 'header', text = text }); end
function BuilderMT:Note(text) table.insert(self.items, { type = 'note', text = text }); end
function BuilderMT:Separator() table.insert(self.items, { type = 'separator' }); end
function BuilderMT:Checkbox(label, checked, onToggle)
    table.insert(self.items, { type = 'checkbox', label = label, checked = checked == true, onToggle = onToggle });
end
function BuilderMT:CheckboxPair(label1, checked1, onToggle1, label2, checked2, onToggle2)
    table.insert(self.items, {
        type = 'checkbox_pair',
        label1 = label1, checked1 = checked1 == true, onToggle1 = onToggle1,
        label2 = label2, checked2 = checked2 == true, onToggle2 = onToggle2
    });
end
function BuilderMT:SliderFloat(id, label, value, minVal, maxVal, fmt, onChange)
    table.insert(self.items, {
        type = 'slider', isInt = false, id = id, label = label,
        value = value or minVal, min = minVal, max = maxVal,
        fmt = fmt or '%.2f', onChange = onChange
    });
end
function BuilderMT:SliderInt(id, label, value, minVal, maxVal, fmt, onChange)
    table.insert(self.items, {
        type = 'slider', isInt = true, id = id, label = label,
        value = value or minVal, min = minVal, max = maxVal,
        fmt = fmt or '%d', onChange = onChange
    });
end
function BuilderMT:ColorRow(label, colorTable, onChange)
    table.insert(self.items, { type = 'color', label = label, color = colorTable, onChange = onChange });
end
function BuilderMT:ChannelColorRow(label, checked, onToggle, colorTable, onColorChange)
    table.insert(self.items, {
        type = 'channel_color', label = label,
        checked = checked == true, onToggle = onToggle,
        color = colorTable, onColorChange = onColorChange
    });
end
function BuilderMT:FontPicker(label, family, onSelect)
    table.insert(self.items, { type = 'font_picker', label = label, family = family, onSelect = onSelect });
end

function BuilderMT:BuildAppearanceTab(winSettings, onSave)
    M.NormalizeTypography(winSettings);
    local function dirty() if onSave then onSave(); end end

    self:Header('Window');
    self:Checkbox('Show Title Bar', winSettings.showTitleBar ~= false, function(v)
        winSettings.showTitleBar = v; dirty();
    end);

    self:Header('Typography');
    self:FontPicker('Font Family', winSettings.fontFamily, function(f)
        winSettings.fontFamily = f; dirty();
    end);
    self:SliderInt('fontSize', 'Font Size', winSettings.fontSize, 8, 36, '%d pt', function(v)
        winSettings.fontSize = v; dirty();
    end);
    self:CheckboxPair('Bold', winSettings.fontBold, function(v)
        winSettings.fontBold = v; dirty();
    end, 'Italic', winSettings.fontItalic, function(v)
        winSettings.fontItalic = v; dirty();
    end);
    self:Checkbox('Text Outline', winSettings.outlineEnabled, function(v)
        winSettings.outlineEnabled = v; dirty();
    end);
    if winSettings.outlineEnabled then
        self:ColorRow('Outline Color', winSettings.outlineColor, dirty);
    end
    self:Checkbox('Drop Shadow', winSettings.shadowEnabled, function(v)
        winSettings.shadowEnabled = v; dirty();
    end);
    if winSettings.shadowEnabled then
        self:SliderInt('shadowX', 'Shadow X Offset', winSettings.shadowOffsetX, -6, 6, '%d px', function(v)
            winSettings.shadowOffsetX = v; dirty();
        end);
        self:SliderInt('shadowY', 'Shadow Y Offset', winSettings.shadowOffsetY, -6, 6, '%d px', function(v)
            winSettings.shadowOffsetY = v; dirty();
        end);
        self:ColorRow('Shadow Color', winSettings.shadowColor, dirty);
    end

    self:Header('Transparency');
    self:SliderFloat('aTitle', 'Title Bar', winSettings.titleBarColor[4], 0.0, 1.0, '%.2f', function(v)
        winSettings.titleBarColor[4] = v; dirty();
    end);
    self:SliderFloat('aAccent', 'Accent', winSettings.accentColor[4], 0.0, 1.0, '%.2f', function(v)
        winSettings.accentColor[4] = v; dirty();
    end);
    self:SliderFloat('aWindow', 'Window', winSettings.bgColor[4], 0.0, 1.0, '%.2f', function(v)
        winSettings.bgColor[4] = v; dirty();
    end);
    self:SliderFloat('aInner', 'Inner', winSettings.innerBgColor[4], 0.0, 1.0, '%.2f', function(v)
        winSettings.innerBgColor[4] = v; dirty();
    end);
    self:SliderFloat('aText', 'System Text', winSettings.systemTextColor[4], 0.0, 1.0, '%.2f', function(v)
        winSettings.systemTextColor[4] = v; dirty();
    end);

    self:Header('Colors');
    self:ColorRow('Title Bar', winSettings.titleBarColor, dirty);
    self:ColorRow('Accent', winSettings.accentColor, dirty);
    self:ColorRow('Window', winSettings.bgColor, dirty);
    self:ColorRow('Inner', winSettings.innerBgColor, dirty);
    self:ColorRow('System Text', winSettings.systemTextColor, dirty);
end

function SettingsWinMT:Draw(settings, tabs)
    if not self.open or not self.surf then return; end
    local fm = AshitaCore:GetFontManager();
    if not IsManagerVisible(fm) then
        self.surf:HideAll();
        SetOccluder(self.id, nil);
        if self.colorPicker.open and self.colorPicker.surf then self.colorPicker.surf:HideAll(); end
        if self.fontDropdown.open and self.fontDropdown.surf then self.fontDropdown.surf:HideAll(); end
        return;
    end

    local ws = settings.window;
    local theme = MakeMenuTheme(ws);
    local st = theme.style;
    local x, y, w, h = self.x, self.y, self.w, self.h;
    SetOccluder(self.id, x, y, w, h);

    -- Draw active sub-popup first to register its occluder rect for Settings text clipping,
    -- while its primitives still render on top because sub-popups were created after Settings.
    local cpOpen = self.colorPicker.open;
    local fdOpen = self.fontDropdown.open;
    local subOpen = cpOpen or fdOpen;
    if cpOpen then self.colorPicker:Draw(ws); end
    if fdOpen then self.fontDropdown:Draw(ws); end

    local pad = 10;
    local titleH = math.max(24, theme.lineH + 8);
    local tabH = math.max(24, theme.lineH + 6);
    local footerH = 38;
    local rowH = math.max(24, theme.lineH + 6);

    if self.activeTab > #tabs then self.activeTab = 1; end

    self.hits = {
        titleBar = { x = x, y = y, w = w - 28, h = titleH },
        closeBtn = nil, saveBtn = nil,
        tabs = {}, buttons = {}, sliders = {}, trackRect = nil
    };

    local clipFn = nil;
    if subOpen then
        clipFn = function(tx, ty, tw, th)
            if cpOpen and RectsOverlap(tx, ty, tw, th, self.colorPicker.x, self.colorPicker.y, self.colorPicker.w, self.colorPicker.h) then
                return true;
            end
            if fdOpen and RectsOverlap(tx, ty, tw, th, self.fontDropdown.x, self.fontDropdown.y, self.fontDropdown.w, self.fontDropdown.h) then
                return true;
            end
            return false;
        end;
    end

    self.surf:Begin(st, clipFn);

    self.surf:Rect(x, y, w, h, theme.panelBgARGB);
    self.surf:Rect(x, y, w, titleH, theme.titleBgARGB);
    self.surf:Border(x, y, w, h, theme.borderARGB);

    self.surf:Text(x + 10, y + math.floor((titleH - theme.lineH) / 2), self.title, theme.textARGB, theme.boldStyle);

    local cx, cy, cw, ch = x + w - 24, y + 4, 18, titleH - 8;
    local closeHover = (not subOpen) and PointInRect(self.mouseX, self.mouseY, cx, cy, cw, ch);
    self.surf:Rect(cx, cy, cw, ch, closeHover and theme.accentARGB or theme.fieldBgARGB);
    local xw = M.MeasureText('X', st.family, st.size, true, false);
    self.surf:Text(cx + math.floor((cw - xw) / 2), cy + math.floor((ch - theme.lineH) / 2), 'X', theme.textARGB, theme.boldStyle);
    self.hits.closeBtn = { x = cx, y = cy, w = cw, h = ch };

    -- Horizontal Tab Bar
    local tabY = y + titleH + 6;
    local tabX = x + pad;
    for tIdx, tab in ipairs(tabs) do
        local tw = M.MeasureText(tab.label, st.family, st.size, tIdx == self.activeTab, false) + 18;
        local active = (tIdx == self.activeTab);
        local hover = (not subOpen) and PointInRect(self.mouseX, self.mouseY, tabX, tabY, tw, tabH);
        local bg = active and theme.titleBgARGB or (hover and theme.fieldHoverARGB or theme.fieldBgARGB);
        self.surf:Rect(tabX, tabY, tw, tabH, bg);
        if active then self.surf:Rect(tabX, tabY + tabH - 2, tw, 2, theme.accentARGB); end
        self.surf:Text(tabX + 9, tabY + math.floor((tabH - theme.lineH) / 2), tab.label, theme.textARGB, active and theme.boldStyle or st);
        table.insert(self.hits.tabs, { idx = tIdx, x = tabX, y = tabY, w = tw, h = tabH });
        tabX = tabX + tw + 4;
    end

    -- Content Inner Box
    local bodyX = x + pad;
    local bodyY = tabY + tabH + 4;
    local bodyW = w - (pad * 2);
    local bodyH = (y + h - footerH) - bodyY;
    self.surf:Rect(bodyX, bodyY, bodyW, bodyH, theme.innerBgARGB);
    self.surf:Border(bodyX, bodyY, bodyW, bodyH, theme.sepARGB);

    local builder = CreateBuilder();
    if tabs[self.activeTab] and tabs[self.activeTab].build then
        tabs[self.activeTab].build(builder, settings);
    end

    local innerPad = 8;
    local sbW = 8;
    local flatItems = {};
    local contentW = bodyW - (innerPad * 2) - (sbW + 6);
    for _, it in ipairs(builder.items) do
        if it.type == 'note' then
            local wrapped = M.WrapText(it.text or '', contentW, st.family, st.size, false, false);
            for _, ln in ipairs(wrapped) do
                table.insert(flatItems, { type = 'note_line', text = ln });
            end
        else
            table.insert(flatItems, it);
        end
    end

    local visCount = math.max(1, math.floor((bodyH - (innerPad * 2)) / rowH));
    self.maxScroll = math.max(0, #flatItems - visCount);
    if self.scrollOffset > self.maxScroll then self.scrollOffset = self.maxScroll; end
    if self.scrollOffset < 0 then self.scrollOffset = 0; end

    local startIdx = self.scrollOffset + 1;
    local endIdx = math.min(#flatItems, self.scrollOffset + visCount);
    local labelColW = 140;
    local ctrlX = bodyX + innerPad + labelColW;
    local ctrlW = math.max(100, contentW - labelColW);

    for i = startIdx, endIdx do
        local it = flatItems[i];
        local ry = bodyY + innerPad + ((i - startIdx) * rowH);
        local rx = bodyX + innerPad;
        local ty = ry + math.floor((rowH - theme.lineH) / 2);

        if it.type == 'header' then
            self.surf:Text(rx, ty, it.text or '', theme.textARGB, theme.boldStyle);
            self.surf:Rect(rx, ry + rowH - 2, contentW, 1, theme.sepARGB);

        elseif it.type == 'note_line' then
            self.surf:Text(rx, ty, it.text or '', theme.mutedTextARGB);

        elseif it.type == 'separator' then
            self.surf:Rect(rx, ry + math.floor(rowH / 2), contentW, 1, theme.sepARGB);

        elseif it.type == 'checkbox' then
            if (not subOpen) and PointInRect(self.mouseX, self.mouseY, rx - 2, ry, contentW + 4, rowH) then
                self.surf:Rect(rx - 2, ry, contentW + 4, rowH, theme.accentDimARGB);
            end
            local bs = 13;
            local by = ry + math.floor((rowH - bs) / 2);
            self.surf:Rect(rx, by, bs, bs, theme.fieldBgARGB);
            self.surf:Border(rx, by, bs, bs, theme.borderARGB);
            if it.checked then self.surf:Rect(rx + 2, by + 2, bs - 4, bs - 4, theme.accentARGB); end
            self.surf:Text(rx + bs + 8, ty, it.label or '', theme.textARGB);
            table.insert(self.hits.buttons, {
                x = rx - 2, y = ry, w = contentW + 4, h = rowH,
                onClick = function() if it.onToggle then it.onToggle(not it.checked); end end
            });

        elseif it.type == 'checkbox_pair' then
            local halfW = math.floor(contentW / 2) - 4;
            local pair = {
                { x = rx,             w = halfW, label = it.label1, checked = it.checked1, onToggle = it.onToggle1 },
                { x = rx + halfW + 8, w = halfW, label = it.label2, checked = it.checked2, onToggle = it.onToggle2 }
            };
            local bs = 13;
            local by = ry + math.floor((rowH - bs) / 2);
            for _, p in ipairs(pair) do
                if (not subOpen) and PointInRect(self.mouseX, self.mouseY, p.x - 2, ry, p.w + 4, rowH) then
                    self.surf:Rect(p.x - 2, ry, p.w + 4, rowH, theme.accentDimARGB);
                end
                self.surf:Rect(p.x, by, bs, bs, theme.fieldBgARGB);
                self.surf:Border(p.x, by, bs, bs, theme.borderARGB);
                if p.checked then self.surf:Rect(p.x + 2, by + 2, bs - 4, bs - 4, theme.accentARGB); end
                self.surf:Text(p.x + bs + 8, ty, p.label or '', theme.textARGB);
                table.insert(self.hits.buttons, {
                    x = p.x - 2, y = ry, w = p.w + 4, h = rowH,
                    onClick = function() if p.onToggle then p.onToggle(not p.checked); end end
                });
            end

        elseif it.type == 'slider' then
            local lbl = M.TruncateText(it.label or '', labelColW - 6, st.family, st.size, false, false);
            self.surf:Text(rx, ty, lbl, theme.textARGB);

            local valW = 48;
            local trackW = math.max(50, ctrlW - valW - 6);
            local trackH = 12;
            local trackY = ry + math.floor((rowH - trackH) / 2);
            local span = math.max(0.0001, it.max - it.min);
            local ratio = math.max(0, math.min(1, (it.value - it.min) / span));
            local fillW = math.floor(trackW * ratio + 0.5);

            self.surf:Rect(ctrlX, trackY, trackW, trackH, theme.trackBgARGB);
            if fillW > 0 then self.surf:Rect(ctrlX, trackY, fillW, trackH, theme.accentARGB); end
            local thumbX = ctrlX + math.max(0, math.min(trackW - 6, fillW - 3));
            self.surf:Rect(thumbX, trackY - 2, 6, trackH + 4, 0xFFFFFFFF);

            self.surf:Text(ctrlX + trackW + 6, ty, string.format(it.fmt, it.value), theme.textARGB);
            table.insert(self.hits.sliders, {
                id = it.id, x = ctrlX, y = ry, w = trackW, h = rowH,
                min = it.min, max = it.max, isInt = it.isInt, onChange = it.onChange
            });

        elseif it.type == 'color' then
            local lbl = M.TruncateText(it.label or '', labelColW - 6, st.family, st.size, false, false);
            self.surf:Text(rx, ty, lbl, theme.textARGB);

            local swW, swH = 44, rowH - 6;
            local swY = ry + 3;
            local hovered = (not subOpen) and PointInRect(self.mouseX, self.mouseY, ctrlX, swY, ctrlW, swH);
            self.surf:Rect(ctrlX, swY, swW, swH, M.ColorToARGB(it.color));
            self.surf:Border(ctrlX, swY, swW, swH, hovered and 0xFFFFFFFF or theme.borderARGB);

            local alphaPct = math.floor(((it.color and it.color[4]) or 1.0) * 100 + 0.5);
            local infoStr = string.format('%s  (%d%%)', M.ColorToHex(it.color), alphaPct);
            self.surf:Text(ctrlX + swW + 8, ty, infoStr, hovered and theme.textARGB or theme.mutedTextARGB);

            table.insert(self.hits.buttons, {
                x = ctrlX, y = ry, w = ctrlW, h = rowH,
                onClick = function()
                    self.fontDropdown:Close();
                    self.colorPicker:Open(it.label, it.color, self.x + self.w + 8, ry - 40, it.onChange);
                end
            });

        elseif it.type == 'channel_color' then
            local bs = 13;
            local by = ry + math.floor((rowH - bs) / 2);
            if (not subOpen) and PointInRect(self.mouseX, self.mouseY, rx - 2, ry, bs + 6, rowH) then
                self.surf:Rect(rx - 2, ry, bs + 6, rowH, theme.accentDimARGB);
            end
            self.surf:Rect(rx, by, bs, bs, theme.fieldBgARGB);
            self.surf:Border(rx, by, bs, bs, theme.borderARGB);
            if it.checked then self.surf:Rect(rx + 2, by + 2, bs - 4, bs - 4, theme.accentARGB); end
            table.insert(self.hits.buttons, {
                x = rx - 2, y = ry, w = bs + 6, h = rowH,
                onClick = function() if it.onToggle then it.onToggle(not it.checked); end end
            });

            local swX = rx + bs + 10;
            local swW, swH = 34, rowH - 6;
            local swY = ry + 3;
            local swHover = (not subOpen) and PointInRect(self.mouseX, self.mouseY, swX, ry, contentW - (bs + 10), rowH);
            if swHover then self.surf:Rect(swX - 2, ry, contentW - (bs + 8), rowH, theme.accentDimARGB); end
            self.surf:Rect(swX, swY, swW, swH, M.ColorToARGB(it.color));
            self.surf:Border(swX, swY, swW, swH, swHover and 0xFFFFFFFF or theme.borderARGB);
            self.surf:Text(swX + swW + 8, ty, it.label or '', theme.textARGB);
            table.insert(self.hits.buttons, {
                x = swX - 2, y = ry, w = contentW - (bs + 8), h = rowH,
                onClick = function()
                    self.fontDropdown:Close();
                    self.colorPicker:Open(it.label, it.color, self.x + self.w + 8, ry - 40, it.onColorChange);
                end
            });

        elseif it.type == 'font_picker' then
            local lbl = M.TruncateText(it.label or '', labelColW - 6, st.family, st.size, false, false);
            self.surf:Text(rx, ty, lbl, theme.textARGB);

            local btnH = rowH - 4;
            local btnY = ry + 2;
            local hovered = (not subOpen) and PointInRect(self.mouseX, self.mouseY, ctrlX, btnY, ctrlW, btnH);
            self.surf:Rect(ctrlX, btnY, ctrlW, btnH, hovered and theme.fieldHoverARGB or theme.fieldBgARGB);
            self.surf:Border(ctrlX, btnY, ctrlW, btnH, hovered and theme.accentARGB or theme.borderARGB);

            local disp = M.TruncateText(it.family or 'Segoe UI', ctrlW - 22, st.family, st.size, false, false);
            self.surf:Text(ctrlX + 6, ty, disp, theme.textARGB);
            self.surf:Text(ctrlX + ctrlW - 14, ty, 'v', theme.mutedTextARGB);

            table.insert(self.hits.buttons, {
                x = ctrlX, y = btnY, w = ctrlW, h = btnH,
                onClick = function()
                    self.colorPicker:Close();
                    self.fontDropdown:Open(it.family, ctrlX, btnY + btnH + 2, ctrlW, it.onSelect);
                end
            });
        end
    end

    if self.maxScroll > 0 then
        local trackX = bodyX + bodyW - sbW - 4;
        local trackY = bodyY + 4;
        local trackH = math.max(16, bodyH - 8);
        local thumbH = math.max(20, math.floor(trackH * (visCount / math.max(1, #flatItems))));
        local ratio = self.scrollOffset / self.maxScroll;
        local thumbY = trackY + math.floor((trackH - thumbH) * ratio);
        self.hits.trackRect = { x = trackX, y = trackY, w = sbW, h = trackH };
        self.surf:Rect(trackX, trackY, sbW, trackH, theme.trackBgARGB);
        self.surf:Rect(trackX, thumbY, sbW, thumbH, theme.accentARGB);
    end

    local footY = y + h - footerH + 6;
    local saveW, saveH = 112, 26;
    local saveHover = (not subOpen) and PointInRect(self.mouseX, self.mouseY, x + pad, footY, saveW, saveH);
    self.surf:Rect(x + pad, footY, saveW, saveH, saveHover and theme.titleHoverARGB or theme.titleBgARGB);
    local swTxt = M.MeasureText('Save Settings', st.family, st.size, false, false);
    self.surf:Text(x + pad + math.floor((saveW - swTxt) / 2), footY + math.floor((saveH - theme.lineH) / 2), 'Save Settings', theme.textARGB);
    self.hits.saveBtn = { x = x + pad, y = footY, w = saveW, h = saveH };

    -- Bottom-right resize grip (matches main HUD windows)
    local gripHover = self.resizing or ((not subOpen) and PointInRect(self.mouseX, self.mouseY, x + w - 14, y + h - 14, 14, 14));
    self.surf:Rect(x + w - 10, y + h - 10, 8, 8, gripHover and theme.accentARGB or theme.titleBgARGB);

    self.surf:End();
end

function SettingsWinMT:UpdateActiveSlider(mx)
    if not self.activeSlider then return; end
    local sl = self.activeSlider;
    local ratio = math.max(0, math.min(1, (mx - sl.x) / math.max(1, sl.w)));
    local val = sl.min + ratio * (sl.max - sl.min);
    if sl.isInt then val = math.floor(val + 0.5); end
    if sl.onChange then sl.onChange(val); end
end

function SettingsWinMT:HandleMouse(e)
    -- Always consume matching release for any press we owned, even if the surface just closed
    if not self.open then return false; end

    if self.colorPicker.open and self.colorPicker:HandleMouse(e) then return true; end
    if self.fontDropdown.open and self.fontDropdown:HandleMouse(e) then return true; end

    local mx, my = e.x or 0, e.y or 0;
    self.mouseX, self.mouseY = mx, my;

    if e.message == WM_LBUTTONUP then
        if self.dragging or self.resizing or self.scrolling or self.activeSlider then
            self.dragging = false;
            self.resizing = false;
            self.scrolling = false;
            self.activeSlider = nil;
            M._leftOwned = false;
            e.blocked = true;
            return true;
        end
        return false;
    end

    if e.message == WM_MOUSEMOVE then
        if self.dragging then
            local sw, sh = GetScreenBounds();
            self.x = math.max(0, math.min(sw - self.w, mx - self.dragOffsetX));
            self.y = math.max(0, math.min(sh - self.h, my - self.dragOffsetY));
            e.blocked = true;
            return true;
        elseif self.resizing then
            local sw, sh = GetScreenBounds();
            local maxW = math.min(self.maxW, sw - self.x - 4);
            local maxH = math.min(self.maxH, sh - self.y - 4);
            self.w = math.max(self.minW, math.min(maxW, self.resizeStartW + (mx - self.resizeStartX)));
            self.h = math.max(self.minH, math.min(maxH, self.resizeStartH + (my - self.resizeStartY)));
            e.blocked = true;
            return true;
        elseif self.scrolling and self.hits.trackRect and self.maxScroll > 0 then
            local tr = self.hits.trackRect;
            local ratio = math.max(0, math.min(1, (my - tr.y) / math.max(1, tr.h)));
            self.scrollOffset = math.floor(ratio * self.maxScroll + 0.5);
            e.blocked = true;
            return true;
        elseif self.activeSlider then
            self:UpdateActiveSlider(mx);
            e.blocked = true;
            return true;
        end
        return PointInRect(mx, my, self.x, self.y, self.w, self.h);
    end

    local inside = PointInRect(mx, my, self.x, self.y, self.w, self.h);
    if not inside then return false; end

    if e.message == WM_MOUSEWHEEL then
        if self.maxScroll > 0 then
            local delta = e.delta or 0;
            if delta > 0 then self.scrollOffset = math.max(0, self.scrollOffset - 3);
            elseif delta < 0 then self.scrollOffset = math.min(self.maxScroll, self.scrollOffset + 3); end
        end
        e.blocked = true;
        return true;
    end

    if e.message == WM_LBUTTONDOWN or e.message == WM_LBUTTONDBLCLK then
        ConsumeLeftDown(e);
        if PointInRect(mx, my, self.x + self.w - 14, self.y + self.h - 14, 14, 14) then
            self.resizing = true;
            self.resizeStartX = mx;
            self.resizeStartY = my;
            self.resizeStartW = self.w;
            self.resizeStartH = self.h;
            self.colorPicker:Close();
            self.fontDropdown:Close();
            return true;
        end
        local h = self.hits;
        if h.closeBtn and PointInRect(mx, my, h.closeBtn.x, h.closeBtn.y, h.closeBtn.w, h.closeBtn.h) then
            self:Close();
            return true;
        end
        if h.saveBtn and PointInRect(mx, my, h.saveBtn.x, h.saveBtn.y, h.saveBtn.w, h.saveBtn.h) then
            if self.onSaveNow then self.onSaveNow(); end
            return true;
        end
        if h.titleBar and PointInRect(mx, my, h.titleBar.x, h.titleBar.y, h.titleBar.w, h.titleBar.h) then
            self.dragging = true;
            self.dragOffsetX = mx - self.x;
            self.dragOffsetY = my - self.y;
            return true;
        end
        for _, tab in ipairs(h.tabs or {}) do
            if PointInRect(mx, my, tab.x, tab.y, tab.w, tab.h) then
                if self.activeTab ~= tab.idx then
                    self.activeTab = tab.idx;
                    self.scrollOffset = 0;
                    self.colorPicker:Close();
                    self.fontDropdown:Close();
                end
                return true;
            end
        end
        if h.trackRect and self.maxScroll > 0 and PointInRect(mx, my, h.trackRect.x - 2, h.trackRect.y, h.trackRect.w + 4, h.trackRect.h) then
            self.scrolling = true;
            local ratio = math.max(0, math.min(1, (my - h.trackRect.y) / math.max(1, h.trackRect.h)));
            self.scrollOffset = math.floor(ratio * self.maxScroll + 0.5);
            return true;
        end
        for _, sl in ipairs(h.sliders or {}) do
            if PointInRect(mx, my, sl.x - 4, sl.y, sl.w + 8, sl.h) then
                self.activeSlider = sl;
                self:UpdateActiveSlider(mx);
                return true;
            end
        end
        for _, btn in ipairs(h.buttons or {}) do
            if PointInRect(mx, my, btn.x, btn.y, btn.w, btn.h) then
                if btn.onClick then btn.onClick(); end
                return true;
            end
        end
        return true;
    elseif e.message == WM_RBUTTONDOWN or e.message == WM_RBUTTONDBLCLK then
        ConsumeRightDown(e);
        return true;
    end

    return false;
end

function SettingsWinMT:HandleKey(e)
    if not self.open then return false; end
    if self.colorPicker.open and self.colorPicker:HandleKey(e) then return true; end
    if self.fontDropdown.open and self.fontDropdown:HandleKey(e) then return true; end

    local isKeyUp = bit.band(e.lparam or 0, 0x80000000) ~= 0;
    if e.wparam == VK_ESCAPE then
        if not isKeyUp then self:Close(); end
        e.blocked = true;
        return true;
    end
    return false;
end

-- ============================================================================
-- Main HUD Window Class (PrimitiveManager + FontManager)
-- ============================================================================
local WindowMT = {};
WindowMT.__index = WindowMT;

function M.CreateWindow(id, title, opts)
    opts = opts or {};
    local win = setmetatable({
        id = id,
        title = title,
        minWidth = opts.minWidth or 200,
        minHeight = opts.minHeight or 100,
        maxWidth = opts.maxWidth or 1200,
        maxHeight = opts.maxHeight or 1000,
        defaultScrollBottom = opts.defaultScrollBottom or false,

        _primNames = {},
        _fontNames = {},

        bg = nil, titleBar = nil, innerBg = nil,
        borderTop = nil, borderBottom = nil, borderLeft = nil, borderRight = nil,
        scrollTrack = nil, scrollThumb = nil, resizeGrip = nil,
        separators = {}, boxes = {}, buttons = {}, rowHighlights = {},

        titleText = nil,
        segments = {},
        bodyLines = {},
        contextMenu = M.CreateContextMenu(id),

        _sepIdx = 0, _boxIdx = 0, _btnIdx = 0, _segIdx = 0, _hlIdx = 0,
        _activeButtons = {}, _activeClickRows = {},
        _visible = true, _style = nil, _titleStyle = nil, _winSettings = nil,
        _innerRect = { x = 0, y = 0, w = 0, h = 0 }, _titleHeight = 24,

        scrollOffset = 0, maxScroll = 0, visibleLineCount = 1, totalLineCount = 0,
        autoScroll = opts.defaultScrollBottom or false,
        mouseX = -1, mouseY = -1,
        dragging = false, resizing = false, scrolling = false,
        dragOffsetX = 0, dragOffsetY = 0,
        resizeStartX = 0, resizeStartY = 0, resizeStartW = 0, resizeStartH = 0,
        _scrollTrackRect = nil, _scrollThumbRect = nil,
        _destroyed = false
    }, WindowMT);

    win.bg          = CreatePrim(win, 'bg');
    win.titleBar    = CreatePrim(win, 'titlebar');
    win.innerBg     = CreatePrim(win, 'innerbg');
    win.borderTop   = CreatePrim(win, 'btop');
    win.borderBottom= CreatePrim(win, 'bbot');
    win.borderLeft  = CreatePrim(win, 'bleft');
    win.borderRight = CreatePrim(win, 'bright');
    win.scrollTrack = CreatePrim(win, 'strack');
    win.scrollThumb = CreatePrim(win, 'sthumb');
    win.resizeGrip  = CreatePrim(win, 'rgrip');
    win.titleText   = CreateStyledText(win, 'title');

    return win;
end

function WindowMT:GetTitleHeight() return self._titleHeight; end
function WindowMT:GetLineHeight() return self._style and self._style.lineHeight or 18; end
function WindowMT:GetStyle() return self._style; end

function WindowMT:ResetScroll()
    self.scrollOffset = 0;
    self.autoScroll = self.defaultScrollBottom;
end

function WindowMT:NotifyNewContent()
    if self.defaultScrollBottom and self.autoScroll then
        self.scrollOffset = math.max(0, self.maxScroll);
    end
end

function WindowMT:HideAll()
    SetPrim(self.bg, false);
    SetPrim(self.titleBar, false);
    SetPrim(self.innerBg, false);
    SetPrim(self.borderTop, false);
    SetPrim(self.borderBottom, false);
    SetPrim(self.borderLeft, false);
    SetPrim(self.borderRight, false);
    SetPrim(self.scrollTrack, false);
    SetPrim(self.scrollThumb, false);
    SetPrim(self.resizeGrip, false);
    SetStyledText(self.titleText, false);

    for _, p in ipairs(self.separators) do SetPrim(p, false); end
    for _, p in ipairs(self.boxes) do SetPrim(p, false); end
    for _, b in ipairs(self.buttons) do
        SetPrim(b.bg, false);
        SetStyledText(b.text, false);
    end
    for _, p in ipairs(self.rowHighlights) do SetPrim(p, false); end
    for _, s in ipairs(self.segments) do SetStyledText(s, false); end
    for _, l in ipairs(self.bodyLines) do SetStyledText(l, false); end
end

function WindowMT:BeginFrame(settings)
    if self._destroyed then return false; end

    local fm = AshitaCore:GetFontManager();
    if not IsManagerVisible(fm) then
        if self._visible then
            self:HideAll();
            self._visible = false;
        end
        return false;
    end
    self._visible = true;

    local ws = settings.window;
    M.NormalizeTypography(ws);
    self._winSettings = ws;

    local bgCol     = ws.bgColor or ws.windowColor or { 0, 0, 0, 0.7 };
    local innerCol  = ws.innerBgColor or ws.innerColor or { 0, 0, 0, 0.5 };
    local titleCol  = ws.titleBarColor or { 0.1, 0.4, 0.7, 1.0 };
    local accentCol = ws.accentColor or { 0.2, 0.6, 1.0, 1.0 };
    local textCol   = ws.systemTextColor or { 1, 1, 1, 1 };

    local fSize   = ws.fontSize;
    local fFamily = ws.fontFamily;
    local fBold   = ws.fontBold;
    local fItalic = ws.fontItalic;
    local lineH   = M.GetLineHeight(fFamily, fSize, fBold, fItalic);

    self._style = {
        family = fFamily, size = fSize, bold = fBold, italic = fItalic, lineHeight = lineH,
        outlineEnabled = ws.outlineEnabled,
        outlineColorARGB = M.ColorToARGB(ws.outlineColor, { 0, 0, 0, 1 }),
        shadowEnabled = ws.shadowEnabled,
        shadowColorARGB = M.ColorToARGB(ws.shadowColor, { 0, 0, 0, 0.75 }),
        shadowOffsetX = ws.shadowOffsetX, shadowOffsetY = ws.shadowOffsetY,
        systemTextARGB = M.ColorToARGB(textCol),
        titleBarCol = titleCol, accentCol = accentCol,
        innerBgARGB = M.ColorToARGB(innerCol)
    };

    local showTitleBar = (ws.showTitleBar ~= false);
    local titleSize = math.max(9, math.min(18, fSize));
    local titleLineH = M.GetLineHeight(fFamily, titleSize, true, false);
    self._titleHeight = showTitleBar and math.max(22, titleLineH + 4) or 0;
    self._titleStyle = {
        family = fFamily, size = titleSize, bold = true, italic = false, lineHeight = titleLineH,
        outlineEnabled = ws.outlineEnabled, outlineColorARGB = self._style.outlineColorARGB,
        shadowEnabled = ws.shadowEnabled, shadowColorARGB = self._style.shadowColorARGB,
        shadowOffsetX = ws.shadowOffsetX, shadowOffsetY = ws.shadowOffsetY
    };

    local x, y = ws.x or 100, ws.y or 100;
    local w = math.max(self.minWidth, math.min(self.maxWidth, ws.width or 300));
    local h = math.max(self.minHeight, math.min(self.maxHeight, ws.height or 250));
    ws.width, ws.height = w, h;

    local borderARGB = M.ColorToARGB({ 0.25, 0.25, 0.25, math.max(0.45, titleCol[4] or 0.8) });
    SetPrim(self.bg, true, x, y + self._titleHeight, w, h - self._titleHeight, M.ColorToARGB(bgCol));
    if showTitleBar then
        SetPrim(self.titleBar, true, x, y, w, self._titleHeight, M.ColorToARGB(titleCol));
        local titleStr = M.TruncateText(self.title, w - 16, fFamily, titleSize, true, false);
        local titleY = y + math.floor((self._titleHeight - titleLineH) / 2) + 1;
        local titleW = M.MeasureText(titleStr, fFamily, titleSize, true, false);
        if IsOccludedBy(x + 8, titleY, titleW, titleLineH) then
            SetStyledText(self.titleText, false);
        else
            SetStyledText(self.titleText, true, titleStr, x + 8, titleY, self._style.systemTextARGB, self._titleStyle);
        end
    else
        SetPrim(self.titleBar, false);
        SetStyledText(self.titleText, false);
    end
    SetPrim(self.borderTop, true, x, y, w, 1, borderARGB);
    SetPrim(self.borderBottom, true, x, y + h - 1, w, 1, borderARGB);
    SetPrim(self.borderLeft, true, x, y, 1, h, borderARGB);
    SetPrim(self.borderRight, true, x + w - 1, y, 1, h, borderARGB);

    self._sepIdx = 0; self._boxIdx = 0; self._btnIdx = 0; self._segIdx = 0; self._hlIdx = 0;
    self._activeButtons = {}; self._activeClickRows = {};
    self._innerRect = { x = x + 6, y = y + self._titleHeight + 4, w = w - 12, h = h - self._titleHeight - 10 };
    self._scrollTrackRect = nil; self._scrollThumbRect = nil;

    return true;
end

function WindowMT:AddSeparator(y)
    local ws = self._winSettings;
    if not ws then return; end
    self._sepIdx = self._sepIdx + 1;
    local p = self.separators[self._sepIdx];
    if not p then
        p = CreatePrim(self, 'sep_' .. self._sepIdx);
        self.separators[self._sepIdx] = p;
    end
    SetPrim(p, true, ws.x + 6, y, ws.width - 12, 1, M.ColorToARGB({ 0.45, 0.45, 0.45, 0.45 }));
end

function WindowMT:AddBox(x, y, w, h, color)
    if w <= 0 or h <= 0 then return; end
    self._boxIdx = self._boxIdx + 1;
    local p = self.boxes[self._boxIdx];
    if not p then
        p = CreatePrim(self, 'box_' .. self._boxIdx);
        self.boxes[self._boxIdx] = p;
    end
    local colARGB = type(color) == 'number' and color or M.ColorToARGB(color, self._winSettings.innerBgColor or self._winSettings.innerColor);
    SetPrim(p, true, x, y, w, h, colARGB);
end

function WindowMT:AddSegment(x, y, text, color, customStyle)
    if not text or #text == 0 then return 0; end
    local style = customStyle or self._style;
    local tw = M.MeasureText(text, style.family, style.size, style.bold, style.italic);
    if IsOccludedBy(x, y, tw, style.lineHeight) then
        return tw;
    end
    self._segIdx = self._segIdx + 1;
    local st = self.segments[self._segIdx];
    if not st then
        st = CreateStyledText(self, 'seg_' .. self._segIdx);
        self.segments[self._segIdx] = st;
    end
    local colARGB = type(color) == 'number' and color or M.ColorToARGB(color, self._winSettings.systemTextColor);
    SetStyledText(st, true, text, x, y, colARGB, style);
    return tw;
end

function WindowMT:AddButton(x, y, w, h, label, onClick, bgOverride)
    self._btnIdx = self._btnIdx + 1;
    local btn = self.buttons[self._btnIdx];
    if not btn then
        btn = {
            bg = CreatePrim(self, 'btn_' .. self._btnIdx),
            text = CreateStyledText(self, 'btntxt_' .. self._btnIdx)
        };
        self.buttons[self._btnIdx] = btn;
    end

    local hovered = (not self.dragging and not self.resizing and not self.contextMenu.open)
        and PointInRect(self.mouseX, self.mouseY, x, y, w, h);
    local baseCol = bgOverride or self._style.titleBarCol;
    local col = hovered and M.BrightenColor(baseCol, 1.25) or baseCol;
    SetPrim(btn.bg, true, x, y, w, h, M.ColorToARGB(col));

    local tw, th = M.MeasureText(label, self._style.family, self._style.size, self._style.bold, self._style.italic);
    local tx = x + math.max(2, math.floor((w - tw) / 2));
    local ty = y + math.max(0, math.floor((h - th) / 2));
    if IsOccludedBy(tx, ty, tw, th) then
        SetStyledText(btn.text, false);
    else
        SetStyledText(btn.text, true, label, tx, ty, self._style.systemTextARGB, self._style);
    end

    table.insert(self._activeButtons, { x = x, y = y, w = w, h = h, onClick = onClick });
end

function WindowMT:SetInnerRect(x, y, w, h, drawBg)
    self._innerRect = { x = x, y = y, w = math.max(0, w), h = math.max(0, h) };
    if drawBg ~= false and w > 0 and h > 0 then
        SetPrim(self.innerBg, true, x, y, w, h, self._style.innerBgARGB);
    else
        SetPrim(self.innerBg, false);
    end
end

function WindowMT:RenderBodyLines(lines, scrollBarWidth)
    local ir = self._innerRect;
    local lineH = self._style.lineHeight;
    local padX, padY = 6, 4;
    local sbW = scrollBarWidth or 8;

    local usableH = math.max(0, ir.h - (padY * 2));
    local visCount = math.max(1, math.floor(usableH / lineH));
    local total = #lines;

    self.visibleLineCount = visCount;
    self.totalLineCount = total;
    self.maxScroll = math.max(0, total - visCount);

    if self.defaultScrollBottom and self.autoScroll then
        self.scrollOffset = self.maxScroll;
    else
        if self.scrollOffset > self.maxScroll then self.scrollOffset = self.maxScroll;
        elseif self.scrollOffset < 0 then self.scrollOffset = 0; end
    end

    local showScroll = (self.maxScroll > 0) and (ir.h >= 24);
    local contentW = math.max(10, ir.w - (padX * 2) - (showScroll and (sbW + 4) or 0));

    local startIdx = self.scrollOffset + 1;
    local endIdx = math.min(total, self.scrollOffset + visCount);
    local usedSlot = 0;

    for i = startIdx, endIdx do
        local entry = lines[i];
        local rowY = ir.y + padY + ((i - startIdx) * lineH);
        local indent = entry.indent or 0;
        local rowX = ir.x + padX + indent;

        if entry.onClick then
            local rowHovered = (not self.dragging and not self.resizing and not self.scrolling and not self.contextMenu.open)
                and PointInRect(self.mouseX, self.mouseY, ir.x + 2, rowY, contentW + padX, lineH);
            if rowHovered then
                self._hlIdx = self._hlIdx + 1;
                local hl = self.rowHighlights[self._hlIdx];
                if not hl then
                    hl = CreatePrim(self, 'hl_' .. self._hlIdx);
                    self.rowHighlights[self._hlIdx] = hl;
                end
                local ac = self._style.accentCol;
                SetPrim(hl, true, ir.x + 2, rowY, contentW + padX, lineH, M.ColorToARGB({ ac[1], ac[2], ac[3], 0.25 }));
            end
            table.insert(self._activeClickRows, {
                x = ir.x + 2, y = rowY, w = contentW + padX, h = lineH, onClick = entry.onClick
            });
        end

        if entry.segments then
            local curX = rowX;
            local maxRowX = ir.x + padX + contentW;
            for _, seg in ipairs(entry.segments) do
                local avail = maxRowX - curX;
                if avail <= 8 then break; end
                local segTxt = M.TruncateText(seg.text or '', avail, self._style.family, self._style.size, self._style.bold, self._style.italic);
                if #segTxt > 0 then
                    curX = curX + self:AddSegment(curX, rowY, segTxt, seg.color);
                end
            end
        else
            local txt = entry.text or '';
            if entry.truncate then
                txt = M.TruncateText(txt, math.max(10, contentW - indent), self._style.family, self._style.size, self._style.bold, self._style.italic);
            end
            local tw = M.MeasureText(txt, self._style.family, self._style.size, self._style.bold, self._style.italic);
            if not IsOccludedBy(rowX, rowY, tw, lineH) then
                usedSlot = usedSlot + 1;
                local st = self.bodyLines[usedSlot];
                if not st then
                    st = CreateStyledText(self, 'line_' .. usedSlot);
                    self.bodyLines[usedSlot] = st;
                end
                local colARGB = type(entry.color) == 'number'
                    and entry.color
                    or M.ColorToARGB(entry.color, self._winSettings.systemTextColor);
                SetStyledText(st, true, txt, rowX, rowY, colARGB, self._style);
            end
        end
    end

    for i = usedSlot + 1, #self.bodyLines do
        SetStyledText(self.bodyLines[i], false);
    end

    if showScroll then
        local trackX = ir.x + ir.w - sbW - 2;
        local trackY = ir.y + 2;
        local trackH = math.max(16, ir.h - 4);
        local thumbH = math.max(18, math.floor(trackH * math.min(1.0, visCount / total)));
        local scrollRatio = (self.maxScroll > 0) and (self.scrollOffset / self.maxScroll) or 0;
        local thumbY = trackY + math.floor((trackH - thumbH) * scrollRatio);

        self._scrollTrackRect = { x = trackX, y = trackY, w = sbW, h = trackH };
        self._scrollThumbRect = { x = trackX, y = thumbY, w = sbW, h = thumbH };

        local thumbHovered = self.scrolling or PointInRect(self.mouseX, self.mouseY, trackX - 2, thumbY, sbW + 4, thumbH);
        local thumbCol = thumbHovered and M.BrightenColor(self._style.accentCol, 1.25) or self._style.accentCol;

        SetPrim(self.scrollTrack, true, trackX, trackY, sbW, trackH, M.ColorToARGB({ 0, 0, 0, 0.25 }));
        SetPrim(self.scrollThumb, true, trackX, thumbY, sbW, thumbH, M.ColorToARGB(thumbCol));
    else
        SetPrim(self.scrollTrack, false);
        SetPrim(self.scrollThumb, false);
    end
end

function WindowMT:EndFrame()
    for i = self._sepIdx + 1, #self.separators do SetPrim(self.separators[i], false); end
    for i = self._boxIdx + 1, #self.boxes do SetPrim(self.boxes[i], false); end
    for i = self._btnIdx + 1, #self.buttons do
        SetPrim(self.buttons[i].bg, false);
        SetStyledText(self.buttons[i].text, false);
    end
    for i = self._hlIdx + 1, #self.rowHighlights do SetPrim(self.rowHighlights[i], false); end
    for i = self._segIdx + 1, #self.segments do SetStyledText(self.segments[i], false); end

    local ws = self._winSettings;
    if ws then
        local gx = ws.x + ws.width - 10;
        local gy = ws.y + ws.height - 10;
        local gripHovered = self.resizing or PointInRect(self.mouseX, self.mouseY, ws.x + ws.width - 14, ws.y + ws.height - 14, 14, 14);
        local gripCol = gripHovered and self._style.accentCol or self._style.titleBarCol;
        SetPrim(self.resizeGrip, true, gx, gy, 8, 8, M.ColorToARGB(gripCol));
    end
end

function WindowMT:DrawContextMenu(settings, spec)
    if self.contextMenu and self.contextMenu:IsOpen() then
        self.contextMenu:Draw(settings.window, spec);
    end
end

function WindowMT:HandleKey(e)
    if self.contextMenu and self.contextMenu:HandleKey(e) then
        return true;
    end
    return false;
end

function WindowMT:HandleMouse(e, settings, onSave)
    if self._destroyed or not self._visible or not settings or not settings.window then
        return false;
    end

    if self.contextMenu and self.contextMenu:HandleMouse(e) then
        return true;
    end

    local ws = settings.window;
    local mx, my = e.x or 0, e.y or 0;
    self.mouseX, self.mouseY = mx, my;

    if e.message == WM_LBUTTONUP then
        if self.dragging or self.resizing or self.scrolling then
            self.dragging = false;
            self.resizing = false;
            self.scrolling = false;
            M._leftOwned = false;
            e.blocked = true;
            return true;
        end
        return M.ConsumeOwnedButtonRelease(e);
    end

    if e.message == WM_RBUTTONUP then
        return M.ConsumeOwnedButtonRelease(e);
    end

    if e.message == WM_MOUSEMOVE then
        if self.dragging then
            ws.x = math.max(0, mx - self.dragOffsetX);
            ws.y = math.max(0, my - self.dragOffsetY);
            if onSave then onSave(); end
            e.blocked = true;
            return true;
        elseif self.resizing then
            ws.width  = math.max(self.minWidth, math.min(self.maxWidth, self.resizeStartW + (mx - self.resizeStartX)));
            ws.height = math.max(self.minHeight, math.min(self.maxHeight, self.resizeStartH + (my - self.resizeStartY)));
            if onSave then onSave(); end
            e.blocked = true;
            return true;
        elseif self.scrolling and self._scrollTrackRect and self.maxScroll > 0 then
            local tr = self._scrollTrackRect;
            local ratio = math.max(0, math.min(1, (my - tr.y) / math.max(1, tr.h)));
            self.scrollOffset = math.floor(ratio * self.maxScroll + 0.5);
            if self.defaultScrollBottom then self.autoScroll = (self.scrollOffset >= self.maxScroll); end
            e.blocked = true;
            return true;
        end
        return false;
    end

    if e.blocked then return false; end

    local inWindow = PointInRect(mx, my, ws.x, ws.y, ws.width, ws.height);
    if not inWindow then
        return false;
    end

    if e.message == WM_RBUTTONDOWN or e.message == WM_RBUTTONDBLCLK then
        ConsumeRightDown(e);
        self.contextMenu:Open(mx, my);
        return true;
    end

    if e.message == WM_MOUSEWHEEL then
        if self.maxScroll > 0 then
            local delta = e.delta or 0;
            if delta > 0 then
                self.scrollOffset = math.max(0, self.scrollOffset - 3);
                if self.defaultScrollBottom then self.autoScroll = false; end
            elseif delta < 0 then
                self.scrollOffset = math.min(self.maxScroll, self.scrollOffset + 3);
                if self.defaultScrollBottom and self.scrollOffset >= self.maxScroll then self.autoScroll = true; end
            end
            e.blocked = true;
            return true;
        end
        return false;
    end

    if e.message == WM_LBUTTONDOWN or e.message == WM_LBUTTONDBLCLK then
        if PointInRect(mx, my, ws.x + ws.width - 14, ws.y + ws.height - 14, 14, 14) then
            ConsumeLeftDown(e);
            self.resizing = true;
            self.resizeStartX = mx; self.resizeStartY = my;
            self.resizeStartW = ws.width; self.resizeStartH = ws.height;
            return true;
        end

        if self._titleHeight > 0 and PointInRect(mx, my, ws.x, ws.y, ws.width, self._titleHeight) then
            ConsumeLeftDown(e);
            self.dragging = true;
            self.dragOffsetX = mx - ws.x; self.dragOffsetY = my - ws.y;
            return true;
        end

        if self._scrollTrackRect and self.maxScroll > 0 then
            local tr = self._scrollTrackRect;
            if PointInRect(mx, my, tr.x - 2, tr.y, tr.w + 4, tr.h) then
                ConsumeLeftDown(e);
                self.scrolling = true;
                local ratio = math.max(0, math.min(1, (my - tr.y) / math.max(1, tr.h)));
                self.scrollOffset = math.floor(ratio * self.maxScroll + 0.5);
                if self.defaultScrollBottom then self.autoScroll = (self.scrollOffset >= self.maxScroll); end
                return true;
            end
        end

        for _, btn in ipairs(self._activeButtons) do
            if PointInRect(mx, my, btn.x, btn.y, btn.w, btn.h) then
                ConsumeLeftDown(e);
                if btn.onClick then btn.onClick(); end
                return true;
            end
        end

        for _, row in ipairs(self._activeClickRows) do
            if PointInRect(mx, my, row.x, row.y, row.w, row.h) then
                ConsumeLeftDown(e);
                if row.onClick then row.onClick(); end
                return true;
            end
        end

        if self._titleHeight == 0 then
            ConsumeLeftDown(e);
            self.dragging = true;
            self.dragOffsetX = mx - ws.x; self.dragOffsetY = my - ws.y;
            return true;
        end
    end

    return false;
end

function WindowMT:Destroy()
    if self._destroyed then return; end
    self._destroyed = true;
    M._leftOwned = false;
    M._rightOwned = false;
    M._occluders = {};

    if self.contextMenu then self.contextMenu:Destroy(); end

    local fm = AshitaCore:GetFontManager();
    if fm then
        for _, name in ipairs(self._fontNames) do fm:Delete(name); end
    end
    local pm = AshitaCore:GetPrimitiveManager();
    if pm then
        for _, name in ipairs(self._primNames) do pm:Delete(name); end
    end

    self._fontNames = {};
    self._primNames = {};
    M.ReleaseGdiResources();
end

return M;
