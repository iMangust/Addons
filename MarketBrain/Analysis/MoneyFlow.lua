-- MarketBrain money-flow analysis (пассивный, без лишних запросов)
-- Считает по данным последнего скана:
--   * ВРЕМЯ В КАССУ  — сколько в среднем висит лот + темп продаж -> оценка,
--     как быстро вернутся вложенные деньги (оборачиваемость капитала).
--   * ДВИЖЕНИЕ ЦЕН   — тренд за 3/7 дней по SavedVariables-истории.
--   * LOW STOCK      — предмет дёшев И почти выкуплен -> скупка до подорожания.
--   * SNIPER         — дешёвые лоты, которые вот-вот истекут -> перекуп.
MarketBrain = MarketBrain or {}
MarketBrain.MoneyFlow = {}
local MF = MarketBrain.MoneyFlow

local DAY = 86400

--------------------------------------------------------------------------------
-- История: ежедневная запись средней цены по каждому хабу (для трендов)
--------------------------------------------------------------------------------
function MF.RecordDaily()
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  local hist = MARKETBRAIN_DB.priceHistory or {}
  MARKETBRAIN_DB.priceHistory = hist
  local day = math.floor(GetTime() / DAY)
  for itemID, entry in pairs(MarketBrain.Scanner.Items or {}) do
    if entry.name then
      local key = tostring(itemID)
      local h = hist[key] or {}
      for hub, s in pairs(entry.hubs or {}) do
        if s.count and s.count > 0 then
          local avg = math.floor(s.sum / s.count)
          local d = h[hub]
          if not d then
            d = { days = {}, lastDay = 0 }
            h[hub] = d
          end
          if d.lastDay ~= day then
            d.days[d.lastDay] = nil -- компактность: одна точка на день
            d.lastDay = day
          end
          d.days[day] = avg
        end
      end
      hist[key] = h
    end
  end
  -- очистка: держим ~14 дней
  local cutoff = day - 14
  for key, h in pairs(hist) do
    for hub, d in pairs(h) do
      for dd in pairs(d.days) do
        if dd < cutoff then d.days[dd] = nil end
      end
      if next(d.days) == nil then h[hub] = nil end
    end
    if next(h) == nil then hist[key] = nil end
  end
end

-- Тренд за N дней по самому ликвидному хабу предмета. Возвращает pct|nil, direction
local function trendPct(itemID, days)
  local hist = MARKETBRAIN_DB and MARKETBRAIN_DB.priceHistory
  if not hist then return nil end
  local h = hist[tostring(itemID)]
  if not h then return nil end
  local now = math.floor(GetTime() / DAY)
  local bestSeries, bestPoints = nil, 0
  for _, d in pairs(h) do
    local n = 0
    for _ in pairs(d.days) do n = n + 1 end
    if n > bestPoints then bestPoints, bestSeries = n, d end
  end
  if not bestSeries then return nil end
  local cur = bestSeries.days[now] or bestSeries.days[now - 1]
  local old = nil
  for back = days, 2, -1 do
    old = bestSeries.days[now - back]
    if old then break end
  end
  if not cur or not old or old <= 0 then return nil end
  local pct = (cur - old) / old * 100
  return pct, (pct >= 0) and 1 or -1
end
MF.TrendPct = trendPct

--------------------------------------------------------------------------------
-- Velocity: среднее время жизни лота из Auctionator-снапшота
--------------------------------------------------------------------------------
local function avgAgeSeconds(stats)
  if not stats or not stats.ageSamples or #stats.ageSamples == 0 then return nil end
  local sum = 0
  for _, a in ipairs(stats.ageSamples) do sum = sum + a end
  return sum / #stats.ageSamples
end

-- Оценка оборачиваемости: если средний лоту осталось висеть X часов, а темп
-- продаж высокий, капитал возвращается быстрее. score = прибыль/сутки на юнит.
local function dailyYield(profitPerUnit, ageSec, units)
  if not profitPerUnit or profitPerUnit <= 0 then return 0 end
  local horizonDays = 0.5 -- недооценённый лот обычно уходит за полдня-день
  if ageSec then horizonDays = math.max(ageSec / DAY, 0.25) end
  return profitPerUnit * math.max(units or 1, 1) / horizonDays
