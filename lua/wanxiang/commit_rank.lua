-- 从 amzxyz/rime-wanxiang 18.4.2 的 input_statistics.lua 移植，CC BY 4.0。
-- 分段输入按最后确认的候选统计。缺少候选位置时不计入分母。
local M = {}

function M.read(ctx)
    local composition = ctx.composition
    if not composition or composition:empty() then return end
    local segment = composition:back()
    local candidate = ctx:get_selected_candidate()
    if not candidate and segment and segment.start == segment._end and composition.toSegmentation then
        local segments = composition:toSegmentation():get_segments()
        segment = segments[#segments - 1]
        candidate = segment and segment:get_selected_candidate()
    end
    if not candidate or not segment then return end
    local index = segment.selected_index
    if not index or index < 0 then return end
    if index == 0 then return "first" end
    if index == 1 then return "second" end
    return "other"
end

function M.summary(data)
    local first, second = data.first or 0, data.second or 0
    local total = first + second + (data.other or 0)
    if total == 0 then return "首选率、次选率暂无数据" end
    return string.format("首选率 %.1f%%  次选率 %.1f%%（%d 条）",
        first * 100 / total, second * 100 / total, total)
end
return M
