-- 在仓库根目录运行 lua tests/regression.lua。所有写入均在新建的临时目录中。
package.path = "./lua/?.lua;" .. package.path
local root = assert(io.popen("mktemp -d")):read("*l")
assert(root and root:match("^/[%w%._/%-]+$"))
assert(os.execute("mkdir -p " .. root .. "/custom_phrase " .. root .. "/folder"))
rime_api = {get_user_data_dir = function() return root end, get_shared_data_dir = function() return root end}
local files = require("tiger_files")
local function signal()
    local s = {}
    function s:connect(fn)
        s.fire = fn
        return {disconnect = function() s.fire = nil end}
    end
    return s
end
local seg = {start=0, tags={}}
local ctx = {composition={empty=function() return false end, back=function() return seg end},
             commit_notifier=signal(), update_notifier=signal()}
local env = {engine={context=ctx, schema={schema_id="tiger", config={get_string=function() end}}}}
local selected
function Candidate(kind, _, _, text, comment)
    return {type=kind, text=text, comment=comment}
end
function yield(candidate) selected = candidate end
function ctx:get_selected_candidate() return selected end
function ctx:get_commit_text() return selected.text end
local function input(code, mod)
    ctx.input, seg._end, selected = code, #code, nil
    if ctx.update_notifier.fire then ctx.update_notifier.fire(ctx) end
    if mod then mod.func(code, seg, env) end
end
local function commit() ctx.commit_notifier.fire(ctx) end
local function finish(mod)
    mod.fini(env)
    assert(not ctx.commit_notifier.fire and not ctx.update_notifier.fire)
end

local wj = require("wj")
wj.init(env)
local src = root .. "/sample.txt"
local dst = root .. "/folder/sample.txt"
local data = "中文\0\r\n\n"
assert(files.write(src, data))
input("/wj+&sample&folder&", wj)
assert(selected.type=="tiger_file" and not files.exists(dst))
commit()
assert(files.read(dst)==data and files.read(src)==data)
input('/wjdel"sample"', wj)
assert(selected.type~="tiger_file")
input('/wjdel"sample2"', wj)
assert(selected.type=="tiger_file" and files.exists(dst))
input("")
assert(files.exists(dst))
input('/wjdel"sample2"', wj)
commit()
assert(files.exists(src) and not files.exists(dst))
input("/wj&sample&folder&", wj)
local rename = os.rename
os.rename = function() return nil, "模拟移动失败" end
commit()
os.rename = rename
assert(files.read(src)==data and not files.exists(dst))
input("/wj&sample&folder&", wj)
commit()
assert(not files.exists(src) and files.read(dst)==data)
input("/wj&sample&folder&", wj)
assert(selected.type~="tiger_file" and files.read(dst)==data)
input('/wjnew"../outside"', wj)
assert(selected.type~="tiger_file")
-- /zuci 更新词频时保留现有多码路径，跳过已有简词与生僻词。
assert(os.execute("mkdir -p " .. root .. "/dicts " .. root .. "/tiger_dicts " .. root .. "/zuci"))
local header = "# Tiger in-place repair v1\ncolumns: [text, weight, code]\n...\n"
assert(files.write(root .. "/zuci/tiger_only.dict.yaml", "...\n"))
assert(files.write(root .. "/tiger_dicts/tiger_rare.txt", "阿瑠\ttzknbqt\t1\n"))
assert(files.write(root .. "/tiger_dicts/tigress_ci.dict.yaml", "没办法\t3918\tkskg/\n堺雅人\t80\tgljr/\n"))
local names = {"jichu", "lianxiang", "duoyin", "shici", "diming"}
for _, name in ipairs(names) do
    local file = name .. ".pro.dict.yaml"
    assert(files.write(root .. "/dicts/" .. file, "...\r\n没办法\ta b c\t9\r\n阿瑠\ta b\t3\r\n堺雅人\ta b c\t2\r\n新词\tx y\t1\r\n"))
    assert(files.write(root .. "/zuci/" .. file, header .. "没办法\t8\ta b c\n没办法\t8\td e f\n"))