end

--------------------------------------------------------------------------------
-- Анализ (вызывается после Engine.Analyze)
--------------------------------------------------------------------------------
function MF.Analyze()
  local res = { generated = GetTime(), cashflow = {}, moving = {}, lowStock = {}, sniper = {} }
  local Config = MarketBrain.Config
  local minProfit = Config.Get("minProfitPerUnit") or 500
  local minRoi = Config.Get("minROI") or Config.Get("minRoi") or 10

  for itemID, entry in pairs(MarketBrain.Scanner.Items or {}) do
    if entry.name then
      -- глобальный минимум и его хаб
      local gMin, gMinHub, gStats = nil, nil, nil
      local fairSum, fairN = 0, 0
      for hub, s in pairs(entry.hubs or {}) do
        if s.min and s.min > 0 and (not gMin or s.min < gMin) then
          gMin, gMinHub, gStats = s.min, hub, s
        end
        if s.count and s.count > 0 then
          fairSum = fairSum + math.floor(s.sum / s.count); fairN = fairN + 1
        end
      end
      local fair = fairN > 0 and math.floor(fairSum / fairN) or nil

      if gMin and fair and gStats then
        local profit = fair - gMin
        local roi = profit > 0 and (profit / gMin * 100) or 0
        local age = avgAgeSeconds(gStats)
        local units = gStats.units or 1

        -- 1) Время в кассу: прибыльные сделки, отсортированные по скорости возврата денег
        if profit >= minProfit and roi >= minRoi then
          table.insert(res.cashflow, {
            id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
            hub = gMinHub, min = gMin, avg = fair, count = gStats.count, units = units,
            profit = profit, roi = roi, ageSec = age, link = gStats.bestLink,
            perDay = dailyYield(profit, age, units),
          })
        end

        -- 2) Движение цен: растущий тренд + цена ниже среднего = закупаться сейчас
        local t3 = trendPct(itemID, 3)
        if t3 and t3 >= 8 and profit >= minProfit * 0.5 then
          table.insert(res.moving, {
            id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
            hub = gMinHub, min = gMin, avg = fair, trend3 = t3, profit = profit, roi = roi,
            count = gStats.count, units = units, link = gStats.bestLink,
          })
        end

        -- 3) Мало товара: скупка перед дефицитом (low stock + discount to fair)
        if gStats.count and gStats.count <= 2 and profit >= minProfit and roi >= minRoi then
          table.insert(res.lowStock, {
            id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
            hub = gMinHub, min = gMin, avg = fair, count = gStats.count, units = units,
            profit = profit, roi = roi, link = gStats.bestLink,
          })
        end

        -- 4) Снайпер: лоты, истекающие в ближайшие 30 минут, со скидкой к справедливой
        if age and age < 1800 and profit >= minProfit then
          table.insert(res.sniper, {
            id = itemID, name = entry.name, icon = entry.icon, quality = entry.quality,
            hub = gMinHub, min = gMin, avg = fair, expiresIn = age, profit = profit, roi = roi,
            units = units, link = gStats.bestLink,
          })
        end
      end
    end
  end

  table.sort(res.cashflow, function(a, b) return (a.perDay or 0) > (b.perDay or 0) end)
  table.sort(res.moving,  function(a, b) return (a.trend3 or 0) > (b.trend3 or 0) end)
  table.sort(res.lowStock,function(a, b) return (a.roi or 0) > (b.roi or 0) end)
  table.sort(res.sniper,  function(a, b) return (a.expiresIn or 9e9) < (b.expiresIn or 9e9) end)

  local maxRows = MarketBrain.Config.Get("maxRows") or 60
  for _, k in ipairs({ "cashflow", "moving", "lowStock", "sniper" }) do
    while #res[k] > maxRows do table.remove(res[k]) end
  end

  MF.Results = res
  return res
end

return MF
