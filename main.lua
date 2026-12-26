require "import"
import "android.widget.*"
import "android.view.*"
import "android.media.MediaPlayer"
import "android.media.AudioAttributes"
import "android.media.PlaybackParams"
import "android.os.Handler"
import "android.os.Looper"
import "android.os.Build"
import "android.content.Intent"
import "android.content.ClipData"
import "android.content.ClipboardManager"
import "android.content.Context"
import "android.net.Uri"

local mp = nil
local radioMp = nil
local currentPlayMode = "surah"
local currentSurahIndex = 1
local currentParaIndex = 1
local currentQariIndex = 1
local currentParaQariIndex = 1
local isPrepared = false
local radioPrepared = false
local currentSourceIndex = 1
local activePlayToken = 0
local radioPlayToken = 0
local uiHandler = Handler(Looper.getMainLooper())
local mainContext = nil
local mainDialog = nil
local PREFS_NAME = "tafheem_quran_prefs"
local PREF_QARI_KEY = "selected_qari_index"
local PREF_PARA_QARI_KEY = "selected_para_qari_index"
local PREF_FAVS_KEY = "favorite_surahs"
local PREF_SPEED_KEY = "playback_speed_idx"
local PREF_AUTO_NEXT_KEY = "auto_next_enabled"
local PREF_ANNOUNCE_KEY = "announce_enabled"
local PREF_REPEAT_MODE_KEY = "repeat_mode"
local PREF_RESUME_POS_KEY = "resume_position_enabled"
local PREF_DEFAULT_TAB_KEY = "default_start_tab"
local PREF_SERVER_PREF_KEY = "server_pref"
local PREF_SEEK_STEP_KEY = "seek_step_sec"
local PREF_LAST_MODE_KEY = "last_mode"
local PREF_LAST_INDEX_KEY = "last_index"
local PREF_LAST_POS_KEY = "last_pos_ms"
local QURAN_TRANSLATION_RADIO_URL = "https://whmsonic.radio.gov.pk:7002/stream?type=http&nocache=12"

local speeds = { 0.75, 1.0, 1.25, 1.5, 2.0, 3.0 }
local seekSteps = { 10, 15, 30 }
local repeatModes = { "Off", "One", "List" }
local serverPrefs = { "Auto", "Primary", "Backup" }

local currentSpeedIdx = 2
local seekStepIdx = 1
local repeatModeIdx = 1
local resumePositionEnabled = true
local defaultStartTab = "surah"
local serverPrefIdx = 1
local autoNextEnabled = true
local announceEnabled = true
local sleepTimerMinutes = 0
local sleepTimerRunnable = nil
local favoriteSurahs = {}
local lastPlayedMode = "surah"
local lastPlayedIndex = 1
local lastPlayedPosMs = 0
local positionSaveRunnable = nil

local function getHiddenWhatsAppNumber()
  local parts = { "92", "341", "978", "0071" }
  return table.concat(parts)
end

local function getContextSafe(fallbackView)
  if activity ~= nil then return activity end
  if mainContext ~= nil then return mainContext end
  if fallbackView ~= nil then
    local ok, ctx = pcall(function() return fallbackView.getContext() end)
    if ok and ctx ~= nil then return ctx end
  end
  return nil
end

local function announceText(text, targetView)
  if not announceEnabled then return end
  if text == nil or tostring(text) == "" then return end
  pcall(function()
    local v = targetView
    if v == nil and mainDialog ~= nil then
      local win = mainDialog.getWindow()
      if win ~= nil then v = win.getDecorView() end
    end
    if v ~= nil and Build.VERSION.SDK_INT >= 16 then
      v.announceForAccessibility(tostring(text))
    end
  end)
end

local function showToast(msg, fallbackView)
  pcall(function()
    local ctx = getContextSafe(fallbackView)
    if ctx ~= nil then
      Toast.makeText(ctx, tostring(msg), Toast.LENGTH_SHORT).show()
    end
  end)
  announceText(msg, fallbackView)
end

local function stopPositionSaver()
  if positionSaveRunnable ~= nil then
    pcall(function() uiHandler.removeCallbacks(positionSaveRunnable) end)
    positionSaveRunnable = nil
  end
end

local function saveLastPlaybackState(mode, index, posMs)
  if mode ~= nil then lastPlayedMode = mode end
  if index ~= nil then lastPlayedIndex = index end
  if posMs ~= nil and posMs >= 0 then lastPlayedPosMs = posMs end
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      local prefs = ctx.getSharedPreferences(PREFS_NAME, 0)
      local editor = prefs.edit()
      editor.putString(PREF_LAST_MODE_KEY, tostring(lastPlayedMode))
      editor.putInt(PREF_LAST_INDEX_KEY, tonumber(lastPlayedIndex) or 1)
      editor.putInt(PREF_LAST_POS_KEY, tonumber(lastPlayedPosMs) or 0)
      editor.apply()
    end
  end)
end

local function startPositionSaver()
  stopPositionSaver()
  positionSaveRunnable = luajava.createProxy("java.lang.Runnable", {
    run = function()
      pcall(function()
        if isPrepared and mp ~= nil and mp.isPlaying() then
          local pos = mp.getCurrentPosition()
          local idx = (currentPlayMode == "para") and currentParaIndex or currentSurahIndex
          saveLastPlaybackState(currentPlayMode, idx, pos)
        end
      end)
      if positionSaveRunnable ~= nil then
        uiHandler.postDelayed(positionSaveRunnable, 5000)
      end
    end
  })
  uiHandler.postDelayed(positionSaveRunnable, 5000)
end

local function stopRadioSafely()
  radioPlayToken = radioPlayToken + 1
  radioPrepared = false
  local current = radioMp
  radioMp = nil
  if current ~= nil then
    pcall(function()
      if current.isPlaying() then
        current.stop()
      end
    end)
    pcall(function()
      current.reset()
      current.release()
    end)
  end
end

local function stopMediaSafely()
  stopPositionSaver()
  if isPrepared and mp ~= nil then
    pcall(function()
      local pos = mp.getCurrentPosition()
      local idx = (currentPlayMode == "para") and currentParaIndex or currentSurahIndex
      saveLastPlaybackState(currentPlayMode, idx, pos)
    end)
  end
  activePlayToken = activePlayToken + 1
  isPrepared = false
  local current = mp
  mp = nil
  if current ~= nil then
    pcall(function()
      if current.isPlaying() then
        current.stop()
      end
    end)
    pcall(function()
      current.reset()
      current.release()
    end)
  end
  stopRadioSafely()
end

local function cancelSleepTimer()
  sleepTimerMinutes = 0
  if sleepTimerRunnable ~= nil then
    pcall(function() uiHandler.removeCallbacks(sleepTimerRunnable) end)
    sleepTimerRunnable = nil
  end
end

local function setSleepTimer(minutes)
  cancelSleepTimer()
  sleepTimerMinutes = minutes or 0
  if sleepTimerMinutes <= 0 then
    showToast("Sleep Timer off", nil)
    return
  end
  local delayMs = sleepTimerMinutes * 60 * 1000
  sleepTimerRunnable = luajava.createProxy("java.lang.Runnable", {
    run = function()
      sleepTimerMinutes = 0
      sleepTimerRunnable = nil
      stopMediaSafely()
      showToast("Sleep Timer finished. Playback stopped.", nil)
    end
  })
  uiHandler.postDelayed(sleepTimerRunnable, delayMs)
  showToast("Sleep Timer set for " .. tostring(sleepTimerMinutes) .. " minutes", nil)
end

local function applyPlaybackSpeed(player)
  if player == nil then return end
  if Build.VERSION.SDK_INT >= 23 then
    pcall(function()
      local rate = speeds[currentSpeedIdx] or 1.0
      local wasPlaying = false
      pcall(function() wasPlaying = player.isPlaying() end)
      local params = PlaybackParams()
      params.setSpeed(rate)
      player.setPlaybackParams(params)
      if not wasPlaying then
        pcall(function() player.pause() end)
      end
    end)
  end
end

local function closeExtensionSafely(aboutDlg)
  cancelSleepTimer()
  stopMediaSafely()
  if aboutDlg ~= nil then
    pcall(function() aboutDlg.dismiss() end)
  end
  if mainDialog ~= nil then
    pcall(function() mainDialog.dismiss() end)
  end
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      if ctx.finish ~= nil then
        pcall(function() ctx.finish() end)
      end
    end
  end)
end

local function openWhatsAppAndCloseExtension(prefillText, aboutDlg)
  local phone = getHiddenWhatsAppNumber()
  local encoded = ""
  if prefillText ~= nil and prefillText ~= "" then
    encoded = "?text=" .. tostring(prefillText):gsub(" ", "%%20")
  end
  local url = "https://wa.me/" .. phone .. encoded

  closeExtensionSafely(aboutDlg)

  pcall(function()
    local intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
    intent.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      ctx.startActivity(intent)
    end
  end)
end

