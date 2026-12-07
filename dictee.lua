-- Dictée locale : whisper.cpp (serveur gardé en mémoire) + Hammerspoon.
--
-- ⌘D : démarre ; garder ⌘ enfoncé en parlant ; relâcher ⌘ : le texte complet
-- est collé d'un coup dans le champ actif puis envoyé (Entrée).
-- Échap pendant la dictée : annule.
--
-- Pendant la dictée, le texte s'affiche en direct dans une bulle au-dessus du
-- champ (en blanc ce qui est sûr, en gris ce qui peut encore changer). Rien
-- n'est tapé dans le champ tant que ⌘ est tenu : taper lettre par lettre avec
-- ⌘ enfoncé déclenchait des raccourcis (⌘A sélectionnait tout).
--
-- Rien ne se perd : audio et texte de chaque dictée vont dans historique/
-- (menu 🎙 dans la barre des menus). En cas d'échec ou de lenteur, la
-- transcription continue en fond et le texte arrive dans le presse-papier.
--
-- Le micro est capté en continu dans un tampon (tmp/stream.raw, remis à zéro
-- régulièrement, jamais transcrit hors dictée) : certains micros (Jabra…)
-- mettent ~1,5 s à livrer du son à chaque ouverture, ce qui mangeait le début
-- des phrases.
--
-- Fichiers propres à chaque Mac, jamais dans le dépôt : config.lua (écrit par
-- install.sh), settings.local.lua (réglages), vocab.local.txt (vocabulaire),
-- historique/, models/, tmp/.

----------------------------------------------------------------------
-- Réglages par défaut. Pour les changer sur un Mac, ne touche pas à ce
-- fichier (il est remplacé à chaque mise à jour) : mets tes valeurs dans
-- settings.local.lua, à côté, par exemple  return { PREFERRED_MIC = "Jabra" }
----------------------------------------------------------------------
local DEFAULTS = {
  USE_CMD_D       = true,   -- ⌘D : démarre, relâcher ⌘ : envoie
  USE_OPTION      = false,  -- Option gauche maintenue : enregistre, relâcher : envoie
  HOLD_KEYCODE    = 58,     -- 58 = Option gauche (61 = Option droite)
  HOLD_DELAY      = 0.2,    -- maintien minimal d'Option avant d'enregistrer
  LIVE            = true,   -- texte en direct dans la bulle
  LIVE_EVERY      = 0.7,    -- secondes entre deux passes en direct
  AUTO_SEND       = true,   -- false : colle sans appuyer sur Entrée
  SOUNDS          = true,   -- sons de début et de fin (sounds/start.wav, sounds/end.wav)
  LANGUAGE        = "fr",
  PREFERRED_MIC   = "",     -- nom (ou morceau de nom) du micro à utiliser ; vide : entrée par défaut
  PREROLL         = 0.4,    -- secondes gardées avant l'appui
  MIN_SECONDS     = 0.5,    -- en dessous : appui accidentel, ignoré
  MAX_SECONDS     = 300,    -- arrêt automatique après 5 min
  KEEP_AUDIO_DAYS = 7,      -- audio gardé 7 jours dans historique/ (le texte, toujours)
  CORRECTIONS     = true,   -- corrige « cloud code » → « Claude Code », « merde sur develop » → « merge sur develop »…
  AUTO_UPDATE     = true,   -- installe tout seul les nouvelles versions (git pull)
  PORT            = 8178,   -- port local du serveur whisper
}