end
input("/zuci", wj)
assert(selected.type == "tiger_file")
commit()
input("/zuci", wj)
commit()
for _, name in ipairs(names) do
    local dest = root .. "/zuci/" .. name .. ".pro.dict.yaml"
    assert(files.read(dest) == header .. "没办法\t9\ta b c\n没办法\t9\td e f\n新词\t1\n")
    assert(files.exists(dest .. ".bak") and not files.exists(dest .. ".bak.1"))
end
finish(wj)

local stats = require("new_statistics")
stats.init(env)
input("/st", stats)
input("")
assert(not env.is_collecting)
input("/st", stats)
commit()
assert(env.is_collecting)
for _, text in ipairs({"→测试","※提示","◉提示","万象虎"}) do
    input("abcd")
    selected = {text=text}
    commit()
end
input("/", stats)
input("/en", stats)
assert(selected.text:find("总字数：6字") and env.is_collecting)
input("")
assert(env.is_collecting and not env.temp_stats.last_slash_time)
input("/en", stats)
commit()
assert(not env.is_collecting)
finish(stats)

local temp = require("temporary_word")
local words = root .. "/custom_phrase/jianci.lua"
local orig = 'return {["测试"]={code="abcd",time=1}}'
assert(files.write(words,orig))
temp.init(env)
input("/jcql")
temp.func(nil,env)
assert(selected.type=="tiger_clear" and files.read(words)==orig)
local write = files.write
files.write = function() return nil, "模拟保存失败" end
commit()
files.write = write
assert(env.permanent_user_words["测试"] and files.read(words)==orig)
commit()
assert(files.read(words..".bak")==orig and next(dofile(words))==nil)
finish(temp)

-- 写入和关闭失败都不能覆盖原件。
local open = io.open
for _, stage in ipairs({"write", "close"}) do
    io.open = function(path, mode)
        if mode ~= "wb" then return open(path, mode) end
        local f = assert(open(path, mode))
        return {
            write=function(_, data)
                if stage=="write" then return nil, "模拟写入失败" end
                return f:write(data)
            end,
            close=function()
                f:close()
                if stage=="close" then return nil, "模拟关闭失败" end
                return true
            end
        }
    end
    assert(not files.write(dst,"changed"))
    io.open = open
    assert(files.read(dst)==data)
end

local switch = require("set_schema_pro")
local config = root .. "/tiger.custom.yaml"
assert(files.write(config,"# 保留\npatch:\n    menu/page_size: 5\n"))
for _, code in ipairs({"/xumn","/shiba","/mets","/wxh"}) do
    switch(code,seg,env)
    local text = files.read(config)
    local _, count = text:gsub("\npatch:", "")
    assert(count==1 and text:find("    menu/page_size: 5",1,true) and text:find("    speller/algebra:",1,true))
end
local conflict = "patch:\n  speller/algebra: []\n"
assert(files.write(config,conflict))
switch("/mets",seg,env)
assert(files.read(config)==conflict)
local pro = root .. "/wanxiang_pro.custom.yaml"
for _, code in ipairs({"/abc","/znabc"}) do
    assert(files.write(pro,"patch:\n  speller/algebra:\n    __patch:\n      - wanxiang_algebra:/pro/小鹤双拼\n"))
    switch(code,seg,env)
    assert(files.read(pro):find("智能ABC"))
end
local filter = require("switch_filter")
local function check_punct(delimiter, raw, start, text, expected)
    local config = {get_string=function(_, key)
        assert(key=="speller/delimiter")
        return delimiter
    end}
    local e = {engine={schema={config=config}, context={input=raw}}}
    filter.init(e)
    local c = {type="punct", start=start, _end=start+1, text=text, comment=""}
    function c:to_shadow_candidate() return self end
    selected = nil
    filter.func({iter=function() return coroutine.wrap(function() coroutine.yield(c) end) end}, e)
    assert(selected and selected.text==expected, raw)
end
check_punct(" _", "jae_fm_vq_wi_bh", 3, "——", "")
check_punct(" _", "jae_fm_vq_wi_bh", 6, "——", "")
check_punct(" _", "_", 0, "——", "——")
check_punct(" _", "jae,fm", 3, "，", "，")
check_punct(" '", "jae_fm", 3, "——", "——")
print("PASS " .. root)