local surahs = {
  "1. Al-Fatihah", "2. Al-Baqarah", "3. Aal-E-Imran", "4. An-Nisa", "5. Al-Ma'idah",
  "6. Al-An'am", "7. Al-A'raf", "8. Al-Anfal", "9. At-Tawbah", "10. Yunus",
  "11. Hud", "12. Yusuf", "13. Ar-Ra'd", "14. Ibrahim", "15. Al-Hijr",
  "16. An-Nahl", "17. Al-Isra", "18. Al-Kahf", "19. Maryam", "20. Ta-Ha",
  "21. Al-Anbiya", "22. Al-Hajj", "23. Al-Mu'minun", "24. An-Nur", "25. Al-Furqan",
  "26. Ash-Shu'ara", "27. An-Naml", "28. Al-Qasas", "29. Al-Ankabut", "30. Ar-Rum",
  "31. Luqman", "32. As-Sajdah", "33. Al-Ahzab", "34. Saba", "35. Fatir",
  "36. Ya-Sin", "37. As-Saffat", "38. Sad", "39. Az-Zumar", "40. Ghafir",
  "41. Fussilat", "42. Ash-Shura", "43. Az-Zukhruf", "44. Ad-Dukhan", "45. Al-Jathiyah",
  "46. Al-Ahqaf", "47. Muhammad", "48. Al-Fath", "49. Al-Hujurat", "50. Qaf",
  "51. Adh-Dhariyat", "52. At-Tur", "53. An-Najm", "54. Al-Qamar", "55. Ar-Rahman",
  "56. Al-Waqi'ah", "57. Al-Hadid", "58. Al-Mujadila", "59. Al-Hashr", "60. Al-Mumtahanah",
  "61. As-Saff", "62. Al-Jumu'ah", "63. Al-Munafiqun", "64. At-Taghabun", "65. At-Talaq",
  "66. At-Tahrim", "67. Al-Mulk", "68. Al-Qalam", "69. Al-Haqqah", "70. Al-Ma'arij",
  "71. Nuh", "72. Al-Jinn", "73. Al-Muzzammil", "74. Al-Muddaththir", "75. Al-Qiyamah",
  "76. Al-Insan", "77. Al-Mursalat", "78. An-Naba", "79. An-Nazi'at", "80. Abasa",
  "81. At-Takwir", "82. Al-Infitar", "83. Al-Mutaffifin", "84. Al-Inshiqaq", "85. Al-Buruj",
  "86. At-Tariq", "87. Al-A'la", "88. Al-Ghashiyah", "89. Al-Fajr", "90. Al-Balad",
  "91. Ash-Shams", "92. Al-Layl", "93. Ad-Duhaa", "94. Ash-Sharh", "95. At-Tin",
  "96. Al-Alaq", "97. Al-Qadr", "98. Al-Bayyinah", "99. Az-Zalzalah", "100. Al-Adiyat",
  "101. Al-Qari'ah", "102. At-Takathur", "103. Al-Asr", "104. Al-Humazah", "105. Al-Fil",
  "106. Quraysh", "107. Al-Ma'un", "108. Al-Kawthar", "109. Al-Kafirun", "110. An-Nasr",
  "111. Al-Masad", "112. Al-Ikhlas", "113. Al-Falaq", "114. An-Nas"
}

local medinanSurahs = {
  [2]=true, [3]=true, [4]=true, [5]=true, [8]=true, [9]=true, [13]=true, [22]=true,
  [24]=true, [33]=true, [47]=true, [48]=true, [49]=true, [55]=true, [57]=true, [58]=true,
  [59]=true, [60]=true, [61]=true, [62]=true, [63]=true, [64]=true, [65]=true, [66]=true,
  [76]=true, [98]=true, [110]=true
}

local paras = {
  "Juz 1", "Juz 2", "Juz 3", "Juz 4", "Juz 5",
  "Juz 6", "Juz 7", "Juz 8", "Juz 9", "Juz 10",
  "Juz 11", "Juz 12", "Juz 13", "Juz 14", "Juz 15",
  "Juz 16", "Juz 17", "Juz 18", "Juz 19", "Juz 20",
  "Juz 21", "Juz 22", "Juz 23", "Juz 24", "Juz 25",
  "Juz 26", "Juz 27", "Juz 28", "Juz 29", "Juz 30"
}

