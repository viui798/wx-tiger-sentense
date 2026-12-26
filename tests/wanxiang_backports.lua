-- 从仓库根目录运行 lua tests/wanxiang_backports.lua，无需用户数据库。
package.path = "./lua/?.lua;" .. package.path
local function yes() return true end
local function no() return false end
local function noop() end
local function key(repr, code)
    return {repr=function() return repr end, keycode=code or repr:byte(),
            ctrl=no, alt=no, super=no, release=no}
end
local db = {open=noop, fetch=function(self,k) return self[k] end,
            update=function(self,k,v) self[k]=v end}
package.loaded["wanxiang/userdb"] = {LevelDb=function() return db end}
package.loaded["wanxiang/wanxiang"] = {
    is_function_mode_active=no, is_in_radical_mode=yes,
    RIME_PROCESS_RESULTS={kNoop=2,kAccepted=1}
}
rime_api = {}
local ctx = {input="test",caret_pos=4,get_option=no,has_menu=yes,is_composing=yes,
             refresh_non_confirmed_composition=noop}
local cfg = {get_int=noop,get_bool=no,get_string=noop}
local env = {engine={context=ctx,schema={config=cfg}},settings={}}
local result
function Candidate(kind,start,stop,text,comment)
    return {type=kind,start=start,_end=stop,text=text,comment=comment,
            get_genuine=function(c) return c end}
