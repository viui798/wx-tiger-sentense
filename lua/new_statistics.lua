local rank = require("wanxiang/commit_rank")
-- 临时统计报告
local function format_custom_summary(temp_stats)
    local end_ts = temp_stats.last_slash_time or os.time()
    local duration_sec = end_ts - temp_stats.start_time
    local minutes = duration_sec / 60
    
    local speed = 0
    if minutes > 0 then
        speed = math.floor((temp_stats.length / minutes) * 100) / 100
    end
    
    return string.format(
        "\n%s\n"..
        "◉ 开始时间：%s\n"..
        "◉ 结束时间：%s\n"..
        "◉ 统计时长：%d分 %d秒\n"..
        "◉ 输入条数：%d条\n"..
        "◉ 总字数：%d字\n"..
        "◉ %s\n"..
        "◉ 平均速度：%.2f 字/分钟\n"..
        "◉ 最快一分钟输入：%d字\n"..
        "%s\n",
        string.rep("─", 14),
        os.date("%Y-%m-%d %H:%M:%S", temp_stats.start_time),
        os.date("%Y-%m-%d %H:%M:%S", end_ts),
        math.floor(minutes), math.floor(duration_sec % 60),
        temp_stats.count,
        temp_stats.length,
        rank.summary(temp_stats),
        speed,
        temp_stats.fastest,
        string.rep("─", 14)
    )
end

-- 转换器：处理/st和/en命令
local function translator(input, seg, env)
    if input:sub(1, 1) ~= "/" then return end
    
    -- 开始临时统计
    if input == "/st" then
        yield(Candidate("tiger_start", seg.start, seg._end, "", "开始临时统计"))
    elseif input == "/en" then
        if env.is_collecting then
            local report = format_custom_summary(env.temp_stats)
            yield(Candidate("tiger_end", seg.start, seg._end, report, "input_stats_summary"))
        else
            yield(Candidate("stat", seg.start, seg._end, "※ 当前没有进行中的统计", ""))
        end
    end
end

local function init(env)
    local ctx = env.engine.context
    env.is_collecting = false
    env.update_conn = ctx.update_notifier:connect(function(context)
        local stats = env.temp_stats
        if not stats then return end
        local input = context.input
        if input == "/" then
            stats.last_slash_time = os.time()
        elseif input ~= "/e" and input ~= "/en" then
            stats.last_slash_time = nil
        end
    end)
    env.commit_conn = ctx.commit_notifier:connect(function(context)
        local cand = context:get_selected_candidate()
        if cand and cand.type == "tiger_start" and context.input == "/st" then
            env.is_collecting = true
            env.temp_stats = { count = 0, length = 0, fastest = 0, recent = {}, start_time = os.time() }
            return
        end
        if cand and cand.type == "tiger_end" and context.input == "/en" then
            env.is_collecting = false
            env.temp_stats = nil
            return
        end
        local commit_text = context:get_commit_text()
        if not commit_text or commit_text == "" or commit_text == "/st" or commit_text == "/en" then return end
        if commit_text:match("^※") or commit_text:match("^◉") then return end

        -- 计算输入长度
        local input_length = utf8.len(commit_text) or string.len(commit_text)

        -- 更新临时统计
        if env.is_collecting then            
            local choice = rank.read(context)
            if choice then env.temp_stats[choice] = (env.temp_stats[choice] or 0) + 1 end
            env.temp_stats.count = env.temp_stats.count + 1
            env.temp_stats.length = env.temp_stats.length + input_length

            -- 更新最近一分钟输入速度
            local ts = os.time()
            table.insert(env.temp_stats.recent, {ts = ts, len = input_length})
            local threshold = ts - 60
            local total = 0
            local i = 1
            while i <= #env.temp_stats.recent do
                if env.temp_stats.recent[i].ts >= threshold then
                    total = total + env.temp_stats.recent[i].len
                    i = i + 1
                else
                    table.remove(env.temp_stats.recent, i)
                end
            end
            if total > env.temp_stats.fastest then
                env.temp_stats.fastest = total
            end
        end
    end)
end

local function fini(env)
    if env.commit_conn then env.commit_conn:disconnect() end
    if env.update_conn then env.update_conn:disconnect() end
end

return { init = init, func = translator, fini = fini }