local reciters = {
  {
    name = "Mishary Rashid Al-Afasy",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/afs/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/mishaari_rashid_al_afasy/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.alafasy/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Abdur-Rahman As-Sudais",
    urls = function(num3, index)
      return {
        "https://server11.mp3quran.net/sds/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abdurrahmaan_as-sudais/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.abdurrahmaansudais/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Sa'ud Ash-Shuraym",
    urls = function(num3, index)
      return {
        "https://server7.mp3quran.net/shur/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/saood_ash-shuraym/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.saoodshuraym/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Maher Al-Muaiqly",
    urls = function(num3, index)
      return {
        "https://server12.mp3quran.net/maher/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/maher_al_muaiqly/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.mahermuaiqly/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "AbdulBaset AbdulSamad",
    urls = function(num3, index)
      return {
        "https://server7.mp3quran.net/basit/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abdul_basit_murattal/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.abdulbasitmurattal/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Saad Al-Ghamdi",
    urls = function(num3, index)
      return {
        "https://server7.mp3quran.net/s_gmd/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/saad_al-ghamdi/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.saadalghamdi/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Abu Bakr Al-Shatri",
    urls = function(num3, index)
      return {
        "https://server11.mp3quran.net/shatri/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abu_bakr_ash-shaatree/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.shaatree/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Hani Ar-Rifai",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/hani/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/hani_ar-rifai/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.hanirifai/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Fares Abbad",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/frs_a/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/fares_abbad/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Yasser Al-Dosari",
    urls = function(num3, index)
      return {
        "https://server11.mp3quran.net/yasser/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/yasser_ad-dussary/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Muhammad Ayyub",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/ayyub/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/muhammad_ayyoob/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.muhammadayyoub/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Nasser Al-Qatami",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/qtm/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/nasser_alqatami/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Muhammad Siddiq Al-Minshawi",
    urls = function(num3, index)
      return {
        "https://server10.mp3quran.net/minsh/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/muhammad_siddeeq_al-minshaawee/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.minshawi/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Mahmoud Khalil Al-Husary",
    urls = function(num3, index)
      return {
        "https://server13.mp3quran.net/husr/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/mahmoud_khaleel_al-husary/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.husary/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Ahmed Al-Ajmy",
    urls = function(num3, index)
      return {
        "https://server10.mp3quran.net/ajm/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/ahmed_ibn_ali_al-ajamy/" .. num3 .. ".mp3",
        "https://cdn.islamic.network/quran/audio-surah/128/ar.alajmy/" .. index .. ".mp3"
      }
    end
  },
  {
    name = "Abdul Rahman Al-Ossi",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/aloosi/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abdur-rashid_sufi/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Bandar Baleela",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/balilah/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/bandar_baleela/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Khalid Al-Jalil",
    urls = function(num3, index)
      return {
        "https://server10.mp3quran.net/jleel/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/khalid_al-jalil/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Idris Abkar",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/abkr/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/idrees_abkar/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Muhammad Jibreel",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/jbrl/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/muhammad_jibreel/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Abdullah Al-Matrood",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/mtrod/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abdullah_al-matrood/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Khalifa Al-Tunaiji",
    urls = function(num3, index)
      return {
        "https://server12.mp3quran.net/tblawi/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/khalefa_al_tunaiji/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Ali Hajjaj Al-Suesy",
    urls = function(num3, index)
      return {
        "https://server9.mp3quran.net/hajjaj/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/ali_hajjaj_al-suwaisy/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Khalid Al-Qahtani",
    urls = function(num3, index)
      return {
        "https://server10.mp3quran.net/qht/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/khaalid_al-qahtaanee/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Sahl Yassin",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/shl/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/sahl_yaaseen/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Hatem Farid",
    urls = function(num3, index)
      return {
        "https://server11.mp3quran.net/hatem/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/hatem_fareed_alwaer/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Zaki Daghistani",
    urls = function(num3, index)
      return {
        "https://server9.mp3quran.net/zaki/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/zaki_daghistani/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Abdullah Khayat",
    urls = function(num3, index)
      return {
        "https://server12.mp3quran.net/kyat/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abdullaah_basfar/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Ali Jaber",
    urls = function(num3, index)
      return {
        "https://server11.mp3quran.net/a_jbr/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/ali_jaber/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Muhammad Al-Luhaidan",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/lhdan/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/muhammad_al_luhaidan/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Yasser Al-Mazrouei",
    urls = function(num3, index)
      return {
        "https://server11.mp3quran.net/mzroyee/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/yasser_al-mazrouei/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Salah Al-Budair",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/s_bud/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/salah_al_budair/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "AbdulMuhsin Al-Qasim",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/qasm/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abdul_muhsin_al_qasim/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Abdullah Basfar",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/bsfr/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/abdullaah_basfar/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Nabil Ar-Rifai",
    urls = function(num3, index)
      return {
        "https://server9.mp3quran.net/nabil/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/nabil_ar_rifai/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Salah Bukhatir",
    urls = function(num3, index)
      return {
        "https://server8.mp3quran.net/bu_khtr/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/salah_bukhatir/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Wadih Al-Yamani",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/wdee3/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/wadih_al_yamani/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Tawfeeq As-Sayegh",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/twfeeq/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/tawfeeq_as_sayegh/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Maher Shakhashero",
    urls = function(num3, index)
      return {
        "https://server10.mp3quran.net/shaik/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/maher_shakhashero/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Ali Al-Huthaifi",
    urls = function(num3, index)
      return {
        "https://server9.mp3quran.net/hthfi/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/ali_al_huthaifi/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Ibrahim Al-Akhdar",
    urls = function(num3, index)
      return {
        "https://server6.mp3quran.net/akdr/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/ibrahim_al_akhdar/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Ahmad Al-Hawashy",
    urls = function(num3, index)
      return {
        "https://server11.mp3quran.net/hawashi/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/ahmad_al_hawashy/" .. num3 .. ".mp3"
      }
    end
  },
  {
    name = "Omar Al-Qazabri",
    urls = function(num3, index)
      return {
        "https://server9.mp3quran.net/omar_qz/" .. num3 .. ".mp3",
        "https://download.quranicaudio.com/quran/omar_al_qazabri/" .. num3 .. ".mp3"
      }
    end
  }
}

local paraReciters = {
  {
    name = "Maher Al-Muaiqly (Archive Juz)",
    urls = function(num3, index)
      local p2 = string.format("%02d", index)
      return {
        "https://archive.org/download/quran-juz-audio-mp3/Para%20" .. p2 .. ".mp3",
        "https://server12.mp3quran.net/maher/" .. num3 .. ".mp3"
      }
    end
  }
}

local function saveFavorites()
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      local list = {}
      for k, v in pairs(favoriteSurahs) do
        if v then table.insert(list, tostring(k)) end
      end
      table.sort(list, function(a, b) return tonumber(a) < tonumber(b) end)
      local prefs = ctx.getSharedPreferences(PREFS_NAME, 0)
      local editor = prefs.edit()
      editor.putString(PREF_FAVS_KEY, table.concat(list, ","))
      editor.apply()
    end
  end)
end

local function isFavoriteSurah(idx)
  return favoriteSurahs[idx] == true
end

local function toggleFavoriteSurah(idx)
  if favoriteSurahs[idx] then
    favoriteSurahs[idx] = nil
    saveFavorites()
    showToast("Removed from Favorites: " .. surahs[idx], nil)
  else
    favoriteSurahs[idx] = true
    saveFavorites()
    showToast("Added to Favorites: " .. surahs[idx], nil)
  end
end

local function clearAllFavorites()
  favoriteSurahs = {}
  saveFavorites()
  showToast("All Favorites cleared", nil)
end

local function copyTextToClipboard(label, text)
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      local cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE)
      if cm ~= nil then
        local clip = ClipData.newPlainText(label or "Quran", tostring(text))
        cm.setPrimaryClip(clip)
      end
    end
  end)
  showToast("Copied: " .. tostring(text), nil)
end

local function copyAllFavorites()
  local list = {}
  for i = 1, #surahs do
    if isFavoriteSurah(i) then
      table.insert(list, surahs[i])
    end
  end
  if #list == 0 then
    showToast("No Favorites to copy", nil)
    return
  end
  copyTextToClipboard("Favorite Surahs", table.concat(list, "\n"))
end

local function savePrefsSettings()
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      local prefs = ctx.getSharedPreferences(PREFS_NAME, 0)
      local editor = prefs.edit()
      editor.putInt(PREF_SPEED_KEY, currentSpeedIdx)
      editor.putInt(PREF_SEEK_STEP_KEY, seekStepIdx)
      editor.putInt(PREF_REPEAT_MODE_KEY, repeatModeIdx)
      editor.putBoolean(PREF_RESUME_POS_KEY, resumePositionEnabled)
      editor.putString(PREF_DEFAULT_TAB_KEY, tostring(defaultStartTab))
      editor.putInt(PREF_SERVER_PREF_KEY, serverPrefIdx)
      editor.putBoolean(PREF_AUTO_NEXT_KEY, autoNextEnabled)
      editor.putBoolean(PREF_ANNOUNCE_KEY, announceEnabled)
      editor.apply()
    end
  end)
end

local function resetAllSettings()
  cancelSleepTimer()
  currentSpeedIdx = 2
  seekStepIdx = 1
  repeatModeIdx = 1
  resumePositionEnabled = true
  defaultStartTab = "surah"
  serverPrefIdx = 1
  autoNextEnabled = true
  announceEnabled = true
  lastPlayedMode = "surah"
  lastPlayedIndex = 1
  lastPlayedPosMs = 0
  savePrefsSettings()
  saveLastPlaybackState("surah", 1, 0)
  if isPrepared and mp ~= nil then
    applyPlaybackSpeed(mp)
  end
  showToast("All Settings reset to default", nil)
end

local function saveSelectedQari(qIdx)
  currentQariIndex = qIdx
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      local prefs = ctx.getSharedPreferences(PREFS_NAME, 0)
      local editor = prefs.edit()
      editor.putInt(PREF_QARI_KEY, qIdx)
      editor.apply()
    end
  end)
end

local function saveSelectedParaQari(qIdx)
  currentParaQariIndex = 1
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      local prefs = ctx.getSharedPreferences(PREFS_NAME, 0)
      local editor = prefs.edit()
      editor.putInt(PREF_PARA_QARI_KEY, 1)
      editor.apply()
    end
  end)
end

local function loadSavedQari()
  pcall(function()
    local ctx = getContextSafe(nil)
    if ctx ~= nil then
      local prefs = ctx.getSharedPreferences(PREFS_NAME, 0)
      local saved = prefs.getInt(PREF_QARI_KEY, 1)
      if saved >= 1 and saved <= #reciters then
        currentQariIndex = saved
      end
      currentParaQariIndex = 1
      local sp = prefs.getInt(PREF_SPEED_KEY, 2)
      if sp >= 1 and sp <= #speeds then currentSpeedIdx = sp end
      local sk = prefs.getInt(PREF_SEEK_STEP_KEY, 1)
      if sk >= 1 and sk <= #seekSteps then seekStepIdx = sk end
      local rp = prefs.getInt(PREF_REPEAT_MODE_KEY, 1)
      if rp >= 1 and rp <= #repeatModes then repeatModeIdx = rp end
      resumePositionEnabled = prefs.getBoolean(PREF_RESUME_POS_KEY, true)
      local dt = prefs.getString(PREF_DEFAULT_TAB_KEY, "surah") or "surah"
      defaultStartTab = (dt == "para") and "para" or "surah"
      local sv = prefs.getInt(PREF_SERVER_PREF_KEY, 1)
      if sv >= 1 and sv <= #serverPrefs then serverPrefIdx = sv end
      autoNextEnabled = prefs.getBoolean(PREF_AUTO_NEXT_KEY, true)
      announceEnabled = prefs.getBoolean(PREF_ANNOUNCE_KEY, true)
      lastPlayedMode = prefs.getString(PREF_LAST_MODE_KEY, "surah") or "surah"
      lastPlayedIndex = prefs.getInt(PREF_LAST_INDEX_KEY, 1)
      lastPlayedPosMs = prefs.getInt(PREF_LAST_POS_KEY, 0)
      local favStr = prefs.getString(PREF_FAVS_KEY, "") or ""
      favoriteSurahs = {}
      for part in string.gmatch(favStr, "[^,]+") do
        local n = tonumber(part)
        if n and n >= 1 and n <= #surahs then
          favoriteSurahs[n] = true
        end
      end
    end
  end)
end

local function orderServerCandidates(rawList)
  if rawList == nil or #rawList <= 1 then return rawList or {} end
  local ordered = {}
  if serverPrefIdx == 2 then
    table.insert(ordered, rawList[1])
    for i = 2, #rawList do table.insert(ordered, rawList[i]) end
  elseif serverPrefIdx == 3 then
    for i = 2, #rawList do table.insert(ordered, rawList[i]) end
    table.insert(ordered, rawList[1])
  else
    for i = 1, #rawList do table.insert(ordered, rawList[i]) end
  end
  return ordered
end

local function getAudioCandidates(index, qariIndex, mode)
  local num3 = string.format("%03d", index)
  if mode == "para" then
    local qari = paraReciters[1]
    return orderServerCandidates(qari.urls(num3, index))
  end
  local qari = reciters[qariIndex] or reciters[1]
  return orderServerCandidates(qari.urls(num3, index))
end

local function postUi(fn)
  pcall(function()
    uiHandler.post(luajava.createProxy("java.lang.Runnable", {
      run = function()
        pcall(fn)
      end
    }))
  end)
end

local function configureMediaPlayer(player)
  pcall(function()
    if AudioAttributes ~= nil then
      local attrs = AudioAttributes.Builder()
        :setUsage(AudioAttributes.USAGE_MEDIA)
        :setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        :build()
      player.setAudioAttributes(attrs)
    else
      player.setAudioStreamType(3)
    end
  end)
end

local function playAudioItem(mode, index, statusView, playBtn, sourceIdx, qariIndex, onCompletedCallback, seekStartMs)
  mode = mode or "surah"
  sourceIdx = sourceIdx or 1
  local isPara = (mode == "para")
  local listNames = isPara and paras or surahs
  local qariList = isPara and paraReciters or reciters

  if isPara then
    qariIndex = 1
    currentParaQariIndex = 1
  else
    qariIndex = qariIndex or currentQariIndex
    currentQariIndex = qariIndex
  end

  activePlayToken = activePlayToken + 1
  local myToken = activePlayToken
  currentSourceIndex = sourceIdx

  stopMediaSafely()
  activePlayToken = myToken
  currentPlayMode = mode
  local effectiveSeek = resumePositionEnabled and (seekStartMs or 0) or 0
  saveLastPlaybackState(mode, index, effectiveSeek)

  local qari = qariList[qariIndex] or qariList[1]
  local candidates = getAudioCandidates(index, qariIndex, mode)
  local labelPrefix = isPara and "" or ""
  if sourceIdx > #candidates then
    local unavailMsg = "Online stream unavailable for " .. labelPrefix .. listNames[index] .. "\nQari: " .. qari.name
    if statusView then statusView.setText(unavailMsg) end
    if playBtn then playBtn.setText("Play") end
    announceText(unavailMsg, statusView)
    return
  end

  local url = candidates[sourceIdx]
  local loadingMsg = "Streaming (" .. sourceIdx .. "/" .. #candidates .. "): " .. labelPrefix .. listNames[index] .. "\nQari: " .. qari.name
  if statusView then statusView.setText(loadingMsg) end
  if playBtn then playBtn.setText("Loading...") end
  announceText("Loading " .. listNames[index], statusView)

  local player = MediaPlayer()
  mp = player
  configureMediaPlayer(player)

  local settled = false

  local function finishWithError(reason)
    if settled or myToken ~= activePlayToken then return end
    settled = true
    pcall(function() player.reset() player.release() end)
    if mp == player then mp = nil end
    isPrepared = false
    stopPositionSaver()
    local errMsg = "Stream #" .. sourceIdx .. " failed (" .. tostring(reason) .. "). Trying next..."
    if statusView then statusView.setText(errMsg) end
    announceText(errMsg, statusView)
    postUi(function()
      if myToken ~= activePlayToken then return end
      playAudioItem(mode, index, statusView, playBtn, sourceIdx + 1, qariIndex, onCompletedCallback, effectiveSeek)
    end)
  end

  player.setOnCompletionListener(luajava.createProxy("android.media.MediaPlayer$OnCompletionListener", {
    onCompletion = function(mediaPlayer)
      if myToken ~= activePlayToken then return end
      stopPositionSaver()
      saveLastPlaybackState(mode, index, 0)
      postUi(function()
        if myToken ~= activePlayToken then return end
        if onCompletedCallback then
          onCompletedCallback()
        end
      end)
    end
  }))

  player.setOnPreparedListener(luajava.createProxy("android.media.MediaPlayer$OnPreparedListener", {
    onPrepared = function(mediaPlayer)
      if settled or myToken ~= activePlayToken then
        pcall(function() mediaPlayer.release() end)
        return
      end
      settled = true
      isPrepared = true
      if effectiveSeek and effectiveSeek > 0 then
        pcall(function()
          local dur = mediaPlayer.getDuration()
          if dur > effectiveSeek then
            if Build.VERSION.SDK_INT >= 26 then
              mediaPlayer.seekTo(effectiveSeek, MediaPlayer.SEEK_CLOSEST)
            else
              mediaPlayer.seekTo(effectiveSeek)
            end
          end
        end)
      end
      local okStart, startErr = pcall(function() mediaPlayer.start() end)
      if okStart then
        applyPlaybackSpeed(mediaPlayer)
        startPositionSaver()
        local playingMsg = "Playing Online: " .. labelPrefix .. listNames[index] .. "\nQari: " .. qari.name .. "\nSpeed: " .. tostring(speeds[currentSpeedIdx] or 1.0) .. "x | Repeat: " .. tostring(repeatModes[repeatModeIdx] or "Off")
        if statusView then statusView.setText(playingMsg) end
        if playBtn then playBtn.setText("Pause") end
        announceText("Playing " .. listNames[index], statusView)
      else
        finishWithError("start: " .. tostring(startErr))
      end
    end
  }))

  player.setOnErrorListener(luajava.createProxy("android.media.MediaPlayer$OnErrorListener", {
    onError = function(mediaPlayer, what, extra)
      finishWithError("err " .. tostring(what) .. "/" .. tostring(extra))
      return true
    end
  }))

  local okSet, setErr = pcall(function()
    player.setDataSource(url)
    player.prepareAsync()
  end)

  if not okSet then
    finishWithError("source: " .. tostring(setErr))
    return
  end

  uiHandler.postDelayed(luajava.createProxy("java.lang.Runnable", {
    run = function()
      if not settled and myToken == activePlayToken then
        finishWithError("timeout 12s")
      end
    end
  }), 12000)
end

local function showQuranRadioDialog()
  stopMediaSafely()

  local radioDlg = LuaDialog()
  radioDlg.setTitle("Listen Quran w Translation")

  local statusTxt, toggleBtn
  local settled = false

  local function startRadioStream()
    stopMediaSafely()
    radioPlayToken = radioPlayToken + 1
    local myToken = radioPlayToken
    settled = false

    if statusTxt then statusTxt.setText("Connecting to Quran Radio...") end
    if toggleBtn then toggleBtn.setText("Loading...") end
    announceText("Connecting to Quran Radio", statusTxt)

    local player = MediaPlayer()
    radioMp = player
    configureMediaPlayer(player)

    local function failRadio(reason)
      if settled or myToken ~= radioPlayToken then return end
      settled = true
      radioPrepared = false
      pcall(function() player.reset() player.release() end)
      if radioMp == player then radioMp = nil end
      postUi(function()
        if myToken ~= radioPlayToken then return end
        local msg = "Radio failed (" .. tostring(reason) .. ")"
        if statusTxt then statusTxt.setText(msg) end
        if toggleBtn then toggleBtn.setText("Play Radio") end
        announceText(msg, statusTxt)
      end)
    end

    player.setOnPreparedListener(luajava.createProxy("android.media.MediaPlayer$OnPreparedListener", {
      onPrepared = function(mediaPlayer)
        if settled or myToken ~= radioPlayToken then
          pcall(function() mediaPlayer.release() end)
          return
        end
        settled = true
        radioPrepared = true
        local okStart, startErr = pcall(function() mediaPlayer.start() end)
        postUi(function()
          if myToken ~= radioPlayToken then return end
          if okStart then
            if statusTxt then statusTxt.setText("Playing Quran Radio") end
            if toggleBtn then toggleBtn.setText("Pause Radio") end
            announceText("Playing Quran Radio", statusTxt)
          else
            failRadio("start: " .. tostring(startErr))
          end
        end)
      end
    }))

    player.setOnErrorListener(luajava.createProxy("android.media.MediaPlayer$OnErrorListener", {
      onError = function(mediaPlayer, what, extra)
        failRadio("err " .. tostring(what) .. "/" .. tostring(extra))
        return true
      end
    }))

    local okSet, setErr = pcall(function()
      player.setDataSource(QURAN_TRANSLATION_RADIO_URL)
      player.prepareAsync()
    end)

    if not okSet then
      failRadio("source: " .. tostring(setErr))
      return
    end

    uiHandler.postDelayed(luajava.createProxy("java.lang.Runnable", {
      run = function()
        if not settled and myToken == radioPlayToken then
          failRadio("timeout 12s")
        end
      end
    }), 12000)
  end

  local radioLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "25dp";
    {
      TextView;
      id = "txtRadioStatus";
      text = "Quran Radio with Translation";
      textSize = "17sp";
      gravity = "center";
      layout_width = "match_parent";
      layout_marginBottom = "22dp";
    };
    {
      Button;
      id = "btnToggleRadio";
      text = "Play Radio";
      textSize = "16sp";
      layout_width = "match_parent";
      layout_marginBottom = "14dp";
      onClick = function()
        if radioPrepared and radioMp ~= nil then
          pcall(function()
            if radioMp.isPlaying() then
              radioMp.pause()
              if toggleBtn then toggleBtn.setText("Play Radio") end
              if statusTxt then statusTxt.setText("Paused Quran Radio") end
              announceText("Paused Quran Radio", statusTxt)
            else
              radioMp.start()
              if toggleBtn then toggleBtn.setText("Pause Radio") end
              if statusTxt then statusTxt.setText("Playing Quran Radio") end
              announceText("Playing Quran Radio", statusTxt)
            end
          end)
        else
          startRadioStream()
        end
      end;
    };
    {
      Button;
      text = "Go Back";
      layout_width = "match_parent";
      onClick = function()
        stopRadioSafely()
        radioDlg.dismiss()
      end;
    };
  }

  local view = loadlayout(radioLayout)
  statusTxt = txtRadioStatus
  toggleBtn = btnToggleRadio

  radioDlg.setView(view)
  radioDlg.show()
end

local function showAboutDialog()
  local aboutDlg = LuaDialog()
  aboutDlg.setTitle("About & Support")

  local aboutLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "24dp";
    {
      TextView;
      text = "Tafheem-ul-Quran";
      textSize = "20sp";
      gravity = "center";
      layout_width = "match_parent";
      layout_marginBottom = "8dp";
    };
    {
      TextView;
      text = "Developer Bilal Ahmad";
      textSize = "16sp";
      gravity = "center";
      layout_width = "match_parent";
      layout_marginBottom = "16dp";
    };
    {
      ScrollView;
      layout_width = "match_parent";
      layout_height = "260dp";
      layout_marginBottom = "16dp";
      {
        LinearLayout;
        orientation = "vertical";
        {
          TextView;
          text = "English Guide:";
          textSize = "15sp";
          layout_marginBottom = "4dp";
        };
        {
          TextView;
          text = "Tafheem-ul-Quran is an accessible online Quran listening extension built for screen readers and everyday users. Open Listen Quran to switch between Surah mode (114 Surahs, 43 reciters, smart Search with filters, long-press for Favorites and Copy Name, saved reciter preference, and automatic server fallback) and Juz mode (Juz 1 to Juz 30 streamed via Maher Al-Muaiqly). Use Resume Last Played on the home screen, Listen Quran w Translation for live radio, Favorites for saved Surahs with Copy All and Clear, and Settings for Playback Speed up to 3x, Repeat Mode, Resume Position toggle, Default Start Tab, Audio Server preference, Seek Step (10s/15s/30s), Sleep Timer, Auto Next, Screen Reader Announcements, and Reset All Settings. WhatsApp support buttons open WhatsApp and close the extension cleanly.";
          textSize = "14sp";
          layout_marginBottom = "14dp";
        };
        {
          TextView;
          text = "اردو رہنمائی:";
          textSize = "15sp";
          gravity = "right";
          layout_width = "match_parent";
          layout_marginBottom = "4dp";
        };
        {
          TextView;
          text = "تفہیم القرآن ایک آن لائن قرآن سننے کی ایکسٹینشن ہے جو سکرین ریڈر استعمال کرنے والوں اور عام صارفین کے لیے تیار کی گئی ہے۔ Listen Quran میں Surah ٹیب (114 سورتیں، 43 قاری، اسمارٹ فلٹر کے ساتھ Search، لانگ پریس پر Favorites اور Copy Name، محفوظ انتخاب اور خودکار سرور فال بیک) اور Juz ٹیب (Juz 1 سے Juz 30 تک ماہر المعیقلی کی تلاوت) شامل ہیں۔ ہوم اسکرین پر Resume Last Played، Favorites میں پسندیدہ سورتیں (Copy All اور Clear کے ساتھ)، Listen Quran w Translation میں لائیو ریڈیو، اور Settings میں Playback Speed 3x تک، Repeat Mode، Resume Position، Default Start Tab، Server Preference، Seek Step، Sleep Timer، Auto Next، سکرین ریڈر اعلانات اور Reset All Settings موجود ہیں۔ واٹس ایپ بٹن چیٹ کھول کر ایکسٹینشن بند کر دیتے ہیں۔";
          textSize = "14sp";
          gravity = "right";
          layout_width = "match_parent";
        };
      };
    };
    {
      Button;
      text = "Contact Developer";
      layout_width = "match_parent";
      layout_marginBottom = "10dp";
      onClick = function()
        openWhatsAppAndCloseExtension("", aboutDlg)
      end;
    };
    {
      Button;
      text = "Join My WhatsApp Group";
      layout_width = "match_parent";
      layout_marginBottom = "10dp";
      onClick = function()
        openWhatsAppAndCloseExtension("Add me WhatsApp group", aboutDlg)
      end;
    };
    {
      Button;
      text = "Go Back";
      layout_width = "match_parent";
      onClick = function()
        aboutDlg.dismiss()
      end;
    };
  }

  aboutDlg.setView(loadlayout(aboutLayout))
  aboutDlg.show()
end

local function showQariSelectDialog(onSelectedCallback, isParaMode)
  if isParaMode then
    saveSelectedParaQari(1)
    if onSelectedCallback then onSelectedCallback(1) end
    return
  end

  local qariDlg = LuaDialog()
  qariDlg.setTitle("Select Reciter (" .. tostring(#reciters) .. ")")

  local list = reciters
  local activeIdx = currentQariIndex

  local qariContainer = {
    LinearLayout;
    orientation = "vertical";
    padding = "15dp";
  }

  for i = 1, #list do
    local prefix = (i == activeIdx) and "Selected: " or ""
    table.insert(qariContainer, {
      Button;
      text = prefix .. list[i].name;
      textSize = "15sp";
      layout_width = "match_parent";
      layout_marginBottom = "8dp";
      onClick = function()
        saveSelectedQari(i)
        qariDlg.dismiss()
        if onSelectedCallback then
          onSelectedCallback(i)
        end
      end;
    })
  end

  local qariLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "20dp";
    {
      Button;
      text = "Go Back";
      layout_width = "match_parent";
      layout_marginBottom = "15dp";
      onClick = function()
        qariDlg.dismiss()
      end;
    };
    {
      ScrollView;
      layout_width = "match_parent";
      layout_height = "380dp";
      qariContainer;
    };
  }

  local qariView = loadlayout(qariLayout)
  qariDlg.setView(qariView)
  qariDlg.show()
end

local function showPlayerDialog(index, mode, seekStartMs)
  mode = mode or "surah"
  currentPlayMode = mode
  local isPara = (mode == "para")
  local listNames = isPara and paras or surahs
  local activeQariIdx = isPara and 1 or currentQariIndex

  if isPara then
    currentParaIndex = index
  else
    currentSurahIndex = index
  end

  local playerDlg = LuaDialog()
  playerDlg.setTitle(isPara and "Juz Player - Tafheem-ul-Quran" or "Audio Player - Tafheem-ul-Quran")

  local statusTxt, playPauseBtn, rewindBtn, forwardBtn
  local dialogActive = true
  local currentIdx = index
  local startPlayback

  local function currentSeekMs()
    local sec = seekSteps[seekStepIdx] or 10
    return sec * 1000
  end

  local function seekToSafe(targetMs)
    if isPrepared and mp ~= nil then
      pcall(function()
        local dur = mp.getDuration()
        if dur > 0 then
          if targetMs < 0 then targetMs = 0 end
          if targetMs > dur then targetMs = dur end
          if Build.VERSION.SDK_INT >= 26 then
            mp.seekTo(targetMs, MediaPlayer.SEEK_CLOSEST)
          else
            mp.seekTo(targetMs)
          end
          saveLastPlaybackState(mode, currentIdx, targetMs)
          announceText("Seeked", statusTxt)
        end
      end)
    end
  end

  startPlayback = function(itemIdx, startPos)
    currentIdx = itemIdx
    if isPara then
      currentParaIndex = itemIdx
    else
      currentSurahIndex = itemIdx
    end
    playAudioItem(
      mode,
      currentIdx,
      statusTxt,
      playPauseBtn,
      1,
      activeQariIdx,
      function()
        if not dialogActive then return end
        if repeatModeIdx == 2 then
          startPlayback(currentIdx, 0)
        elseif autoNextEnabled and currentIdx < #listNames then
          startPlayback(currentIdx + 1, 0)
        elseif repeatModeIdx == 3 and currentIdx >= #listNames then
          startPlayback(1, 0)
        elseif playPauseBtn then
          playPauseBtn.setText("Play")
        end
      end,
      startPos
    )
  end

  local stepSec = seekSteps[seekStepIdx] or 10

  local playerLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "25dp";
    {
      TextView;
      id = "txtStatus";
      text = "Preparing...";
      textSize = "17sp";
      gravity = "center";
      layout_width = "match_parent";
      layout_marginBottom = "20dp";
    };
    {
      LinearLayout;
      orientation = "horizontal";
      gravity = "center";
      layout_width = "match_parent";
      layout_marginBottom = "12dp";
      {
        Button;
        id = "btnRewind";
        text = "Rewind " .. tostring(stepSec) .. "s";
        layout_weight = "1";
        layout_marginRight = "6dp";
        onClick = function()
          if isPrepared and mp ~= nil then
            seekToSafe(mp.getCurrentPosition() - currentSeekMs())
          end
        end;
      };
      {
        Button;
        id = "btnPlayPause";
        text = "Pause";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        layout_marginRight = "6dp";
        onClick = function()
          if isPrepared and mp ~= nil then
            pcall(function()
              if mp.isPlaying() then
                mp.pause()
                saveLastPlaybackState(mode, currentIdx, mp.getCurrentPosition())
                playPauseBtn.setText("Play")
                announceText("Paused", statusTxt)
              else
                mp.start()
                applyPlaybackSpeed(mp)
                playPauseBtn.setText("Pause")
                announceText("Playing", statusTxt)
              end
            end)
          else
            startPlayback(currentIdx, 0)
          end
        end;
      };
      {
        Button;
        id = "btnForward";
        text = "Forward " .. tostring(stepSec) .. "s";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        onClick = function()
          if isPrepared and mp ~= nil then
            seekToSafe(mp.getCurrentPosition() + currentSeekMs())
          end
        end;
      };
    };
    {
      LinearLayout;
      orientation = "horizontal";
      gravity = "center";
      layout_width = "match_parent";
      layout_marginBottom = "14dp";
      {
        Button;
        text = isPara and "Previous Juz" or "Previous Surah";
        layout_weight = "1";
        layout_marginRight = "6dp";
        onClick = function()
          if currentIdx > 1 then
            startPlayback(currentIdx - 1, 0)
          end
        end;
      };
      {
        Button;
        text = "Stop";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        layout_marginRight = "6dp";
        onClick = function()
          stopMediaSafely()
          if playPauseBtn then playPauseBtn.setText("Play") end
          if statusTxt then statusTxt.setText("Stopped: " .. listNames[currentIdx]) end
          announceText("Stopped", statusTxt)
        end;
      };
      {
        Button;
        text = isPara and "Next Juz" or "Next Surah";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        onClick = function()
          if currentIdx < #listNames then
            startPlayback(currentIdx + 1, 0)
          end
        end;
      };
    };
    {
      Button;
      text = "Go Back";
      layout_width = "match_parent";
      onClick = function()
        dialogActive = false
        stopMediaSafely()
        playerDlg.dismiss()
      end;
    };
  }

  local view = loadlayout(playerLayout)
  statusTxt = txtStatus
  playPauseBtn = btnPlayPause
  rewindBtn = btnRewind
  forwardBtn = btnForward
  if rewindBtn then rewindBtn.setText("Rewind " .. tostring(stepSec) .. "s") end
  if forwardBtn then forwardBtn.setText("Forward " .. tostring(stepSec) .. "s") end

  playerDlg.setView(view)
  playerDlg.show()

  local initialSeek = resumePositionEnabled and (seekStartMs or 0) or 0
  startPlayback(currentIdx, initialSeek)
end

local function showSurahLongPressDialog(index, onChangedCallback)
  local optDlg = LuaDialog()
  optDlg.setTitle(surahs[index])

  local favLabel = isFavoriteSurah(index) and "Remove from Favorites" or "Add to Favorites"

  local optLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "22dp";
    {
      Button;
      text = favLabel;
      layout_width = "match_parent";
      layout_marginBottom = "10dp";
      onClick = function()
        toggleFavoriteSurah(index)
        optDlg.dismiss()
        if onChangedCallback then onChangedCallback() end
      end;
    };
    {
      Button;
      text = "Copy Name";
      layout_width = "match_parent";
      layout_marginBottom = "10dp";
      onClick = function()
        copyTextToClipboard("Surah Name", surahs[index])
        optDlg.dismiss()
      end;
    };
    {
      Button;
      text = "Go Back";
      layout_width = "match_parent";
      onClick = function()
        optDlg.dismiss()
      end;
    };
  }

  optDlg.setView(loadlayout(optLayout))
  optDlg.show()
end

local function attachSurahLongPress(btn, index, onChangedCallback)
  if btn == nil then return end
  local ok = pcall(function()
    btn.setOnLongClickListener(luajava.createProxy("android.view.View$OnLongClickListener", {
      onLongClick = function(v)
        showSurahLongPressDialog(index, onChangedCallback)
        return true
      end
    }))
  end)
  if not ok then
    pcall(function()
      btn.setLongClickable(true)
    end)
  end
end

local function showSearchSurahDialog(parentDlg)
  local searchDlg = LuaDialog()
  searchDlg.setTitle("Smart Search Surah")

  local activeFilter = "all"
  local btnFAll, btnFFav, btnFMeccan, btnFMedinan

  local resultsContainer = {
    LinearLayout;
    orientation = "vertical";
    padding = "10dp";
  }

  local searchLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "22dp";
    {
      EditText;
      id = "edtSearchSurah";
      hint = "Enter Surah number (1-114) or name";
      inputType = 2;
      layout_width = "match_parent";
      layout_marginBottom = "10dp";
    };
    {
      LinearLayout;
      orientation = "horizontal";
      layout_width = "match_parent";
      layout_marginBottom = "8dp";
      {
        Button;
        id = "btnFilterAll";
        text = "All";
        layout_weight = "1";
        layout_marginRight = "3dp";
      };
      {
        Button;
        id = "btnFilterFav";
        text = "Fav";
        layout_weight = "1";
        layout_marginLeft = "3dp";
        layout_marginRight = "3dp";
      };
      {
        Button;
        id = "btnFilterMeccan";
        text = "Meccan";
        layout_weight = "1";
        layout_marginLeft = "3dp";
        layout_marginRight = "3dp";
      };
      {
        Button;
        id = "btnFilterMedinan";
        text = "Medinan";
        layout_weight = "1";
        layout_marginLeft = "3dp";
      };
    };
    {
      LinearLayout;
      orientation = "horizontal";
      layout_width = "match_parent";
      layout_marginBottom = "12dp";
      {
        Button;
        id = "btnDoSearch";
        text = "Search";
        layout_weight = "1";
        layout_marginRight = "6dp";
      };
      {
        Button;
        text = "Go Back";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        onClick = function()
          searchDlg.dismiss()
        end;
      };
    };
    {
      ScrollView;
      id = "scrollSearchResults";
      layout_width = "match_parent";
      layout_height = "270dp";
      resultsContainer;
    };
  }

  local view = loadlayout(searchLayout)
  local edt = edtSearchSurah
  local btnSearch = btnDoSearch
  local scrollRes = scrollSearchResults
  btnFAll = btnFilterAll
  btnFFav = btnFilterFav
  btnFMeccan = btnFilterMeccan
  btnFMedinan = btnFilterMedinan

  local function refreshFilterLabels()
    if btnFAll then btnFAll.setText((activeFilter == "all") and "[All]" or "All") end
    if btnFFav then btnFFav.setText((activeFilter == "fav") and "[Fav]" or "Fav") end
    if btnFMeccan then btnFMeccan.setText((activeFilter == "meccan") and "[Meccan]" or "Meccan") end
    if btnFMedinan then btnFMedinan.setText((activeFilter == "medinan") and "[Medinan]" or "Medinan") end
  end

  local function matchesFilter(idx)
    if activeFilter == "fav" then
      return isFavoriteSurah(idx)
    elseif activeFilter == "medinan" then
      return medinanSurahs[idx] == true
    elseif activeFilter == "meccan" then
      return not medinanSurahs[idx]
    end
    return true
  end

  local function populateResults(queryText)
    local q = tostring(queryText or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
    local normalized = q:gsub("[^%w]", "")
    local box = LinearLayout(getContextSafe(view))
    box.setOrientation(LinearLayout.VERTICAL)
    box.setPadding(10, 10, 10, 10)

    local matched = {}
    local num = tonumber(q)
    if num ~= nil and num >= 1 and num <= #surahs and tostring(math.floor(num)) == q then
      local idx = math.floor(num)
      if matchesFilter(idx) then
        table.insert(matched, idx)
      end
    else
      for i = 1, #surahs do
        if matchesFilter(i) then
          local sLower = surahs[i]:lower()
          local sNorm = sLower:gsub("[^%w]", "")
          if q == "" or sLower:find(q, 1, true) ~= nil or (normalized ~= "" and sNorm:find(normalized, 1, true) ~= nil) then
            table.insert(matched, i)
          end
        end
      end
    end

    if #matched == 0 then
      local tv = TextView(getContextSafe(view))
      tv.setText("No Surah found")
      tv.setTextSize(15)
      box.addView(tv)
    else
      for _, idx in ipairs(matched) do
        local tag = medinanSurahs[idx] and "Medinan" or "Meccan"
        local favTag = isFavoriteSurah(idx) and " | Fav" or ""
        local b = Button(getContextSafe(view))
        b.setText(surahs[idx] .. " (" .. tag .. favTag .. ")")
        b.setTextSize(15)
        local lp = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
        lp.bottomMargin = 16
        b.setLayoutParams(lp)
        b.setOnClickListener(luajava.createProxy("android.view.View$OnClickListener", {
          onClick = function(v)
            searchDlg.dismiss()
            if parentDlg ~= nil then
              pcall(function() parentDlg.dismiss() end)
            end
            showPlayerDialog(idx, "surah", 0)
          end
        }))
        attachSurahLongPress(b, idx, function()
          local txt = ""
          if edt ~= nil then pcall(function() txt = tostring(edt.getText()) end) end
          populateResults(txt)
        end)
        box.addView(b)
      end
    end

    if scrollRes ~= nil then
      scrollRes.removeAllViews()
      scrollRes.addView(box)
    end
  end

  local function bindFilter(btn, mode)
    if btn == nil then return end
    btn.setOnClickListener(luajava.createProxy("android.view.View$OnClickListener", {
      onClick = function(v)
        activeFilter = mode
        refreshFilterLabels()
        local txt = ""
        if edt ~= nil then pcall(function() txt = tostring(edt.getText()) end) end
        populateResults(txt)
        announceText("Filter: " .. mode, scrollRes)
      end
    }))
  end

  bindFilter(btnFAll, "all")
  bindFilter(btnFFav, "fav")
  bindFilter(btnFMeccan, "meccan")
  bindFilter(btnFMedinan, "medinan")

  if btnSearch ~= nil then
    btnSearch.setOnClickListener(luajava.createProxy("android.view.View$OnClickListener", {
      onClick = function(v)
        local txt = ""
        if edt ~= nil then
          pcall(function() txt = tostring(edt.getText()) end)
        end
        populateResults(txt)
        announceText("Search results updated", scrollRes)
      end
    }))
  end

  refreshFilterLabels()
  populateResults("")
  searchDlg.setView(view)
  searchDlg.show()
end

local function showFavoritesDialog()
  local favDlg = LuaDialog()
  favDlg.setTitle("Favorites")

  local favIndices = {}
  for i = 1, #surahs do
    if isFavoriteSurah(i) then
      table.insert(favIndices, i)
    end
  end

  local favContainer = {
    LinearLayout;
    orientation = "vertical";
    padding = "15dp";
  }

  local favButtons = {}

  if #favIndices == 0 then
    table.insert(favContainer, {
      TextView;
      text = "No favorite Surahs yet. Long-press any Surah in Listen Quran to add it here.";
      textSize = "15sp";
      layout_width = "match_parent";
      layout_marginBottom = "12dp";
    })
  else
    for _, idx in ipairs(favIndices) do
      local btnId = "btnFav_" .. tostring(idx)
      table.insert(favButtons, { id = btnId, index = idx })
      table.insert(favContainer, {
        Button;
        id = btnId;
        text = surahs[idx] .. " (Favorite)";
        textSize = "15sp";
        layout_width = "match_parent";
        layout_marginBottom = "8dp";
        onClick = function()
          showPlayerDialog(idx, "surah", 0)
        end;
      })
    end
  end

  local favLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "20dp";
    {
      LinearLayout;
      orientation = "horizontal";
      layout_width = "match_parent";
      layout_marginBottom = "12dp";
      {
        Button;
        text = "Copy All";
        layout_weight = "1";
        layout_marginRight = "6dp";
        onClick = function()
          copyAllFavorites()
        end;
      };
      {
        Button;
        text = "Clear All";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        onClick = function()
          clearAllFavorites()
          favDlg.dismiss()
          showFavoritesDialog()
        end;
      };
    };
    {
      Button;
      text = "Go Back";
      layout_width = "match_parent";
      layout_marginBottom = "15dp";
      onClick = function()
        favDlg.dismiss()
      end;
    };
    {
      ScrollView;
      layout_width = "match_parent";
      layout_height = "350dp";
      favContainer;
    };
  }

  local favView = loadlayout(favLayout)
  for _, item in ipairs(favButtons) do
    local b = _G[item.id]
    attachSurahLongPress(b, item.index, function()
      favDlg.dismiss()
      showFavoritesDialog()
    end)
  end

  favDlg.setView(favView)
  favDlg.show()
end

local function showSettingsDialog()
  local setDlg = LuaDialog()
  setDlg.setTitle("Settings")

  local speedBtn, repeatBtn, resumeToggleBtn, defaultTabBtn, serverBtn, seekStepBtn, timerBtn, autoBtn, announceBtn, resumeBtn

  local function refreshLabels()
    if speedBtn then
      speedBtn.setText("Playback Speed: " .. tostring(speeds[currentSpeedIdx] or 1.0) .. "x")
    end
    if repeatBtn then
      repeatBtn.setText("Repeat Mode: " .. tostring(repeatModes[repeatModeIdx] or "Off"))
    end
    if resumeToggleBtn then
      resumeToggleBtn.setText("Resume Position: " .. (resumePositionEnabled and "On" or "Off"))
    end
    if defaultTabBtn then
      defaultTabBtn.setText("Default Start Tab: " .. ((defaultStartTab == "para") and "Juz" or "Surah"))
    end
    if serverBtn then
      serverBtn.setText("Audio Server: " .. tostring(serverPrefs[serverPrefIdx] or "Auto"))
    end
    if seekStepBtn then
      seekStepBtn.setText("Seek Step: " .. tostring(seekSteps[seekStepIdx] or 10) .. "s")
    end
    if timerBtn then
      local tText = (sleepTimerMinutes > 0) and (tostring(sleepTimerMinutes) .. " min") or "Off"
      timerBtn.setText("Sleep Timer: " .. tText)
    end
    if autoBtn then
      autoBtn.setText("Auto Next: " .. (autoNextEnabled and "On" or "Off"))
    end
    if announceBtn then
      announceBtn.setText("Screen Reader Announcements: " .. (announceEnabled and "On" or "Off"))
    end
    if resumeBtn then
      local name = (lastPlayedMode == "para") and (paras[lastPlayedIndex] or "Juz 1") or (surahs[lastPlayedIndex] or "1. Al-Fatihah")
      resumeBtn.setText("Resume Last Played: " .. name)
    end
  end

  local setLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "22dp";
    {
      ScrollView;
      layout_width = "match_parent";
      layout_height = "430dp";
      layout_marginBottom = "12dp";
      {
        LinearLayout;
        orientation = "vertical";
        layout_width = "match_parent";
        {
          Button;
          id = "btnSpeed";
          text = "Playback Speed";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            currentSpeedIdx = currentSpeedIdx + 1
            if currentSpeedIdx > #speeds then currentSpeedIdx = 1 end
            savePrefsSettings()
            if isPrepared and mp ~= nil then
              applyPlaybackSpeed(mp)
            end
            refreshLabels()
            showToast("Playback speed set to " .. tostring(speeds[currentSpeedIdx]) .. "x", nil)
          end;
        };
        {
          Button;
          id = "btnRepeatMode";
          text = "Repeat Mode";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            repeatModeIdx = repeatModeIdx + 1
            if repeatModeIdx > #repeatModes then repeatModeIdx = 1 end
            savePrefsSettings()
            refreshLabels()
            showToast("Repeat Mode: " .. tostring(repeatModes[repeatModeIdx]), nil)
          end;
        };
        {
          Button;
          id = "btnResumeToggle";
          text = "Resume Position";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            resumePositionEnabled = not resumePositionEnabled
            savePrefsSettings()
            refreshLabels()
            showToast("Resume Position " .. (resumePositionEnabled and "On" or "Off"), nil)
          end;
        };
        {
          Button;
          id = "btnDefaultTab";
          text = "Default Start Tab";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            defaultStartTab = (defaultStartTab == "surah") and "para" or "surah"
            savePrefsSettings()
            refreshLabels()
            showToast("Default Start Tab: " .. ((defaultStartTab == "para") and "Juz" or "Surah"), nil)
          end;
        };
        {
          Button;
          id = "btnServerPref";
          text = "Audio Server";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            serverPrefIdx = serverPrefIdx + 1
            if serverPrefIdx > #serverPrefs then serverPrefIdx = 1 end
            savePrefsSettings()
            refreshLabels()
            showToast("Audio Server: " .. tostring(serverPrefs[serverPrefIdx]), nil)
          end;
        };
        {
          Button;
          id = "btnSeekStep";
          text = "Seek Step";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            seekStepIdx = seekStepIdx + 1
            if seekStepIdx > #seekSteps then seekStepIdx = 1 end
            savePrefsSettings()
            refreshLabels()
            showToast("Seek Step: " .. tostring(seekSteps[seekStepIdx]) .. "s", nil)
          end;
        };
        {
          Button;
          id = "btnSleepTimer";
          text = "Sleep Timer";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            if sleepTimerMinutes == 0 then
              setSleepTimer(15)
            elseif sleepTimerMinutes == 15 then
              setSleepTimer(30)
            elseif sleepTimerMinutes == 30 then
              setSleepTimer(60)
            else
              setSleepTimer(0)
            end
            refreshLabels()
          end;
        };
        {
          Button;
          id = "btnAutoNext";
          text = "Auto Next";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            autoNextEnabled = not autoNextEnabled
            savePrefsSettings()
            refreshLabels()
            showToast("Auto Next " .. (autoNextEnabled and "On" or "Off"), nil)
          end;
        };
        {
          Button;
          id = "btnAnnounce";
          text = "Screen Reader Announcements";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            announceEnabled = not announceEnabled
            savePrefsSettings()
            refreshLabels()
            showToast("Screen Reader Announcements " .. (announceEnabled and "On" or "Off"), nil)
          end;
        };
        {
          Button;
          id = "btnResume";
          text = "Resume Last Played";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            setDlg.dismiss()
            showPlayerDialog(lastPlayedIndex, lastPlayedMode, resumePositionEnabled and lastPlayedPosMs or 0)
          end;
        };
        {
          Button;
          text = "Reset All Settings";
          layout_width = "match_parent";
          layout_marginBottom = "10dp";
          onClick = function()
            resetAllSettings()
            refreshLabels()
            if btnHomeResume ~= nil then
              local lastName = (lastPlayedMode == "para") and (paras[lastPlayedIndex] or "Juz 1") or (surahs[lastPlayedIndex] or "1. Al-Fatihah")
              btnHomeResume.setText("Resume Last Played: " .. lastName)
            end
          end;
        };
      };
    };
    {
      Button;
      text = "Go Back";
      layout_width = "match_parent";
      onClick = function()
        setDlg.dismiss()
      end;
    };
  }

  local v = loadlayout(setLayout)
  speedBtn = btnSpeed
  repeatBtn = btnRepeatMode
  resumeToggleBtn = btnResumeToggle
  defaultTabBtn = btnDefaultTab
  serverBtn = btnServerPref
  seekStepBtn = btnSeekStep
  timerBtn = btnSleepTimer
  autoBtn = btnAutoNext
  announceBtn = btnAnnounce
  resumeBtn = btnResume
  refreshLabels()

  setDlg.setView(v)
  setDlg.show()
end

local function showSurahListDialog()
  local listDlg = LuaDialog()
  listDlg.setTitle("Listen Quran - Surah & Juz")

  local activeTab = (defaultStartTab == "para") and "para" or "surah"
  local surahScroll, paraScroll, tabSurahBtn, tabParaBtn, selectQariBtn, searchBtn

  local surahContainer = {
    LinearLayout;
    orientation = "vertical";
    padding = "15dp";
  }
  local surahButtons = {}
  for i = 1, #surahs do
    local btnId = "btnSurah_" .. tostring(i)
    table.insert(surahButtons, { id = btnId, index = i })
    table.insert(surahContainer, {
      Button;
      id = btnId;
      text = surahs[i];
      textSize = "15sp";
      layout_width = "match_parent";
      layout_marginBottom = "8dp";
      onClick = function()
        showPlayerDialog(i, "surah", 0)
      end;
    })
  end

  local paraContainer = {
    LinearLayout;
    orientation = "vertical";
    padding = "15dp";
  }
  for i = 1, #paras do
    table.insert(paraContainer, {
      Button;
      text = paras[i];
      textSize = "15sp";
      layout_width = "match_parent";
      layout_marginBottom = "8dp";
      onClick = function()
        showPlayerDialog(i, "para", 0)
      end;
    })
  end

  local function switchTab(tabName)
    activeTab = tabName
    if tabName == "para" then
      if surahScroll then surahScroll.setVisibility(View.GONE) end
      if paraScroll then paraScroll.setVisibility(View.VISIBLE) end
      if tabSurahBtn then tabSurahBtn.setText("Surah") end
      if tabParaBtn then tabParaBtn.setText("Juz Selected") end
      if selectQariBtn then selectQariBtn.setVisibility(View.GONE) end
      if searchBtn then searchBtn.setVisibility(View.GONE) end
      announceText("Juz tab selected", tabParaBtn)
    else
      if paraScroll then paraScroll.setVisibility(View.GONE) end
      if surahScroll then surahScroll.setVisibility(View.VISIBLE) end
      if tabSurahBtn then tabSurahBtn.setText("Surah Selected") end
      if tabParaBtn then tabParaBtn.setText("Juz") end
      if selectQariBtn then
        selectQariBtn.setVisibility(View.VISIBLE)
        selectQariBtn.setText("Select Reciter")
      end
      if searchBtn then searchBtn.setVisibility(View.VISIBLE) end
      announceText("Surah tab selected", tabSurahBtn)
    end
  end

  local mainListLayout = {
    LinearLayout;
    orientation = "vertical";
    padding = "20dp";
    {
      LinearLayout;
      orientation = "horizontal";
      layout_width = "match_parent";
      layout_marginBottom = "10dp";
      {
        Button;
        id = "btnTabSurah";
        text = "Surah Selected";
        layout_weight = "1";
        layout_marginRight = "6dp";
        onClick = function()
          switchTab("surah")
        end;
      };
      {
        Button;
        id = "btnTabPara";
        text = "Juz";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        onClick = function()
          switchTab("para")
        end;
      };
    };
    {
      LinearLayout;
      orientation = "horizontal";
      layout_width = "match_parent";
      layout_marginBottom = "15dp";
      {
        Button;
        text = "Go Back";
        layout_weight = "1";
        layout_marginRight = "6dp";
        onClick = function()
          listDlg.dismiss()
        end;
      };
      {
        Button;
        id = "btnSearchSurah";
        text = "Search";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        layout_marginRight = "6dp";
        onClick = function()
          showSearchSurahDialog(listDlg)
        end;
      };
      {
        Button;
        id = "btnSelectQari";
        text = "Select Reciter";
        layout_weight = "1";
        layout_marginLeft = "6dp";
        onClick = function()
          local isParaMode = (activeTab == "para")
          showQariSelectDialog(function(qIdx)
            local qName = isParaMode and paraReciters[1].name or reciters[qIdx].name
            showToast("Reciter: " .. qName, listDlg.getWindow() and listDlg.getWindow().getDecorView() or nil)
          end, isParaMode)
        end;
      };
    };
    {
      ScrollView;
      id = "scrollSurah";
      layout_width = "match_parent";
      layout_height = "380dp";
      surahContainer;
    };
    {
      ScrollView;
      id = "scrollPara";
      layout_width = "match_parent";
      layout_height = "380dp";
      visibility = "gone";
      paraContainer;
    };
  }

  local listView = loadlayout(mainListLayout)
  surahScroll = scrollSurah
  paraScroll = scrollPara
  tabSurahBtn = btnTabSurah
  tabParaBtn = btnTabPara
  selectQariBtn = btnSelectQari
  searchBtn = btnSearchSurah

  for _, item in ipairs(surahButtons) do
    local b = _G[item.id]
    attachSurahLongPress(b, item.index, nil)
  end

  switchTab(activeTab)
  listDlg.setView(listView)
  listDlg.show()
end

local dlg = LuaDialog()
mainDialog = dlg
dlg.setTitle("Tafheem-ul-Quran")

local layout = {
  LinearLayout;
  orientation = "vertical";
  padding = "30dp";
  {
    TextView;
    text = "Developer Bilal Ahmad";
    textSize = "18sp";
    gravity = "center";
    layout_width = "match_parent";
    layout_marginBottom = "15dp";
  };
  {
    Button;
    id = "btnHomeResume";
    text = "Resume Last Played";
    textSize = "15sp";
    layout_width = "match_parent";
    layout_marginBottom = "15dp";
    onClick = function()
      showPlayerDialog(lastPlayedIndex, lastPlayedMode, resumePositionEnabled and lastPlayedPosMs or 0)
    end;
  };
  {
    LinearLayout;
    orientation = "horizontal";
    layout_width = "match_parent";
    layout_marginBottom = "15dp";
    {
      Button;
      text = "Listen Quran";
      textSize = "15sp";
      layout_weight = "1";
      layout_marginRight = "6dp";
      onClick = function()
        showSurahListDialog()
      end;
    };
    {
      Button;
      text = "Listen Quran w Translation";
      textSize = "14sp";
      layout_weight = "1";
      layout_marginLeft = "6dp";
      layout_marginRight = "6dp";
      onClick = function()
        showQuranRadioDialog()
      end;
    };
    {
      Button;
      text = "Favorites";
      textSize = "14sp";
      layout_weight = "1";
      layout_marginLeft = "6dp";
      onClick = function()
        showFavoritesDialog()
      end;
    };
  };
  {
    Button;
    text = "Settings";
    textSize = "16sp";
    layout_marginBottom = "15dp";
    onClick = function()
      showSettingsDialog()
    end;
  };
  {
    Button;
    text = "About & Support";
    textSize = "16sp";
    layout_marginBottom = "15dp";
    onClick = function()
      showAboutDialog()
    end;
  };
  {
    Button;
    text = "Exit";
    textSize = "16sp";
    layout_marginBottom = "15dp";
    onClick = function()
      cancelSleepTimer()
      stopMediaSafely()
      dlg.dismiss()
    end;
  };
}

local mainView = loadlayout(layout)
pcall(function()
  if activity ~= nil then
    mainContext = activity
  elseif mainView ~= nil then
    mainContext = mainView.getContext()
  end
end)
loadSavedQari()
if btnHomeResume ~= nil then
  local lastName = (lastPlayedMode == "para") and (paras[lastPlayedIndex] or "Juz 1") or (surahs[lastPlayedIndex] or "1. Al-Fatihah")
  btnHomeResume.setText("Resume Last Played: " .. lastName)
end
dlg.setView(mainView)
dlg.show()