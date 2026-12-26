-- Run from the repository root without opening any user database.
package.path = "./lua/?.lua;" .. package.path
rime_api = {get_user_data_dir=function() return "." end}
local filter = require("switch_filter")
local results = {}
function yield(c) results[#results+1] = c.text end
function Candidate(_, _, _, text) return {text=text} end
local seg = {start=0, has_tag=function(_, tag) return tag=="abc" end}
local ctx = {input="tzknbqt", caret_pos=7, get_option=function(_, name) return name=="sentence" end,
    composition={empty=function() return false end, back=function() return seg end}}
local schema = {config={get_string=function() return "" end}}
local env = {engine={schema=schema,context=ctx}}
local function check(id, first, expected)
    results = {}
    schema.schema_id = id
    filter.init(env)
    local item = {text=first, type="sentence", start=0, _end=7, to_shadow_candidate=function(s) return s end}
    filter.func({iter=function() return coroutine.wrap(function() coroutine.yield(item) end) end}, env)
    assert(table.concat(results, "/")==expected, id)
end
for _, id in ipairs({"tiger","mets","xumn"}) do
    check(id, "原首选", "原首选/阿瑠")
    check(id, "阿瑠", "阿瑠")
end
check("guanhuzheng", "原首选", "原首选")
check("wanxiang_pro", "原首选", "原首选")
ctx.caret_pos=2
check("tiger", "原首选", "原首选")
print("PASS tiger extensions")
