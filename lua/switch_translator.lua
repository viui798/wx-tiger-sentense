-- lua/switch_translator.lua

-- 0. 性能优化：缓存全局/高频调用的函数与对象
local ipairs = ipairs
local utf8_len = utf8.len
local yield = yield
local Candidate = Candidate
local Component = Component

-- 1. 配置定义
local sources = {
    {
        name = "char_word",
        option = nil,
        type = "table_translator",
        tag = "",
        max_candidates = 5,
        priority = 300,
        min_input_length = 0,
        candidate_filter = function(cand, env)
            local char_len = utf8_len(cand.text)
            local context = env.engine.context
            if context:get_option("char") and char_len == 1 then return true end
            if context:get_option("word") and char_len > 1 then return true end
            return false
        end,
        candidate_config = {
            -- 【修改点】 default 改为 fallback
            fallback = { type = "table", start = 0, dynamic_end = true }
        },
        use_native_type = true
    },
    {
        name = "yin_engine",
        option = "yin",
        type = "script_translator",
        tag = "",
        max_candidates = 20,
        priority = -1,
        min_input_length = 0,
        filter = function(schema_id, input_len) 
            return schema_id ~= "wanxiang_pro" 
        end,
        candidate_config = {
            -- 【修改点】 default 改为 fallback
            fallback = { type = "pinyin", start = 0, dynamic_end = true }
        }
    },
    {
        name = "sentence",
        option = "sentence",
        type = "script_translator",
        tag = "",
        max_candidates = function(schema_id, env)
            if not env then return 10 end  -- 安全处理
            local context = env.engine.context
            local yin_enabled = context:get_option("yin")
            return (schema_id == "wanxiang_pro" and yin_enabled) and 1 or 50
        end,
        priority = 50,
        min_input_length = 4,
        filter = function(schema_id, input_len)
            return schema_id == "wanxiang_pro" or input_len >= 8
        end,
        candidate_filter = function(cand, env)
            local schema_id = env.engine.schema.schema_id
            if schema_id ~= "wanxiang_pro" then
                return cand.type == "completion" or cand.type == "sentence"
            end
            return true
        end,
        candidate_config = {
            wanxiang_pro = { type = "sentence", start = 0, dynamic_end = true },
            -- 【修改点】 default 改为 fallback
            fallback = { type = "sentence", start = 0, dynamic_end = true }
        },
        use_native_type = true
    },
    {
        name = "wx_english",
        option = "english_word",
        type = "table_translator",
        tag = "",
        max_candidates = 100,
        priority = 300,
        min_input_length = 0,
        filter = function(schema_id, input_len) 
            return schema_id ~= "wanxiang_pro" 
        end,
        candidate_config = {
            -- 【修改点】 default 改为 fallback
            fallback = { type = "table", start = 0, dynamic_end = true }
        },
        use_native_type = true
    },
}

-- 2. 缓存管理
local function get_translator(env, source)
    -- 翻译器绑定当前引擎和方案，切换后重新加载对应的 prism。
    local schema_id = env.engine.schema.schema_id
    if env.cache_schema ~= schema_id then
        env.cache_schema = schema_id
        env.translator_cache = {}
    end
    local translator_cache = env.translator_cache
    local name = source.name
    if not translator_cache[name] then
        local full_name = (source.type or "script_translator") .. "@" .. name
        translator_cache[name] = Component.Translator(env.engine, "", full_name)
    end
    return translator_cache[name]
end

-- 3. 辅助函数
local function create_candidate(env, source, cand, index, input_len, seg)
    local schema_id = env.engine.schema.schema_id
    -- 【修改点】调用时也由 .default 改为 .fallback
    local cfg = source.candidate_config[schema_id] or source.candidate_config.fallback
    
    local start_pos = seg.start + (cfg.start or 0)
    local length = cfg.dynamic_end and input_len or (cfg.end_pos or 0)
    local end_pos = math.min(seg.start + length, seg._end)
    local cand_type = source.use_native_type and cand.type or cfg.type
    
    local nc = Candidate(cand_type, start_pos, end_pos, cand.text, "")
    
    nc.quality = source.priority - index
    nc.comment = cand.comment and (cand.comment .. " " .. source.tag) or source.tag
    nc.preedit = cand.preedit or nc.preedit
    
    return nc
end

local function should_enable_source(source, context, schema_id, input_len)
    if source.option and not context:get_option(source.option) then return false end
    if input_len < (source.min_input_length or 0) then return false end
    if source.filter and not source.filter(schema_id, input_len) then return false end
    return true
end

-- 4. 核心入口
local function lua_translator(input, seg, env)
    local context = env.engine.context
    local schema_id = env.engine.schema.schema_id
    if input == "" then return end
    local input_len = #context.input
    -- 虎码的斜杠等特殊输入不交给整句翻译器，避免无候选时长时间回溯。
    local allow_sentence = schema_id == "wanxiang_pro" or input:match("^[a-z]+$")

    for _, source in ipairs(sources) do
        if (source.name ~= "sentence" or allow_sentence)
            and should_enable_source(source, context, schema_id, input_len) then
            local translator = get_translator(env, source)
            local translation = translator and translator:query(input, seg)
            
            if translation then
                local count = 0
                local filter = source.candidate_filter
                
                local max_cands = type(source.max_candidates) == "function" 
                                  and source.max_candidates(schema_id, env)
                                  or source.max_candidates
                
                for cand in translation:iter() do
                    if not filter or filter(cand, env) then
                        count = count + 1
                        yield(create_candidate(env, source, cand, count, #input, seg))
                        
                        if count >= max_cands then 
                            break 
                        end
                    end
                end
            end
        end
    end
end

return lua_translator
