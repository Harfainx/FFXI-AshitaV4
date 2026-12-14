--[[
* DamageLog - Incoming packet handling
]]--

local data = require('data');

local M = {};

-- Damage message whitelist (engagement only)
local damageMessages = {
    [1]   = true, -- Melee hit
    [67]  = true, -- Melee crit
    [185] = true, -- WS hit
    [186] = true, -- WS hit
    [187] = true, -- WS hit
    [2]   = true, -- Spell damage
    [252] = true, -- Spell damage
    [264] = true, -- Spell damage
    [225] = true, -- Pet WS
    [226] = true, -- Pet WS
    [302] = true, -- Additional effect
};

-- Returns true if serverId belongs to a party member in slots first..last (0 = the player)
local function IsPartyMember(party, serverId, first, last)
    for i = first, last do
        if party:GetMemberServerId(i) == serverId then
            return true;
        end
    end
    return false;
end

-- Parses the action packet (0x28) and records damage for tracked actors
function M.HandleIncomingPacket(e, settings)
    if e.id ~= 0x28 then return; end

    local packet = e.data;
    if not packet or #packet < 10 then return; end
    local maxBits = #packet * 8;
    local Read = data.UnpackBits;
    local offset = 40; -- Skip the packet header (5 bytes)

    local actorId = Read(packet, offset, 32); offset = offset + 32;
    local targetCount = Read(packet, offset, 6); offset = offset + 6;

    -- Only track the player, plus party members when enabled
    local party = AshitaCore:GetMemoryManager():GetParty();
    if not party then return; end
    local isSelf = (actorId == party:GetMemberServerId(0));
    local isTrackedParty = settings.parser.showPartyDamage and IsPartyMember(party, actorId, 1, 5);
    if not isSelf and not isTrackedParty then return; end

    offset = offset + 4;                                        -- Result summary (unused)
    local category = Read(packet, offset, 4); offset = offset + 4;
    local actionId = Read(packet, offset, 32); offset = offset + 32;
    offset = offset + 32;                                       -- Action info (unused)

    local isMelee = (category == 1 or category == 11);
    local isPhysical = isMelee or category == 2 or category == 3 or category == 12;
    if isMelee then
        data.AddMeleeRound(actorId);
    end

    for _ = 1, targetCount do
        if (offset + 36) > maxBits then break; end
        local targetId = Read(packet, offset, 32); offset = offset + 32;
        local resultCount = Read(packet, offset, 4); offset = offset + 4;

        -- Only count damage dealt to non-party targets (monsters)
        local targetIsParty = IsPartyMember(party, targetId, 0, 5);

        for _ = 1, resultCount do
            if (offset + 85) > maxBits then break; end
            local resolution = Read(packet, offset, 3); offset = offset + 3;
            offset = offset + 2 + 12 + 5 + 5;                       -- Kind, animation, info, scale (unused)
            local param = Read(packet, offset, 17); offset = offset + 17;
            local message = Read(packet, offset, 10); offset = offset + 10;
            offset = offset + 31;                                   -- Flags (unused)

            if not targetIsParty then
                local isMiss = (resolution == 1 or resolution == 2 or resolution == 3);
                if damageMessages[message] then
                    data.AddDamage(actorId, category, actionId, param, (message == 67), false);
                elseif isMiss and isPhysical then
                    data.AddDamage(actorId, category, actionId, 0, false, true);
                end
            end

            -- Additional effect
            local hasAdditional = Read(packet, offset, 1); offset = offset + 1;
            if hasAdditional == 1 then
                offset = offset + 6 + 4;                            -- Kind, info (unused)
                local addValue = Read(packet, offset, 17); offset = offset + 17;
                local addMessage = Read(packet, offset, 10); offset = offset + 10;
                if not targetIsParty and damageMessages[addMessage] then
                    data.AddDamage(actorId, category, actionId, addValue, false, false);
                end
            end

            -- Reaction/spikes (6 + 4 + 14 + 10 bits, unused)
            local hasSpikes = Read(packet, offset, 1); offset = offset + 1;
            if hasSpikes == 1 then
                offset = offset + 34;
            end
        end
    end
end

return M;
