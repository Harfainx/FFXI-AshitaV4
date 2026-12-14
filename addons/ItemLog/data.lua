--[[
* ItemLog - Data
]]--

local M = {
    poolItems = {},
    drops = {},
    invCount = 0,
    invMax = 0,
    gil = 0,
    version = 0,
    cleared = false
};

local itemNameCache = {};

-- "chunk of iron ore" -> "Chunk Of Iron Ore"
function M.FormatTitleCase(str)
    return ((str or 'Unknown Item'):lower():gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b; end));
end

local function TrimDrops(limit)
    while #M.drops > limit do
        table.remove(M.drops, 1);
    end
end

function M.Initialize()
    M.poolItems = {};
    M.drops = {};
end

function M.Cleanup()
    M.Initialize();
end

-- Reads the memory-backed values shown in the window (only the ones currently enabled)
function M.UpdateStatus(settings)
    local winSettings = settings and settings.window;
    if not winSettings then return; end

    if winSettings.showInventory then M.UpdateInventory(); end
    if winSettings.showCurrentGil then M.UpdateGil(); end
    if winSettings.showPool then M.ReadPoolFromMemory(); end
end

function M.UpdateInventory()
    local inventory = AshitaCore:GetMemoryManager():GetInventory();
    if inventory then
        M.invCount = inventory:GetContainerCount(0);
        M.invMax = inventory:GetContainerCountMax(0);
    end
end

function M.UpdateGil()
    local inventory = AshitaCore:GetMemoryManager():GetInventory();
    if not inventory then return; end

    -- Gil is stored as the item in slot 0 of the main inventory container
    local gilItem = inventory:GetContainerItem(0, 0);
    if gilItem then
        M.gil = gilItem.Count or 0;
    end
end

function M.ReadPoolFromMemory()
    local inventory = AshitaCore:GetMemoryManager():GetInventory();
    if not inventory then return; end

    local newPool = {};
    for slot = 0, 9 do
        local item = inventory:GetTreasurePoolItem(slot);
        if item and item.ItemId > 0 and item.ItemId ~= 65535 then
            local name = itemNameCache[item.ItemId];
            if not name then
                local resItem = AshitaCore:GetResourceManager():GetItemById(item.ItemId);
                name = M.FormatTitleCase(resItem and resItem.Name[1]);
                itemNameCache[item.ItemId] = name;
            end
            table.insert(newPool, {
                slot = slot,
                id = item.ItemId,
                name = name,
                bidder = item.WinningEntityName or '',
                bid = item.WinningLot or 0
            });
        end
    end
    M.poolItems = newPool;
end

function M.AddDrop(text, limit)
    table.insert(M.drops, text);
    TrimDrops(limit or 20);
    M.version = M.version + 1;
end

function M.SetMaxDrops(limit)
    local prev = #M.drops;
    TrimDrops(limit or 20);
    if #M.drops ~= prev then
        M.version = M.version + 1;
    end
end

function M.GetPoolItems()
    return M.poolItems;
end

function M.GetDrops()
    return M.drops;
end

function M.Clear()
    M.drops = {};
    M.version = M.version + 1;
    M.cleared = true;
end

return M;