end
function yield(c) result[#result+1]=c end
local function filter(mod, candidates)
    result={}
    mod.func({iter=function()
        return coroutine.wrap(function()
            for _,cand in ipairs(candidates) do coroutine.yield(cand) end
        end)
    end},env)
    return result
end

local comment = require("wanxiang/super_comment_preedit")
local function note(value)
    return filter(comment,{Candidate("phrase",0,4,"建",value)})[1].comment
end
assert(note("~u remaining")=="〔基本〕")
assert(note("jiàn;bu"):find("音jiàn"))
assert(note("")=="〔基本〕")

local seq = require("wanxiang/super_sequence")
seq.F.init(env)
local function english(text)
    return {Candidate("table",0,4,"测试",""), Candidate("english",0,4,text,"")}
end
ctx.get_selected_candidate=function() return english(" test ")[2] end
seq.P.func(key("Control+p"),env)
assert(filter(seq.F,english(" test "))[1].text==" test ")
assert(db.test:find("i=test p=1",1,true))
seq.P.func(key("a"),env)
assert(filter(seq.F,english("test"))[1].text=="test")
assert(filter(seq.F,english("test "))[1].text=="test ")
seq.F.fini()

-- 直接模拟已有预测候选，避免写入真实联想历史。
local predict = require("wanxiang/user_predict").P
local function upvalue(fn, name)
    for i=1,100 do
        local k,v=debug.getupvalue(fn,i)
        if k==name then return i,v end
    end
    error(name)
end
local slot = upvalue(predict.func,"is_predicting")
ctx.clear=function(self) self.input="" end
env.engine.commit_text=function(_,text) result=text end
for _,ch in ipairs({",",".","\\","?","!"}) do
    debug.setupvalue(predict.func,slot,true)
    ctx.input="›"
    local status = predict.func(key(ch),env)
    if ch=="\\" then assert(status==1 and result=="、") else assert(status==2) end
    assert(ctx.input=="" and not select(2,upvalue(predict.func,"is_predicting")))
end
for _,ch in ipairs({"-","=",";"," "}) do
    debug.setupvalue(predict.func,slot,true)
    ctx.input="›"
    predict.func(key(ch),env)
    assert(ctx.input=="›")
end

local proc = require("wanxiang/super_processor")
local _,letter = upvalue(proc.func,"handle_letter_select")
env.ls_active,env.kp_page_size=true,6
local seg={selected_index=7,menu={prepare=function() return 20 end}}
ctx.composition={empty=no,back=function() return seg end}
ctx.select=function(self,i) self.index=i end
assert(letter(key("w"),env,ctx) and ctx.index==7)
seg.selected_index=18
assert(letter(key("w"),env,ctx) and ctx.index==19)
assert(not letter(key("e"),env,ctx))

local partial=require("wanxiang/partial_commit")
ctx.input="jae_fm_vq_wi_bh"
ctx.get_selected_candidate=function() return {text="天气很好"} end
ctx.composition.toSegmentation=function() return {get_segments=function()
    return {{get_selected_candidate=function() return {text="今"} end},{_start=4}}
end} end
ctx.composition.spans=function() return {count=5,vertices={0,4,6,9,12,15}} end
ctx.update_notifier={connect=function(_,f) ctx.fire=f;return {disconnect=noop} end}
ctx.refresh_non_confirmed_composition=function(self) self.fire(self) end
cfg.get_string=function() return " _" end
env.engine.commit_text=function(_,text) result=text end
partial.init(env)
local ctrl1=key("1")
ctrl1.ctrl=yes
assert(partial.func(ctrl1,env)==1 and result=="今天" and ctx.input=="vq_wi_bh")
partial.fini(env)

-- 第二批移植：commit_rank 首选率/次选率统计与旧记录兼容
local rank = require("wanxiang/commit_rank")
local function make_rank_ctx(idx, empty_tail)
    local seg = {selected_index = idx, start = 0, _end = 2,
                 get_selected_candidate = function() return {text = "字"} end}
    if empty_tail then
        local tail = {selected_index = 0, start = 2, _end = 2}
        return {
            get_selected_candidate = noop,
            composition = {
                empty = no,
                back = function() return tail end,
                toSegmentation = function()
                    return {get_segments = function() return {seg, tail} end}
                end,
            },
        }
    end
    return {
        get_selected_candidate = function() return {text = "字"} end,
        composition = {empty = no, back = function() return seg end},
    }
end
assert(rank.read(make_rank_ctx(0)) == "first")
assert(rank.read(make_rank_ctx(1)) == "second")
assert(rank.read(make_rank_ctx(3)) == "other")
assert(rank.read(make_rank_ctx(1, true)) == "second")
assert(rank.read({composition = {empty = yes}}) == nil)
assert(rank.summary({cnt = 10}) == "首选率、次选率暂无数据")
assert(rank.summary({cnt = 100, first = 2, second = 1, other = 1}) == "首选率 50.0%  次选率 25.0%（4 条）")

-- 第二批移植：key_binder 混合 {option:...} 与 restore
local kb_opts = {tone_display = false}
local kb_sent = {}
local kb_hl = 2
local kb_seg = {selected_index = 2, has_tag = function(_, t) return t == "abc" end}
local kb_ctx = {
    input = "nihk",
    has_menu = yes,
    composition = {empty = no, back = function() return kb_seg end},
    get_option = function(_, k) return kb_opts[k] end,
    set_option = function(_, k, v) kb_opts[k] = v end,
    refresh_non_confirmed_composition = noop,
    highlight = function(_, i) kb_hl = i; kb_seg.selected_index = i end,
}
local function cfg_val(s) return {get_string = function() return s end} end
local kb_item = {
    get_map = function()
        local map = {
            match = cfg_val("^[A-Za-z].*$"),
            accept = cfg_val("Shift+Return"),
            send_sequence = cfg_val("{option:tone_display=true}{Control+Return}{option:tone_display=restore}"),
        }
        return {get_value = function(_, k) return map[k] end}
    end,
}
local kb_env = {
    engine = {
        context = kb_ctx,
        process_key = function(_, ev) kb_sent[#kb_sent + 1] = {ev = ev, tone = kb_opts.tone_display} end,
        schema = {config = {get_list = function() return {size = 1, get_at = function() return kb_item end} end}},
    },
}
function KeyEvent(s) return {repr = s, eq = function(a, b) return a.repr == b.repr end} end
function KeySequence(s) return {toKeyEvent = function() return {s} end} end
rime_api.regex_match = function(text, pat) return pat == "^[A-Za-z].*$" and text:match("^[A-Za-z]") ~= nil end
local kb = require("wanxiang/key_binder")
kb.init(kb_env)
assert(kb.func(KeyEvent("Shift+Return"), kb_env) == 1)
assert(#kb_sent == 1 and kb_sent[1].ev == "{Control+Return}" and kb_sent[1].tone == true)
assert(kb_opts.tone_display == false and kb_hl == 2)
kb_opts.tone_display = true
assert(kb.func(KeyEvent("Shift+Return"), kb_env) == 1)
assert(kb_opts.tone_display == true)

-- 第二批移植：super_english 智能空格与粘性缓冲
local eng = require("wanxiang/super_english")
local eng_update, eng_commit
local eng_ctx = {
    input = "hello",
    composition = {empty = yes},
    get_commit_text = function(self) return self.committed end,
    update_notifier = {connect = function(_, fn) eng_update = fn; return {disconnect = noop} end},
    commit_notifier = {connect = function(_, fn) eng_commit = fn; return {disconnect = noop} end},
}
local eng_cfg = {
    get_int = noop,
    get_bool = no,
    get_string = function(_, k)
        if k == "wanxiang_english/english_spacing" then return "smart" end
        if k == "speller/delimiter" then return " '" end
    end,
    get_double = function(_, k)
        if k == "wanxiang_english/spacing_timeout" then return 5 end
    end,
}
local eng_env = {engine = {context = eng_ctx, schema = {config = eng_cfg}}}
local function run_eng(input_str, text)
    eng_ctx.input = input_str
    eng_update(eng_ctx)
    local out = {}
    local saved_yield = yield
    yield = function(c) out[#out + 1] = c end
    eng.func({iter = function()
        return coroutine.wrap(function()
            coroutine.yield(Candidate("english", 0, #input_str, text, ""))
        end)
    end}, eng_env)
    yield = saved_yield
    return out[1].text
end
eng.init(eng_env)
assert(run_eng("hello", "hello") == "hello")
eng_ctx.committed = "hello"; eng_commit(eng_ctx)
assert(run_eng("world", "world") == " world")
-- 路径/斜杠结尾触发粘性缓冲，后续两个英文不自动补空格
eng_ctx.committed = "usr/"; eng_commit(eng_ctx)
assert(run_eng("bin", "bin") == "bin")
eng_ctx.committed = "bin"; eng_commit(eng_ctx)
assert(run_eng("env", "env") == "env")
eng_ctx.committed = "env"; eng_commit(eng_ctx)
assert(run_eng("foo", "foo") == "foo")
eng_ctx.committed = "foo"; eng_commit(eng_ctx)
assert(run_eng("bar", "bar") == " bar")
eng.fini(eng_env)

-- 全量移植：random_tools / number_conversion / unicode_conversion 与兼容包装
local rt = require("wanxiang/random_tools")
local rt_env = {engine = {context = ctx, schema = {config = {
    get_string = function(_, k)
        local m = {
            ["random_tools/uuid"] = "/uuid",
            ["random_tools/uuid7"] = "/uuidq",
            ["random_tools/ulid"] = "/ulid",
            ["random_tools/password"] = "/mima",
            ["random_tools/password_lengths"] = "8,12",
        }
        return m[k]
    end,
}}}}
rt.init(rt_env)
local function run_trans(mod, input_str, t_env)
    local out = {}
    local saved_yield = yield
    yield = function(c) out[#out + 1] = c end
    mod.func(input_str, {start = 0, _end = #input_str, tags = {}, has_tag = no}, t_env)
    yield = saved_yield
    return out
end
local uuids = run_trans(rt, "/uuid", rt_env)
assert(#uuids >= 1 and uuids[1].text:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"))
local pws = run_trans(rt, "/mima", rt_env)
assert(#pws >= 2 and #pws[1].text == 8 and #pws[2].text == 12)

-- number_translator 兼容包装 -> number_conversion
local num_t = require("wanxiang/number_translator")
function Set(t) return t end
local num_seg = {start = 0, _end = 5, tags = setmetatable({}, {__add = function(a) return a end})}
local num_env = {engine = {
    context = {composition = {back = function() return num_seg end}},
    schema = {config = {get_string = function(_, k)
        if k == "recognizer/patterns/number" then return "^R(-|-?[0-9]+[.:]?[0-9]*)$" end
    end}},
}}
local nums = {}
do
    local saved_yield = yield
    yield = function(c) nums[#nums + 1] = c.text end
    num_t("R1234", num_seg, num_env)
    yield = saved_yield
end
assert(#nums >= 2 and table.concat(nums, "|"):find("一千二百三十四", 1, true))

-- unicode 兼容包装 -> unicode_conversion.T
local uni_t = require("wanxiang/unicode")
local uni_env = {engine = {
    context = ctx,
    schema = {config = {get_string = function(_, k)
        if k == "recognizer/patterns/unicode" then return "^U([0-9A-Fa-f]*|.*)$" end
    end}},
}}
uni_t.init(uni_env)
local unis = run_trans(uni_t, "U4e2d", uni_env)
assert(#unis >= 1 and unis[1].text == "中")

-- unicode_conversion.P 放行 U/R 前缀数字输入，避免 1-6 被选字键截断
local uni_p = require("wanxiang/unicode_conversion").P
local up_ctx = {
    input = "U",
    push_input = function(self, ch) self.input = self.input .. ch end,
    update_notifier = {connect = function() return {disconnect = noop} end},
}
local up_env = {engine = {
    context = up_ctx,
    schema = {config = {get_string = function(_, k)
        if k == "unicode/key" then return "Control+u" end
        if k == "recognizer/patterns/unicode" then return "^U([0-9A-Fa-f]*|.*)$" end
    end}},
}}
uni_p.init(up_env)
local function ascii_key(ch)
    local k = key(ch, ch:byte())
    k.eq = no
    return k
end
assert(uni_p.func(ascii_key("4"), up_env) == 1 and up_ctx.input == "U4")
up_ctx.input = "R"
assert(uni_p.func(ascii_key("1"), up_env) == 1 and up_ctx.input == "R1")
assert(uni_p.func(ascii_key("."), up_env) == 1 and up_ctx.input == "R1.")
uni_p.fini(up_env)

-- 官虎整：ghz_early_commit 稳定前缀提前上屏
local ec = require("ghz_early_commit")
local ec_committed = {}
local ec_update_cb
local ec_state = {input = "", text = "", verts = {}}
local props = {}
local ec_ctx = {
    get_property = function(_, key) return props[key] or "" end,
    set_property = function(_, key, value) props[key] = value end,
    get_option = function(_, k) return k == "early_commit" end,
    get_selected_candidate = function() return {text = ec_state.text, _end = #ec_state.input} end,
    composition = {
        empty = function() return ec_state.input == "" end,
        back = function()
            return {
                start = 0,
                selected_index = 0,
                has_tag = function(_, t) return t == "abc" end,
                menu = {
                    empty = no,
                    prepare = function() return 1 end,
                    get_candidate_at = function() return {text = ec_state.text, _end = #ec_state.input} end,
                },
            }
        end,
        spans = function() return {vertices = ec_state.verts} end,
    },
    update_notifier = {connect = function(_, fn) ec_update_cb = fn; return {disconnect = noop} end},
    commit_notifier = {connect = function() return {disconnect = noop} end},
}
setmetatable(ec_ctx, {
    __index = function(_, k)
        if k == "input" then return ec_state.input end
        if k == "caret_pos" then return #ec_state.input end
    end,
    __newindex = function(_, k, v)
        if k == "input" then ec_state.input = v end
    end,
})
local ec_env = {engine = {
    context = ec_ctx,
    commit_text = function(_, t) ec_committed[#ec_committed + 1] = t end,
    schema = {config = {get_int = noop}},
}}
ec.init(ec_env)
for _, step in ipairs({
    {"vu", "这", {0, 2}},
    {"vuot", "这是", {0, 2, 4}},
    {"vuotf", "这是一", {0, 2, 4, 5}},
}) do
    ec_state.input, ec_state.text, ec_state.verts = step[1], step[2], step[3]
    ec_update_cb(ec_ctx)
end
assert(#ec_committed == 1 and ec_committed[1] == "这" and ec_state.input == "otf",
    tostring(ec_committed[1]) .. "|" .. ec_state.input)
assert(props.ghz_committed_raw == "vu" and props.ghz_committed_text == "这")
ec_state.input = ""
ec_update_cb(ec_ctx)
assert(props.ghz_committed_raw == "" and props.ghz_committed_text == "")
-- 横排与竖排都直接移动高亮，不发送方向键或确认候选。
local seg = ec_ctx.composition:back()
seg.menu.prepare = function(_, n) return math.min(n, 4) end
ec_ctx.composition.back = function() return seg end
rawset(ec_ctx, "has_menu", function() return true end)
rawset(ec_ctx, "highlight", function(_, n) seg.selected_index = n end)
local tab = {keycode=0xff09, release=no, ctrl=no, alt=no, super=no, shift=no}
assert(ec.func(tab, ec_env) == 1 and seg.selected_index == 1)
tab.keycode = 0xfe20
assert(ec.func(tab, ec_env) == 1 and seg.selected_index == 0)
assert(#ec_committed == 1)
ec.fini(ec_env)

print("PASS wanxiang backports")
