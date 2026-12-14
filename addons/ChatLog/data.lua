--[[
* ChatLog - Data
]]--

local M = {
    newMessage = false, -- Set when a message arrives so the window can auto-scroll
    cleared = false,
    version = 0,
    status = {
        hasPos = false,
        posText = '',
        invCount = 0,
        invMax = 0,
        expCur = 0,
        expTotal = 0,
        jp = 0,
        merits = 0
    },
    metrics = {
        exp = { total = 0, start = 0 },
        cp = { total = 0, start = 0 }
    }
};

local messages = {};

local function TrimMessages(limit)
    while #messages > limit do
        table.remove(messages, 1);
    end
end

function M.Initialize()
    -- Chat history is intentionally kept across zone changes and character switches.
end

function M.Cleanup()
    M.Clear();
end

function M.UpdateStatus(settings)
    local winSettings = settings and settings.window;
    if not winSettings then return; end

    local mem = AshitaCore:GetMemoryManager();
    if not mem then return; end

    if winSettings.showPosition then
        local ent = mem:GetEntity();
        local party = mem:GetParty();
        M.status.hasPos = false;
        if ent and party then
            local idx = party:GetMemberTargetIndex(0);
            if idx ~= 0 then
                M.status.hasPos = true;
                M.status.posText = string.format('Pos: %.2f %.2f %.2f', ent:GetLocalPositionX(idx), ent:GetLocalPositionY(idx), ent:GetLocalPositionZ(idx));
            end
        end
    end

    if winSettings.showInventory then
        local inv = mem:GetInventory();
        if inv then
            M.status.invCount = inv:GetContainerCount(0);
            M.status.invMax = inv:GetContainerCountMax(0);
        end
    end

    if winSettings.showEXP or winSettings.showJP or winSettings.showMerits then
        local player = mem:GetPlayer();
        if player then
            if winSettings.showEXP then
                M.status.expCur = player:GetExpCurrent();
                M.status.expTotal = player:GetExpNeeded();
            end
            if winSettings.showJP then
                M.status.jp = player:GetJobPoints(player:GetMainJob());
            end
            if winSettings.showMerits then
                M.status.merits = player:GetMeritPoints();
            end
        end
    end
end

function M.AddMessage(mode, text, color, limit)
    table.insert(messages, { mode = mode, text = text, color = color });
    TrimMessages(limit or 100);
    M.version = M.version + 1;
    M.newMessage = true;
end

function M.SetMaxMessages(limit)
    local prev = #messages;
    TrimMessages(limit or 100);
    if #messages ~= prev then
        M.version = M.version + 1;
    end
end

function M.GetMessages()
    return messages;
end

function M.Clear()
    messages = {};
    M.version = M.version + 1;
    M.cleared = true;
end

function M.AddExp(amount)
    if M.metrics.exp.start == 0 then M.metrics.exp.start = os.time(); end
    M.metrics.exp.total = M.metrics.exp.total + amount;
end

function M.AddCp(amount)
    if M.metrics.cp.start == 0 then M.metrics.cp.start = os.time(); end
    M.metrics.cp.total = M.metrics.cp.total + amount;
end

function M.ResetMetrics()
    M.metrics.exp = { total = 0, start = 0 };
    M.metrics.cp = { total = 0, start = 0 };
end

return M;