----------------------------------------------------------------------
local HOME = os.getenv("HOME")
-- Dossier de ce fichier, où qu'il soit installé.
local DIR  = (debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$")) or (HOME .. "/Dictee")

local SET = {}
for k, v in pairs(DEFAULTS) do SET[k] = v end
do
  local ok, user = pcall(dofile, DIR .. "/settings.local.lua")
  if ok and type(user) == "table" then
    for k, v in pairs(user) do SET[k] = v end
  elseif hs.fs.attributes(DIR .. "/settings.local.lua") then
    print("[dictee] settings.local.lua illisible : " .. tostring(user))
  end
end

local USE_CMD_D, USE_OPTION, HOLD_KEYCODE, HOLD_DELAY = SET.USE_CMD_D, SET.USE_OPTION, SET.HOLD_KEYCODE, SET.HOLD_DELAY
local LIVE, LIVE_EVERY, AUTO_SEND, SOUNDS = SET.LIVE, SET.LIVE_EVERY, SET.AUTO_SEND, SET.SOUNDS
local LANGUAGE, PREFERRED_MIC, PREROLL = SET.LANGUAGE, SET.PREFERRED_MIC or "", SET.PREROLL
local MIN_SECONDS, MAX_SECONDS, KEEP_AUDIO_DAYS, PORT = SET.MIN_SECONDS, SET.MAX_SECONDS, SET.KEEP_AUDIO_DAYS, SET.PORT

-- Version minimale de l'installation (config.lua) dont ce code a besoin.
-- À augmenter quand une mise à jour demande de relancer install.sh.
local REQUIRED_INSTALL = 2
local INSTALL_CMD = "curl -fsSL https://raw.githubusercontent.com/windfall-apps/dictee/main/install.sh | bash"

local cfgOk, cfg = pcall(dofile, DIR .. "/config.lua")
if not cfgOk or type(cfg) ~= "table" then
  hs.alert.show("Dictée : installation incomplète. Relance l'installeur (voir README).", 8)
  print("[dictee] config.lua manquant : " .. tostring(cfg))
  return
end
cfg.tmp = cfg.tmp or (DIR .. "/tmp")
hs.fs.mkdir(cfg.tmp)

local SOX     = (cfg.rec:gsub("rec$", "sox"))
local SERVER  = (cfg.whisper:gsub("whisper%-cli$", "whisper-server"))
local URL     = "http://127.0.0.1:" .. PORT .. "/inference"
local STREAM  = cfg.tmp .. "/stream.raw"
local LIVEWAV = cfg.tmp .. "/live.wav"
local HIST    = DIR .. "/historique"
local JOURNAL = HIST .. "/journal.txt"
local BYTES_PER_SEC = 32000              -- 16 kHz, 16 bits, mono
local ROTATE_BYTES  = 30 * 1024 * 1024   -- ~16 min de tampon, puis remise à zéro
local KEY_D, KEY_ESC, KEY_RETURN = 2, 53, 36
-- Corrections (« Merde, je surdéveloppe » → « Merge sur develop »), seulement en contexte.
local gitfix = nil
if SET.CORRECTIONS then
  local okFix, f = pcall(dofile, DIR .. "/gitfix.lua")
  if okFix then gitfix = f else print("[dictee] gitfix.lua non chargé : " .. tostring(f)) end
end

local state = "idle"                     -- idle | recording | stopping | transcribing
local startOffset, startGen, startedAt, maxTimer
local streamGen, restartFast = 0, false
local cmdHold = false                    -- dictée lancée par ⌘D, arrêtée au relâchement de ⌘
local runId = 0                          -- ignore les réponses d'une dictée abandonnée
local swallowDUntil = 0                  -- ignore la touche D juste après une dictée
local live = { hyp = "", text = "", busy = false, timer = nil, task = nil, taskStarted = 0, app = "" }
hs.fs.mkdir(HIST)

local function now() return hs.timer.secondsSinceEpoch() end

local function fileSize(path)
  local a = hs.fs.attributes(path)
  return a and a.size or 0
end

local function frontBundle()
  local app = hs.application.frontmostApplication()
  return app and app:bundleID() or ""
end

-- Vocabulaire donné à Whisper : vocab.txt (commun) puis vocab.local.txt (le
-- tien, jamais écrasé). Les lignes qui commencent par # sont ignorées.
-- Whisper ne lit qu'environ 220 morceaux de mots : au-delà, le début saute.
local function readPrompt()
  local parts = {}
  for _, name in ipairs({ "vocab.txt", "vocab.local.txt" }) do
    local f = io.open(DIR .. "/" .. name, "r")
    if f then
      for line in f:lines() do
        if not line:match("^%s*#") then parts[#parts + 1] = line end
      end
      f:close()
    end
  end
  local txt = table.concat(parts, " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if txt == "" then return nil end
  return txt
end

-- Phrases que Whisper invente sur du silence en français.
local HALLUCINATIONS = { "amara%.org", "sous%-titr", "merci d'avoir regardé", "abonnez%-vous" }

local function clean(out)
  local t = out or ""
  t = t:gsub("%[[^%]]*%]", " ")          -- [BLANK_AUDIO], [Musique]…
  t = t:gsub("%([^%)]*musique[^%)]*%)", " ")
  t = t:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  local lower = t:lower()
  for _, p in ipairs(HALLUCINATIONS) do
    if lower:find(p) and #t < 80 then return "" end
  end
  if gitfix and t ~= "" then
    local ok, fixed = pcall(gitfix, t)
    if ok and fixed then t = fixed end
  end
  return t
end

-- Sons (marimba). Remplacer les deux fichiers pour en changer.
local SFX = {}
for _, n in ipairs({ "start", "end" }) do SFX[n] = hs.sound.getByFile(DIR .. "/sounds/" .. n .. ".wav") end
local function sound(name)
  if not SOUNDS then return end
  local s = SFX[name]
  if s then s:stop(); s:play() end
end

----------------------------------------------------------------------
-- Bulle au-dessus du champ
----------------------------------------------------------------------
local anchor = nil                       -- { rect = {x,y,w,h}, kind = "caret" | "field" }

local function focusedAnchor()
  -- Sans Accessibilité effective, chaque appel AX fait surgir la demande macOS.
  if not hs.accessibilityState() then return nil end
  local ok, res = pcall(function()
    local app = hs.application.frontmostApplication()
    if not app then return nil end
    local appEl = hs.axuielement.applicationElement(app)
    pcall(function() appEl:setTimeout(0.3) end)
    pcall(function() appEl:setAttributeValue("AXManualAccessibility", true) end)  -- applis Electron
    local el = appEl:attributeValue("AXFocusedUIElement")
    if not el then return nil end
    local range = el:attributeValue("AXSelectedTextRange")
    if range then
      local b = el:parameterizedAttributeValue("AXBoundsForRange", range)
      if b and b.h and b.h > 0 and (b.x ~= 0 or b.y ~= 0) then
        return { rect = { x = b.x, y = b.y, w = b.w or 1, h = b.h }, kind = "caret" }
      end
    end
    local pos, size = el:attributeValue("AXPosition"), el:attributeValue("AXSize")
    if pos and size and size.w and size.w > 0 then
      return { rect = { x = pos.x, y = pos.y, w = size.w, h = size.h }, kind = "field" }
    end
    return nil
  end)
  return ok and res or nil
end

local function tailChars(t, n)
  local cps = {}
  for _, cp in utf8.codes(t) do cps[#cps + 1] = cp end
  if #cps <= n then return t, false end
  local out = {}
  for i = #cps - n + 1, #cps do out[#out + 1] = utf8.char(cps[i]) end
  return table.concat(out), true
end

local function bubbleFrame(w, h)
  local f = hs.screen.mainScreen():frame()
  local x, y
  if anchor then
    local r = anchor.rect
    if anchor.kind == "field" and r.h > 200 then
      x, y = r.x + 12, r.y + r.h - h - 12            -- grande zone (terminal) : en bas à gauche, dedans
    else
      x = (anchor.kind == "caret") and (r.x - 10) or r.x
      y = r.y - h - 6                                 -- juste au-dessus
      if y < f.y then y = r.y + r.h + 6 end           -- pas de place : juste en dessous
    end
  else
    x, y = f.x + (f.w - w) / 2, f.y + f.h - h - 36
  end
  x = math.max(f.x + 4, math.min(x, f.x + f.w - w - 4))
  y = math.max(f.y + 4, math.min(y, f.y + f.h - h - 4))
  return { x = x, y = y, w = w, h = h }, f
end

-- mode : "rec" (point rouge) ou "fin" (point gris) ; stable/tentative : texte en direct.
local function showBubble(mode, stable, tentative)
  stable, tentative = stable or "", tentative or ""
  local full = stable .. ((stable ~= "" and tentative ~= "") and " " or "") .. tentative
  local w, h, body
  if full == "" then
    w, h = (mode == "rec") and 84 or 126, 24
    body = hs.styledtext.new((mode == "rec") and "Dictée" or "Finalisation…",
      { font = { size = 12 }, color = { white = 0.95 } })
  else
    local shown, cut = tailChars(full, 180)
    local stableShown = cut and "" or stable
    if cut then                                         -- coupe : tout en gris sauf la partie sûre visible
      local s = #full - #shown
      stableShown = (#stable > s) and stable:sub(s + 1) or ""
    end
    local rest = shown:sub(#stableShown + 1)
    body = hs.styledtext.new((cut and "…" or "") .. stableShown, { font = { size = 13 }, color = { white = 0.96 } })
      .. hs.styledtext.new(rest, { font = { size = 13 }, color = { white = 0.62 } })
    local f = hs.screen.mainScreen():frame()
    w = math.min(480, f.w - 8)
    local perLine = math.floor((w - 40) / 7)
    local _, n = full:gsub("[^\128-\191]", "")         -- nombre de caractères
    local lines = math.max(1, math.min(4, math.ceil(math.min(n, 181) / perLine)))
    h = 14 + lines * 18
  end
  local frame = bubbleFrame(w, h)
  if not DicteeBubble then
    DicteeBubble = hs.canvas.new(frame)
    DicteeBubble:level(hs.canvas.windowLevels.overlay)
    DicteeBubble:behavior({ "canJoinAllSpaces", "stationary" })
    DicteeBubble[1] = { type = "rectangle", action = "fill",
      roundedRectRadii = { xRadius = 12, yRadius = 12 }, fillColor = { white = 0.08, alpha = 0.9 } }
    DicteeBubble[2] = { type = "circle", action = "fill", center = { x = 14, y = 12 }, radius = 4 }
    DicteeBubble[3] = { type = "text", frame = { x = 24, y = 4, w = 100, h = 20 }, text = "" }
  end
  DicteeBubble:frame(frame)
  DicteeBubble[2].fillColor = (mode == "rec") and { red = 1, green = 0.27, blue = 0.27 } or { white = 0.6 }
  DicteeBubble[3].frame = { x = 24, y = 4, w = w - 32, h = h - 6 }
  DicteeBubble[3].text = body
  DicteeBubble:show()
end

local function hideBubble()
  if DicteeBubble then DicteeBubble:hide() end
end

----------------------------------------------------------------------
-- Insertion : collage en un bloc, une fois les touches de modification relâchées
----------------------------------------------------------------------
local function postKey(code)
  for _, down in ipairs({ true, false }) do
    local e = hs.eventtap.event.newKeyEvent({}, code, down)
    e:setFlags({})
    e:post()
  end
end

local function insertText(text, send, app)
  local function go(tries)
    local m = hs.eventtap.checkKeyboardModifiers()
    if (m.cmd or m.alt or m.shift or m.ctrl or m.fn) and tries < 60 then
      return hs.timer.doAfter(0.05, function() go(tries + 1) end)
    end
    if frontBundle() ~= app then
      hs.pasteboard.setContents(text)
      return hs.alert.show("Dictée : tu as changé d'appli, texte copié dans le presse-papier", 4)
    end
    local saved = hs.pasteboard.readAllData()
    hs.pasteboard.setContents(text)
    hs.timer.doAfter(0.05, function()
      hs.eventtap.keyStroke({ "cmd" }, "v", 0)
      hs.timer.doAfter(0.3, function()
        if send then postKey(KEY_RETURN) end
        hs.timer.doAfter(0.6, function()
          if saved and next(saved) then hs.pasteboard.writeAllData(saved) end
        end)
      end)
    end)
  end
  go(0)
end

----------------------------------------------------------------------
-- Historique : rien ne se perd
----------------------------------------------------------------------
local function newStamp() return os.date("%Y-%m-%d_%H%M%S") end

local function saveText(st, text)
  if not text or text == "" then return end
  local f = io.open(JOURNAL, "a")
  if not f then return end
  local when = st:sub(1, 10) .. " " .. st:sub(12, 13) .. ":" .. st:sub(14, 15) .. ":" .. st:sub(16, 17)
  f:write(when .. "\t" .. text .. "\n")
  f:close()
end

local function notify(title, body)
  hs.notify.new({ title = title, informativeText = body, withdrawAfter = 0 }):send()
end

----------------------------------------------------------------------
-- Transcription : serveur whisper (modèle en mémoire), repli whisper-cli
----------------------------------------------------------------------
local serverFast = false

local function startServer()
  if DicteeServer and DicteeServer:isRunning() then return end
  if not hs.fs.attributes(SERVER) then
    print("[dictee] whisper-server introuvable, repli sur whisper-cli (pas de direct)")
    return
  end
  DicteeServer = hs.task.new(SERVER, function(code, _, err)
    DicteeServer = nil
    print("[dictee] serveur whisper arrêté (code " .. tostring(code) .. ") " .. (err or ""):sub(-400))
    local delay = serverFast and 0.5 or 5
    serverFast = false
    hs.timer.doAfter(delay, startServer)
  end, { "-m", cfg.model, "--host", "127.0.0.1", "--port", tostring(PORT), "-t", "6", "-l", LANGUAGE })
  DicteeServer:start()
  print("[dictee] serveur whisper lancé sur le port " .. PORT)
end

-- Une requête bloquée bloque toutes les suivantes : on relance le serveur.
local function restartServer()
  if DicteeServer and DicteeServer:isRunning() then
    print("[dictee] serveur whisper bloqué, redémarrage")
    serverFast = true
    DicteeServer:terminate()
  end
end

local function cliTranscribe(path, cb)
  local args = { "-m", cfg.model, "-f", path, "-l", LANGUAGE, "-nt", "-np", "-t", "6" }
  local prompt = readPrompt()
  if prompt then table.insert(args, "--prompt"); table.insert(args, prompt) end
  local task = hs.task.new(cfg.whisper, function(code, out, err)
    if code ~= 0 then print("[dictee] whisper-cli stderr: " .. (err or "")); return cb(false, "") end
    cb(true, clean(out))
  end, args)
  task:start()
  return task
end

-- fallback = true : si le serveur ne répond pas, passe par whisper-cli (plus lent).
-- temperature_inc=0 : pas de nouvelles passes à température croissante, qui
-- pouvaient tourner des dizaines de secondes sur une longue dictée.
local function transcribeFile(path, fallback, cb, maxTime, onTask)
  local args = { "-s", "--max-time", tostring(maxTime or 30), "-F", "file=@" .. path,
                 "-F", "response_format=text", "-F", "temperature=0.0", "-F", "temperature_inc=0.0",
                 "-F", "language=" .. LANGUAGE }
  local prompt = readPrompt()
  if prompt then table.insert(args, "--form-string"); table.insert(args, "prompt=" .. prompt) end
  table.insert(args, URL)
  local task = hs.task.new("/usr/bin/curl", function(code, out)
    if code == 0 and out and not out:find('"error"') then return cb(true, clean(out)) end
    print("[dictee] serveur whisper : échec curl code " .. tostring(code))
    if code == 28 then restartServer() end                    -- 28 = délai dépassé
    if fallback then
      local t = cliTranscribe(path, cb)
      if onTask then onTask(t) end
      return
    end
    cb(false, "")
  end, args)
  task:start()
  if onTask then onTask(task) end
  return task
end

local function recover(st, path, partial)
  print("[dictee] récupération en arrière-plan : " .. path)
  cliTranscribe(path, function(ok, text)
    if ok and text ~= "" then
      saveText(st, text)
      hs.pasteboard.setContents(text)
      notify("Dictée récupérée", "Le texte complet est dans le presse-papier (⌘V) et dans l'historique.")
    else
      saveText(st, partial)
      notify("Dictée non transcrite", "L'audio est gardé : historique/" .. st .. ".wav")
    end
  end)
end

----------------------------------------------------------------------
-- Flux micro continu
----------------------------------------------------------------------
local function pickMic()
  local wanted = PREFERRED_MIC:lower()
  if wanted == "" then return hs.audiodevice.defaultInputDevice() end
  for _, d in ipairs(hs.audiodevice.allInputDevices()) do
    if d:name():lower():find(wanted, 1, true) then return d end
  end
  return hs.audiodevice.defaultInputDevice()
end

local function streamRunning()
  return DicteeStream ~= nil and DicteeStream:isRunning()
end

local function startStream()
  if streamRunning() then return end
  local mic = pickMic()
  if not mic then hs.timer.doAfter(5, startStream); return end
  streamGen = streamGen + 1
  DicteeStream = hs.task.new(SOX, function(code, _, err)
    DicteeStream = nil
    print("[dictee] flux micro arrêté (code " .. tostring(code) .. ") " .. (err or ""))
    local delay = restartFast and 0.2 or 5
    restartFast = false
    hs.timer.doAfter(delay, startStream)
  end, { "-q", "--buffer", "2048", "-t", "coreaudio", mic:name(),
         "-t", "raw", "-e", "signed-integer", "-b", "16", "-c", "1", "-r", "16000", STREAM })
  DicteeStream:start()
  local transport = mic.transportType and mic:transportType() or "?"
  print(string.format("[dictee] flux micro : %s (connexion %s, volume %s, muet %s)",
    mic:name(), tostring(transport), tostring(mic:inputVolume()), tostring(mic:inputMuted())))
  if transport == "Bluetooth" then
    hs.alert.show("Dictée : " .. mic:name() .. " est en Bluetooth (micro bas débit). Branche-le en USB.", 6)
  end
  if mic:inputMuted() then hs.alert.show("Dictée : le micro " .. mic:name() .. " est coupé") end
end

local function restartStream()
  if state ~= "idle" then return end
  if streamRunning() then restartFast = true; DicteeStream:terminate() else startStream() end
end

-- Copie l'audio depuis le début de la dictée dans un WAV. Renvoie la durée audio.
local function snapshot(path)
  if startGen ~= streamGen then return nil end
  local f = io.open(STREAM, "rb")
  if not f then return nil end
  local stopOffset = f:seek("end")
  stopOffset = stopOffset - stopOffset % 2
  f:seek("set", startOffset)
  local pcm = f:read(math.max(0, stopOffset - startOffset)) or ""
  f:close()
  local out = io.open(path, "wb")
  if not out then return nil end
  out:write(string.pack("<c4I4c4c4I4I2I2I4I4I2I2c4I4",
    "RIFF", 36 + #pcm, "WAVE", "fmt ", 16, 1, 1, 16000, BYTES_PER_SEC, 2, 16, "data", #pcm))
  out:write(pcm)
  out:close()
  return #pcm / BYTES_PER_SEC
end

----------------------------------------------------------------------
-- Texte en direct : partie sûre = mots identiques sur deux passes successives
----------------------------------------------------------------------
local function tokens(str)
  local t = {}
  for w in str:gmatch("%S+") do
    local key = (w:lower():gsub("%p", ""))
    if key == "" and #t > 0 then t[#t].raw = t[#t].raw .. " " .. w
    else t[#t + 1] = { raw = w, key = key } end
  end
  return t
end

local function onHypothesis(hyp)
  local a, b = tokens(live.hyp), tokens(hyp)
  live.hyp, live.text = hyp, hyp
  local n = 0
  while n < #a and n < #b and a[n + 1].key == b[n + 1].key do n = n + 1 end
  local s, r = {}, {}
  for i = 1, #b do
    if i <= n then s[#s + 1] = b[i].raw else r[#r + 1] = b[i].raw end
  end
  showBubble("rec", table.concat(s, " "), table.concat(r, " "))
end

----------------------------------------------------------------------
-- Dictée
----------------------------------------------------------------------
local function finish(msg)
  state = "idle"
  hideBubble()
  if msg then hs.alert.show(msg, 4) end
end

local function stopLive()
  if live.timer then live.timer:stop(); live.timer = nil end
  if live.task and live.task:isRunning() then live.task:terminate() end
  live.task, live.busy = nil, false
end

local function liveTick()
  if state ~= "recording" or live.busy then return end
  local secs = snapshot(LIVEWAV)
  if not secs or secs < 0.6 then return end
  live.busy = true
  live.taskStarted = now()
  live.task = transcribeFile(LIVEWAV, false, function(ok, text)
    live.busy = false
    live.task = nil
    if state == "recording" and ok and text ~= "" then onHypothesis(text) end
  end, math.floor(8 + secs * 0.15))
end

local function start()
  if state ~= "idle" then return end
  if not streamRunning() then
    startStream()
    hs.alert.show("Dictée : micro en cours d'ouverture, réessaie dans 2 s")
    return
  end
  local off = math.max(0, fileSize(STREAM) - math.floor(PREROLL * BYTES_PER_SEC))
  startOffset = off - off % 2
  startGen = streamGen
  startedAt = now()
  live.hyp, live.text, live.busy, live.app = "", "", false, frontBundle()
  anchor = focusedAnchor()
  print("[dictee] bulle : " .. (anchor and anchor.kind or "bas de l'écran"))
  state = "recording"
  showBubble("rec")
  sound("start")
  if LIVE then live.timer = hs.timer.doEvery(LIVE_EVERY, liveTick) end
  maxTimer = hs.timer.doAfter(MAX_SECONDS, function() DicteeStop() end)
end

local function stop()
  if state ~= "recording" then return end
  if maxTimer then maxTimer:stop(); maxTimer = nil end
  -- Une passe en direct en cours depuis plus de 4 s : le serveur est bloqué.
  local stuck = live.task and live.task:isRunning() and (now() - live.taskStarted) > 4
  stopLive()
  if stuck then restartServer() end
  state = "stopping"
  swallowDUntil = now() + 1.5
  sound("end")
  showBubble("fin", "", live.text)
  local duration = now() - startedAt
  local app, partial = live.app, live.text
  runId = runId + 1
  local myRun = runId
  hs.timer.doAfter(0.35, function()                     -- laisse sox vider son tampon
    if duration < MIN_SECONDS then return finish() end
    local st = newStamp()
    local arch = HIST .. "/" .. st .. ".wav"
    local secs = snapshot(arch)
    if not secs then return finish("Dictée : le micro a redémarré, recommence") end
    if secs < 0.3 then return finish("Dictée : aucun son capté") end
    state = "transcribing"
    local t0, finalTask = now(), nil
    -- Garde-fou : jamais bloqué sur « Finalisation… », et rien de perdu.
    DicteeWatch = hs.timer.doAfter(30 + secs, function()
      if state ~= "transcribing" or myRun ~= runId then return end
      runId = runId + 1
      if finalTask and finalTask:isRunning() then finalTask:terminate() end
      restartServer()
      finish("Dictée : ça prend du temps, je continue en fond et je te préviens")
      recover(st, arch, partial)
    end)
    local function done(ok, text)
      if myRun ~= runId or state ~= "transcribing" then return end
      if DicteeWatch then DicteeWatch:stop(); DicteeWatch = nil end
      print(string.format("[dictee] audio=%.1fs, final en %.2fs", secs, now() - t0))
      if not ok then
        finish("Dictée : échec, je réessaie en fond et je te préviens")
        return recover(st, arch, partial)
      end
      if text == "" then text = partial end
      if text == "" then return finish("Dictée : rien entendu") end
      saveText(st, text)
      finish()
      insertText(text, AUTO_SEND, app)
    end
    if stuck then
      finalTask = cliTranscribe(arch, done)               -- serveur en redémarrage : passe locale directe
    else
      transcribeFile(arch, true, done, math.floor(8 + secs * 0.25), function(t) finalTask = t end)
    end
  end)
end
DicteeStop = stop

local function cancel()
  if state ~= "recording" then return end
  if maxTimer then maxTimer:stop(); maxTimer = nil end
  stopLive()
  runId = runId + 1
  cmdHold = false
  swallowDUntil = now() + 1.5
  finish()
end

----------------------------------------------------------------------
-- Raccourcis
----------------------------------------------------------------------
local holdTimer, holding = nil, false
local function cancelHold() if holdTimer then holdTimer:stop(); holdTimer = nil end end
local function onlyAlt(f) return f.alt and not (f.cmd or f.ctrl or f.shift or f.fn) end

DicteeFlagsTap = hs.eventtap.new({ hs.eventtap.event.types.flagsChanged }, function(e)
  local flags = e:getFlags()
  if cmdHold and not flags.cmd then          -- ⌘ relâché : on envoie
    cmdHold = false
    if state == "recording" then stop() end
    return false
  end
  if not USE_OPTION then return false end
  if e:getKeyCode() ~= HOLD_KEYCODE then
    if holdTimer then cancelHold() end       -- un autre modificateur : c'est un combo
    return false
  end
  if onlyAlt(flags) and not holding then
    holding = true
    if state == "idle" then
      holdTimer = hs.timer.doAfter(HOLD_DELAY, function()
        holdTimer = nil
        if holding and state == "idle" then start() end
      end)
    end
  elseif not flags.alt and holding then
    holding = false
    cancelHold()
    if state == "recording" then stop() end
  end
  return false
end)

DicteeKeyTap = hs.eventtap.new({ hs.eventtap.event.types.keyDown }, function(e)
  local code = e:getKeyCode()
  if state == "recording" and code == KEY_ESC then cancel(); return true end
  -- D encore enfoncé (répétition) pendant ou juste après la dictée : ignoré.
  if code == KEY_D and (state ~= "idle" or now() < swallowDUntil) then return true end
  if holdTimer then cancelHold() end         -- ⌥+touche : on laisse passer
  return false
end)

DicteeFlagsTap:start()
DicteeKeyTap:start()

if USE_CMD_D then
  DicteeCmdD = hs.hotkey.bind({ "cmd" }, "d", function()
    if state ~= "idle" then return end
    if not hs.eventtap.checkKeyboardModifiers().cmd then return end
    start()
    if state == "recording" then cmdHold = true end
  end)
end

----------------------------------------------------------------------
-- Mises à jour automatiques (git) : vérifiées au démarrage puis toutes les
-- 6 h, installées entre deux dictées, jamais pendant.
----------------------------------------------------------------------
local GIT = "/usr/bin/git"
local isRepo = hs.fs.attributes(DIR .. "/.git") ~= nil

local function git(args, cb)
  local full = { "-C", DIR }
  for _, a in ipairs(args) do full[#full + 1] = a end
  local t = hs.task.new(GIT, function(code, out, err) cb(code, out or "", err or "") end, full)
  if not t or not t:start() then cb(-1, "", "git introuvable") end
end

local version = "?"
if isRepo then
  git({ "log", "-1", "--format=%h · %cd", "--date=format:%d/%m %H:%M" }, function(code, out)
    if code == 0 then version = (out:gsub("%s+$", "")) end
  end)
end

local function checkUpdate(manual)
  local function say(msg) if manual then hs.alert.show("Dictée : " .. msg, 4) end end
  if not isRepo then return say("pas installée via git, mise à jour impossible") end
  git({ "fetch", "--quiet" }, function(code)
    if code ~= 0 then return say("dépôt injoignable (pas de réseau ?)") end
    git({ "rev-list", "--count", "HEAD..@{u}" }, function(c2, out)
      local behind = tonumber((out:gsub("%s", ""))) or 0
      if c2 ~= 0 or behind == 0 then return say("déjà à jour") end
      git({ "status", "--porcelain", "--untracked-files=no" }, function(_, dirty)
        if dirty ~= "" then
          return say("fichiers du dépôt modifiés sur ce Mac, mise à jour manuelle (git pull)")
        end
        local function apply()
          if state ~= "idle" then return hs.timer.doAfter(30, apply) end
          git({ "pull", "--ff-only", "--quiet" }, function(c4, _, e4)
            if c4 ~= 0 then return notify("Dictée : mise à jour impossible", e4:sub(1, 200)) end
            hs.settings.set("dictee.justUpdated", true)
            hs.timer.doAfter(0.5, hs.reload)
          end)
        end
        apply()
      end)
    end)
  end)
end

----------------------------------------------------------------------
-- Menu « Dictées récentes » dans la barre des menus
----------------------------------------------------------------------
local function shorten(t, n)
  local out, i = {}, 0
  for _, cp in utf8.codes(t) do
    i = i + 1
    if i > n then out[#out + 1] = "…"; break end
    out[#out + 1] = utf8.char(cp)
  end
  return table.concat(out)
end

DicteeMenu = hs.menubar.new()
DicteeMenu:setTitle("🎙")
DicteeMenu:setTooltip("Dictées récentes")
DicteeMenu:setMenu(function()
  local lines, items = {}, {}
  local f = io.open(JOURNAL, "r")
  if f then
    for l in f:lines() do lines[#lines + 1] = l end
    f:close()
  end
  for i = #lines, math.max(1, #lines - 14), -1 do
    local when, text = lines[i]:match("^(.-)\t(.*)$")
    if text and text ~= "" then
      local label = when:sub(9, 10) .. "/" .. when:sub(6, 7) .. " " .. when:sub(12, 16)
      local ok, short = pcall(shorten, text, 70)
      items[#items + 1] = { title = label .. "   " .. (ok and short or text:sub(1, 70)), fn = function()
        hs.pasteboard.setContents(text)
        hs.alert.show("Dictée copiée")
      end }
    end
  end
  if #items == 0 then items[1] = { title = "Aucune dictée pour l'instant", disabled = true } end
  local function edit(name, template)
    local path = DIR .. "/" .. name
    if not hs.fs.attributes(path) then
      local f = io.open(path, "w")
      if f then f:write(template); f:close() end
    end
    hs.task.new("/usr/bin/open", nil, { "-e", path }):start()
  end
  items[#items + 1] = { title = "-" }
  items[#items + 1] = { title = "Ouvrir le dossier historique", fn = function()
    hs.task.new("/usr/bin/open", nil, { HIST }):start()
  end }
  items[#items + 1] = { title = "Modifier mon vocabulaire…", fn = function()
    edit("vocab.local.txt", "# Mots que la dictée doit bien écrire : noms propres, termes de métier…\n"
      .. "# Écris-les en phrases ou séparés par des virgules. Pris en compte à la dictée suivante.\n")
  end }
  items[#items + 1] = { title = "Modifier mes réglages…", fn = function()
    edit("settings.local.lua", "-- Tes réglages. Les noms possibles sont en haut de dictee.lua (DEFAULTS).\n"
      .. "-- Après modification : menu Hammerspoon > Reload Config.\nreturn {\n}\n")
  end }
  items[#items + 1] = { title = "-" }
  items[#items + 1] = { title = "Mettre à jour maintenant", fn = function() checkUpdate(true) end }
  items[#items + 1] = { title = "Version " .. version, disabled = true }
  return items
end)

-- Ménage : audio de plus de KEEP_AUDIO_DAYS jours (le journal texte reste).
do
  local limit = os.time() - KEEP_AUDIO_DAYS * 86400
  local ok, iter, dirobj = pcall(hs.fs.dir, HIST)
  if ok and iter then
    for name in iter, dirobj do
      if name:match("%.wav$") then
        local a = hs.fs.attributes(HIST .. "/" .. name)
        if a and a.modification < limit then os.remove(HIST .. "/" .. name) end
      end
    end
  end
end

----------------------------------------------------------------------
-- Démarrage
----------------------------------------------------------------------
-- Tue ce qu'un rechargement précédent a pu laisser tourner.
hs.execute("/usr/bin/pkill -f 'sox -q.*-t coreaudio' ; /usr/bin/pkill -f 'whisper-server.*--port " .. PORT .. "' ; true")

DicteeRotate = hs.timer.doEvery(60, function()
  if state == "idle" and fileSize(STREAM) > ROTATE_BYTES then restartStream() end
end)

hs.audiodevice.watcher.setCallback(function(ev)
  if ev == "dev#" then restartStream() end
end)
hs.audiodevice.watcher.start()

hs.timer.doAfter(0.3, startStream)
hs.timer.doAfter(0.5, startServer)

-- Hammerspoon se lance à l'ouverture de session (sinon plus de dictée après un redémarrage).
hs.autoLaunch(true)

-- Une mise à jour peut demander de relancer l'installeur (nouvel outil, nouveau modèle).
if (cfg.install_version or 1) < REQUIRED_INSTALL then
  notify("Dictée : une étape d'installation manque",
    "Ouvre le Terminal et colle : " .. INSTALL_CMD)
end
for _, bin in ipairs({ cfg.whisper, cfg.rec, cfg.model }) do
  if not hs.fs.attributes(bin) then
    notify("Dictée : fichier manquant", bin .. " — relance l'installeur : " .. INSTALL_CMD)
    break
  end
end

if hs.settings.get("dictee.justUpdated") then
  hs.settings.set("dictee.justUpdated", nil)
  git({ "log", "-1", "--format=%s" }, function(_, out)
    notify("Dictée mise à jour", (out:gsub("%s+$", "")))
  end)
end
if SET.AUTO_UPDATE then
  hs.timer.doAfter(20, function() checkUpdate(false) end)
  DicteeUpdate = hs.timer.doEvery(6 * 3600, function() checkUpdate(false) end)
end
hs.alert.show("Dictée prête : ⌘D en gardant ⌘, relâche ⌘ pour envoyer")
print("[dictee] prêt")
