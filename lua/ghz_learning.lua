-- 官虎整独立学习库。只在最终确认时记录完整编码，不写共享词库。
local M = {}
local db
local function database()
    if not db then
        db = require("wanxiang/userdb").LevelDb("lua/ghz_learning")
        db:open()
    end
    return db
end

local function valid(raw)
    return #raw >= 2 and #raw <= 128 and raw:match("^[a-z][a-z2-9;']+$")
end

-- 同码最多保存八个选择。旧分数衰减，让最近的主动改选能立即生效。
local function read(raw)
    local rows = {}
    for text, score in (database():fetch(raw) or ""):gmatch("([^\t\n]+)\t(%d+)") do
        rows[#rows+1] = {text=text, score=tonumber(score)}
    end
    return rows
end

function M.record(ctx)
    local raw = ctx:get_property("ghz_committed_raw") .. ctx.input
    if not valid(raw) or ctx.composition:empty() then return end
    local seg = ctx.composition:back()
    if not seg:has_tag("abc") or seg._end ~= #ctx.input then return end
    local text = ctx:get_property("ghz_committed_text") .. ctx:get_commit_text()
    if text == "" or text:find("[%z\1-\127]") then return end
    local rows = read(raw)
    local score = (seg.selected_index > 0 or seg.start > 0) and 32 or 2
    local keep = {}
    for _, row in ipairs(rows) do
        local decayed = math.floor(row.score * 3 / 4)
        if row.text == text then
            score = score + decayed
        elseif decayed > 0 then
            keep[#keep+1] = row.text .. "\t" .. decayed
        end
    end
    table.insert(keep, 1, text .. "\t" .. math.min(score, 40))
    database():update(raw, table.concat(keep, "\n", 1, math.min(#keep, 8)))
end

function M.func(input, env)
    local ctx = env.engine.context
    local tail = ctx.input
    local raw = ctx:get_property("ghz_committed_raw") .. tail
    local scores, prefix = {}, ctx:get_property("ghz_committed_text")
    if valid(raw) and ctx.caret_pos == #tail then
        for _, row in ipairs(read(raw)) do
            if row.text:sub(1, #prefix) == prefix then
                scores[row.text:sub(#prefix+1)] = row.score
            end
        end
    end
    -- 只调整现有完整候选，保留原来的编码边界、注释和手动置顶。
    local pending = {}
    local function flush()
        table.sort(pending, function(a,b)
            if a.score == b.score then return a.index < b.index end
            return a.score > b.score
        end)
        for _, item in ipairs(pending) do yield(item.cand) end
    end
    local ranking = next(scores) ~= nil
    for c in input:iter() do
        if ranking and c.start == 0 and c._end == #tail and #pending < 32 then
            pending[#pending+1] = {cand=c, score=scores[c.text] or 0, index=#pending}
        else
            if ranking then flush(); ranking = false end
            yield(c)
        end
    end
    if ranking then flush() end
end

return M
