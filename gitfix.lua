-- Corrections Git : « Merde, je surdéveloppe » → « Merge sur develop », etc.
-- Ne s'applique que dans un contexte Git (verbe Git à proximité, ou « sur/dans … develop/main »).
local ACCENTS = { ["é"] = "e", ["è"] = "e", ["ê"] = "e", ["ë"] = "e", ["É"] = "e", ["È"] = "e",
  ["à"] = "a", ["â"] = "a", ["î"] = "i", ["ï"] = "i", ["ô"] = "o", ["û"] = "u", ["ù"] = "u", ["ç"] = "c" }
local function norm(w)
  w = w:lower()
  for a, b in pairs(ACCENTS) do w = w:gsub(a, b) end
  return (w:gsub("%p", ""))
end
local function set(list) local s = {} for _, v in ipairs(list) do s[v] = true end return s end
local MERGE_LIKE = set({ "merde", "merge", "merges", "merger", "mergez", "merj", "merch", "merdj",
  "emerge", "emergent", "emergez", "emerger", "marge" })
local GIT = set({ "commit", "commits", "commite", "commiter", "committe", "merge", "push", "pushe", "pull",
  "rebase", "checkout", "branche", "branch", "cherrypick", "pr", "squash", "deploy" })
local PLACE = set({ "sur", "dans", "vers", "branche" })
local function devLike(n)
  return n:match("^devel?opp?e?[rsz]?$") ~= nil or n == "developpe" or n == "developper" or n == "developpez"
end
local function surDev(n) return n:match("^surdevel?opp?e?[rsz]?$") ~= nil end
local function target(n) return devLike(n) or n == "main" end

local function keepCase(raw, word)
  local first = raw:sub(1, 1)
  if first:match("%u") then return word:sub(1, 1):upper() .. word:sub(2) end
  return word
end

local function gitfix(text)
  local raw, n = {}, {}
  for w in text:gmatch("%S+") do raw[#raw + 1] = w; n[#n + 1] = norm(w) end
  local out, drop = {}, {}
  local function gitNear(i, back)
    for j = math.max(1, i - back), i - 1 do if GIT[n[j]] or MERGE_LIKE[n[j]] and n[j] ~= "marge" then return true end end
    return false
  end
  for i = 1, #raw do
    local r, w = raw[i], n[i]
    local trail = r:match("[%p]*$") or ""
    local lead = r:match("^[%p]*") or ""
    local rep
    if MERGE_LIKE[w] and w ~= "merge" then
      -- merge-like suivi de « sur/dans develop|main » ou de « (je) surdéveloppe »
      local nx1, nx2, nx3 = n[i + 1] or "", n[i + 2] or "", n[i + 3] or ""
      local sd = surDev(nx1) or surDev(nx2) or surDev(nx3)
      if (PLACE[nx1] and target(nx2)) or sd
         or (nx1 == "et" and PLACE[nx2] and target(nx3)) or (w ~= "marge" and target(nx1) and gitNear(i, 6)) then
        rep = "merge"
        if sd and nx1 == "je" then drop[i + 1] = true; trail = trail:gsub(",", "") end
      end
    elseif surDev(w) and (gitNear(i, 3) or MERGE_LIKE[n[i - 1] or ""]) then
      rep = "sur develop"
    elseif devLike(w) and (r:gsub("%p", "")) ~= "develop" then
      local prev = n[i - 1] or ""
      if (PLACE[prev] or GIT[prev] or MERGE_LIKE[prev] or n[i + 1] == "main" or n[i + 1] == "et" and n[i + 2] == "main")
         and gitNear(i, 12) then
        rep = "develop"
      end
    end
    if not drop[i] then
      if rep then out[#out + 1] = lead .. keepCase(r:sub(#lead + 1), rep) .. trail
      else out[#out + 1] = r end
    end
  end
  return table.concat(out, " ")
end

-- Claude : Whisper écrit « cloud » (« prompt cloud code », « Cloud Desktop », « cloud.md », « le code MD »).
local PRODUCT = { code = "Code", desktop = "Desktop", ai = "AI", chrome = "Chrome", design = "Design",
  docs = "Docs", sonnet = "Sonnet", opus = "Opus", haiku = "Haiku", fable = "Fable", mythos = "Mythos",
  app = "app", max = "Max", pro = "Pro" }
local REAL_CLOUD_BEFORE = set({ "le", "du", "au", "en", "google", "dans", "un", "the", "via" })
local REAL_CLOUD_AFTER = set({ "run", "scheduler", "storage", "functions", "function", "sql", "build",
  "console", "platform", "computing", "provider" })

local function claudefix(text)
  local raw, n = {}, {}
  for w in text:gmatch("%S+") do raw[#raw + 1] = w; n[#n + 1] = norm(w) end
  local out, skip = {}, {}
  for i = 1, #raw do
    if not skip[i] then
      local r, w = raw[i], n[i]
      local lead = r:match("^[%p]*") or ""
      local trail = r:match("[%p]*$") or ""
      local nx, pv = n[i + 1] or "", n[i - 1] or ""
      if w == "cloudmd" or w == "claudemd" then
        out[#out + 1] = lead .. "CLAUDE.md" .. trail
      elseif (w == "code" or w == "cloud") and nx == "md" and (r:match("[%a]$")) then
        local t2 = (raw[i + 1]:match("[%p]*$") or "")
        out[#out + 1] = lead .. "CLAUDE.md" .. t2
        skip[i + 1] = true
      elseif w == "cloud" and PRODUCT[nx] then
        local t2 = (raw[i + 1]:match("[%p]*$") or "")
        local prodWord = PRODUCT[nx]
        out[#out + 1] = lead .. "Claude" .. trail .. " " .. prodWord .. t2
        skip[i + 1] = true
      elseif w == "cloud" and not REAL_CLOUD_BEFORE[pv] and not REAL_CLOUD_AFTER[nx] then
        out[#out + 1] = lead .. "Claude" .. trail
      else
        out[#out + 1] = r
      end
    end
  end
  return table.concat(out, " ")
end

return function(text) return claudefix(gitfix(text)) end
