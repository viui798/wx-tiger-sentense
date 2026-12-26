package.path = "./lua/?.lua;" .. package.path
local store = {}
package.loaded["wanxiang/userdb"] = {LevelDb=function(name)
    assert(name == "lua/ghz_learning")
    return {
        open=function() return true end,
        fetch=function(_, k) return store[k] end,
        update=function(_, k, v) store[k] = v end,
    }
end}
local learning = require("ghz_learning")
local props = {}
local seg = {start=0, _end=5, selected_index=0, has_tag=function(_, tag) return tag=="abc" end}
local ctx = {
    input="zhhbi", caret_pos=5, text="其父",
    get_property=function(_, key) return props[key] or "" end,
    get_commit_text=function(self) return self.text end,
    composition={empty=function() return false end, back=function() return seg end},
}
local function ranked()
    local out = {}
    _G.yield = function(c) out[#out+1] = c.text end
    local input = {iter=function()
        local items = {{"其父",5},{"虎娘",5},{"虎",3}}
        local i = 0
        return function()
            i=i+1
            if items[i] then return {text=items[i][1], start=0, _end=items[i][2]} end
        end
    end}
    learning.func(input, {engine={context=ctx}})
    return table.concat(out, "/")
end
assert(ranked()=="其父/虎娘/虎")
for _=1,20 do learning.record(ctx) end
ctx.text,seg.selected_index="虎娘",1
learning.record(ctx)
assert(ranked()=="虎娘/其父/虎")
ctx.text="其父"
learning.record(ctx)
assert(ranked()=="其父/虎娘/虎")
props.ghz_committed_raw,props.ghz_committed_text="vu","这"
learning.record(ctx)
assert(store.vuzhhbi:find("这其父",1,true))
props={}
ctx.input="/uuid"
learning.record(ctx)
assert(not store["/uuid"])
print("PASS ghz learning")
